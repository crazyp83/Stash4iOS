import Darwin
import Foundation
import SwiftUI
import UIKit

private let stashCrashFDLock = NSLock()
private var stashCrashFD: Int32 = -1

private func stashCrashSignal(_ code: Int32) {
    let text = "signal \(code)\n"
    text.withCString { pointer in
        stashCrashFDLock.lock()
        let fd = stashCrashFD
        stashCrashFDLock.unlock()
        if fd >= 0 {
            _ = Darwin.write(fd, pointer, strlen(pointer))
            _ = Darwin.fsync(fd)
        }
    }
    Darwin.signal(code, SIG_DFL)
    Darwin.raise(code)
}

private func stashUncaughtException(_ exception: NSException) {
    let reason = exception.reason ?? ""
    let text = StashHTTPFraming.crashRecord("exception \(exception.name.rawValue): \(reason)\n")
    text.withCString { pointer in
        stashCrashFDLock.lock()
        let fd = stashCrashFD
        stashCrashFDLock.unlock()
        if fd >= 0 {
            _ = Darwin.write(fd, pointer, strlen(pointer))
            _ = Darwin.fsync(fd)
        }
    }
}

/// Persisted log for Debug. Verbose lines are recorded only while debug logging is on.
/// Errors, warnings, and crash markers are always kept. Secrets are redacted.
final class StashDebugLog {
    static let shared = StashDebugLog()
    static let memoryLimit = 4000
    static let fileLimit = 1_200_000
    static let fileCount = 4
    static let exportByteLimit = 5 * 1024 * 1024

    enum Level: String, CaseIterable {
        case trace, debug, info, warn, error

        var rank: Int {
            switch self {
            case .trace: return 0
            case .debug: return 1
            case .info: return 2
            case .warn: return 3
            case .error: return 4
            }
        }
    }

    enum Kind: String {
        case request
        case console
        case navigation
        case diagnostic
        case error
    }

    struct Entry: Identifiable {
        let id = UUID()
        let date: Date
        let level: Level
        let category: String
        let summary: String
    }

    private let lock = NSLock()
    private let disk = DispatchQueue(label: "stash.debug.disk")
    private var entries: [Entry] = []
    private struct RecordedError {
        let date: Date
        let version: String
        let message: String
    }

    private var lastError: RecordedError?
    private static let launchedVersionKey = "lastLaunchedMarketingVersion"
    private var updateScheduled = false
    private var started = false
    private var previousCrashText: String?
    private(set) var selfTestReport = ""
    var onUpdate: (() -> Void)?

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("StashDebug", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Safe to call more than once. The first call installs the crash handler and writes the launch line.
    func start() {
        lock.lock()
        if started {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()
        openCrashFile()
        loadTail()
        noteNewVersion()
        let crash = consumeCrashFile()
        log(.info, "launch", launchLine(), force: true)
        if let crash, !crash.isEmpty {
            previousCrashText = crash
            log(.error, "crash", "previous launch crashed: \(crash)", force: true)
        }
        let keyPresent = StashKeychain.read() != nil
        log(.info, "launch", "keychain key present: \(keyPresent ? "yes" : "no")", force: true)
        log(.info, "launch", "debug logging \(StashSettings.debugLogging ? "on" : "off")", force: true)
        installHandlers()
    }

    func add(_ kind: Kind, _ summary: String, isError: Bool = false) {
        let level: Level
        if isError || kind == .error {
            level = .error
        } else if kind == .request || kind == .navigation || kind == .console {
            level = .debug
        } else {
            level = .info
        }
        log(level, kind.rawValue, summary, force: isError)
    }

    func log(_ level: Level, _ category: String, _ message: String, force: Bool = false) {
        // Errors are always recorded. The debug-logging switch does not drop them.
        guard StashHTTPFraming.recordsLog(levelRank: level.rank, debugEnabled: StashSettings.debugLogging, force: force) else {
            return
        }
        let clean = String(StashHTTPFraming.redact(message).prefix(2000))
        let entry = Entry(date: Date(), level: level, category: category, summary: clean)
        lock.lock()
        entries.append(entry)
        if entries.count > Self.memoryLimit {
            entries.removeFirst(entries.count - Self.memoryLimit)
        }
        if level == .error {
            lastError = RecordedError(date: entry.date, version: Self.marketingVersion, message: clean)
        }
        lock.unlock()
        let line = formatted(entry)
        disk.async { [weak self] in
            self?.appendToDisk(line)
        }
        scheduleUpdate()
    }

    func setSelfTestReport(_ text: String) {
        let clean = StashHTTPFraming.redact(text)
        lock.lock()
        selfTestReport = clean
        lock.unlock()
        let url = directory.appendingPathComponent("self-test-report.txt")
        try? clean.write(to: url, atomically: true, encoding: .utf8)
        log(.info, "self-test", "report updated", force: true)
    }

    var lastErrorText: String {
        lock.lock()
        let recorded = lastError
        lock.unlock()
        guard let recorded, recorded.version == Self.marketingVersion else { return "none" }
        return "\(Self.stamp.string(from: recorded.date)) \(recorded.version) \(recorded.message)"
    }

    var previousCrash: String? {
        lock.lock()
        defer { lock.unlock() }
        return previousCrashText
    }

    func snapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func filtered(minimum: Level, search: String) -> [Entry] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return snapshot().filter { entry in
            guard entry.level.rank >= minimum.rank else { return false }
            guard !needle.isEmpty else { return true }
            let haystack = "\(entry.level.rawValue) \(entry.category) \(entry.summary)"
            return haystack.localizedCaseInsensitiveContains(needle)
        }
    }

    func exportText() -> String {
        cappedExport().text
    }

    struct LogAttachment {
        let data: Data
        let filename: String
        let mimeType: String
        let uncompressedBytes: Int
        let truncated: Bool
    }

    /// Gzip of the newest log, capped near 5 MB uncompressed, for mail and share.
    func exportAttachment() -> LogAttachment {
        let capped = cappedExport()
        let bytes = Data(capped.text.utf8)
        if let gzip = StashGzip.compress(bytes), gzip.count >= 2, gzip[0] == 0x1f, gzip[1] == 0x8b {
            StashDebugLog.shared.log(.debug, "log", "gzip \(bytes.count) bytes to \(gzip.count)\(capped.truncated ? " truncated" : "")")
            return LogAttachment(
                data: gzip,
                filename: "stash4ios-debug-log.txt.gz",
                mimeType: "application/gzip",
                uncompressedBytes: bytes.count,
                truncated: capped.truncated
            )
        }
        StashDebugLog.shared.log(.warn, "log", "gzip failed; attaching plain text")
        return LogAttachment(
            data: bytes,
            filename: "stash4ios-debug-log.txt",
            mimeType: "text/plain",
            uncompressedBytes: bytes.count,
            truncated: capped.truncated
        )
    }

    private func cappedExport() -> (text: String, truncated: Bool) {
        let files = diskFiles()
        var stored = ""
        for url in files {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                stored += text
                if !text.hasSuffix("\n") { stored += "\n" }
            }
        }
        var sections = [preface()]
        if !stored.isEmpty { sections.append(stored) }
        let combined = StashHTTPFraming.redact(sections.joined(separator: "\n"))
        return StashHTTPFraming.capNewestLog(combined, limit: Self.exportByteLimit)
    }

    func preface() -> String {
        var lines = [StashDebugMail.summary()]
        if let crash = previousCrash, !crash.isEmpty {
            lines.append("Previous crash:\n\(crash)")
        }
        let report = selfTestReport
        if report.isEmpty {
            lines.append("Self-test: not run")
        } else {
            lines.append("Self-test:\n\(report)")
        }
        return lines.joined(separator: "\n\n")
    }

    private func launchLine() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let host = StashHTTPFraming.serverHost(from: StashSettings.serverURL)
        return "Stash4iOS \(version) (\(build)) iOS \(UIDevice.current.systemVersion) \(deviceModel()) server \(host)"
    }

    private func deviceModel() -> String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return machine.isEmpty ? UIDevice.current.model : "\(UIDevice.current.model) (\(machine))"
    }

    private func loadTail() {
        var lines: [String] = []
        for url in diskFiles() {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            lines.append(contentsOf: text.split(separator: "\n").map(String.init))
        }
        if lines.count > Self.memoryLimit {
            lines = Array(lines.suffix(Self.memoryLimit))
        }
        let parsed = lines.compactMap(parseLine)
        lock.lock()
        entries = parsed
        lock.unlock()
    }

    /// Writes a separator the first time this marketing version launches. Older lines stay in the log.
    private func noteNewVersion() {
        let version = Self.marketingVersion
        let previous = UserDefaults.standard.string(forKey: Self.launchedVersionKey)
        if previous == version {
            adoptLastErrorForCurrentVersion()
            return
        }
        lock.lock()
        lastError = nil
        lock.unlock()
        UserDefaults.standard.set(version, forKey: Self.launchedVersionKey)
        let previousText = (previous?.isEmpty == false) ? previous! : "none"
        log(.info, "version", "========== version \(version) ==========", force: true)
        log(.info, "version", "first launch of \(version); previous version was \(previousText). Lines above this marker are older.", force: true)
    }

    private func adoptLastErrorForCurrentVersion() {
        let version = Self.marketingVersion
        let marker = "========== version \(version) =========="
        let parsed = snapshot()
        guard let markerIndex = parsed.lastIndex(where: { $0.summary.contains(marker) }) else {
            lock.lock()
            lastError = nil
            lock.unlock()
            return
        }
        let recent = parsed[markerIndex...]
        guard let error = recent.last(where: { $0.level == .error }) else {
            lock.lock()
            lastError = nil
            lock.unlock()
            return
        }
        lock.lock()
        lastError = RecordedError(date: error.date, version: version, message: error.summary)
        lock.unlock()
    }

    private static var marketingVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private func parseLine(_ line: String) -> Entry? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        let stamp = line[line.index(after: line.startIndex)..<close]
        let rest = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        let parts = rest.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let level = Level(rawValue: String(parts[0])) ?? .info
        let category = String(parts[1])
        let summary = parts.count > 2 ? String(parts[2]) : ""
        let date = Self.stamp.date(from: String(stamp)) ?? Date()
        return Entry(date: date, level: level, category: category, summary: summary)
    }

    private func formatted(_ entry: Entry) -> String {
        "[\(Self.stamp.string(from: entry.date))] \(entry.level.rawValue) \(entry.category) \(entry.summary)"
    }

    private func currentFile() -> URL {
        directory.appendingPathComponent("current.log")
    }

    private func diskFiles() -> [URL] {
        var urls: [URL] = []
        for index in stride(from: Self.fileCount - 1, through: 1, by: -1) {
            let url = directory.appendingPathComponent("log-\(index).log")
            if FileManager.default.fileExists(atPath: url.path) { urls.append(url) }
        }
        let current = currentFile()
        if FileManager.default.fileExists(atPath: current.path) { urls.append(current) }
        return urls
    }

    private func appendToDisk(_ line: String) {
        let url = currentFile()
        let data = Data((line + "\n").utf8)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: data)
        } else if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
        rotateIfNeeded()
    }

    private func rotateIfNeeded() {
        let url = currentFile()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > Self.fileLimit else { return }
        let oldest = directory.appendingPathComponent("log-\(Self.fileCount - 1).log")
        try? FileManager.default.removeItem(at: oldest)
        for index in stride(from: Self.fileCount - 1, through: 2, by: -1) {
            let source = directory.appendingPathComponent("log-\(index - 1).log")
            let destination = directory.appendingPathComponent("log-\(index).log")
            if FileManager.default.fileExists(atPath: source.path) {
                try? FileManager.default.moveItem(at: source, to: destination)
            }
        }
        let first = directory.appendingPathComponent("log-1.log")
        try? FileManager.default.moveItem(at: url, to: first)
    }

    private func crashURL() -> URL {
        directory.appendingPathComponent("crash-pending.txt")
    }

    private func openCrashFile() {
        let url = crashURL()
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let fd = url.path.withCString { Darwin.open($0, O_WRONLY | O_APPEND | O_CREAT, mode_t(0o644)) }
        stashCrashFDLock.lock()
        if stashCrashFD >= 0 { Darwin.close(stashCrashFD) }
        stashCrashFD = fd
        stashCrashFDLock.unlock()
    }

    private func consumeCrashFile() -> String? {
        let url = crashURL()
        let text = (try? String(contentsOf: url, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let text, !text.isEmpty {
            try? Data().write(to: url)
            return StashHTTPFraming.redact(text)
        }
        return nil
    }

    private func installHandlers() {
        NSSetUncaughtExceptionHandler(stashUncaughtException)
        let codes: [Int32] = [SIGABRT, SIGILL, SIGSEGV, SIGBUS, SIGFPE, SIGTRAP]
        for code in codes {
            Darwin.signal(code, stashCrashSignal)
        }
    }

    private func scheduleUpdate() {
        lock.lock()
        if updateScheduled {
            lock.unlock()
            return
        }
        updateScheduled = true
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.updateScheduled = false
            self.lock.unlock()
            self.onUpdate?()
            NotificationCenter.default.post(name: .stashDebugLogUpdated, object: nil)
        }
    }
}

extension Notification.Name {
    static let stashDebugLogUpdated = Notification.Name("stashDebugLogUpdated")
}

extension View {
    func debugScreen(_ name: String) -> some View {
        onAppear {
            StashDebugLog.shared.log(.debug, "navigation", "opened \(name)")
        }
    }
}
