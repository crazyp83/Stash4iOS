import Foundation

extension Notification.Name {
    static let stashProxyBypassChanged = Notification.Name("stashProxyBypassChanged")
}

/// In-memory log for the debug screen. Capped so a long session cannot grow without bound.
final class StashDebugLog {
    static let shared = StashDebugLog()
    static let limit = 2000

    enum Kind: String {
        case request
        case console
        case navigation
        case diagnostic
        case error
    }

    struct Entry {
        let date: Date
        let kind: Kind
        let summary: String
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var lastError: String?
    private var updateScheduled = false
    var onUpdate: (() -> Void)?

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    func add(_ kind: Kind, _ summary: String, isError: Bool = false) {
        let clean = String(StashHTTPFraming.redact(summary).prefix(1500))
        lock.lock()
        entries.append(Entry(date: Date(), kind: kind, summary: clean))
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
        if isError {
            lastError = clean
        }
        lock.unlock()
        scheduleUpdate()
    }

    var lastErrorText: String {
        lock.lock()
        defer { lock.unlock() }
        return lastError ?? "none"
    }

    func snapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func exportText() -> String {
        let rows = snapshot()
        let body = rows.map { entry in
            "[\(Self.stamp.string(from: entry.date))] \(entry.kind.rawValue) \(entry.summary)"
        }.joined(separator: "\n")
        let text = StashDebugMail.summary() + "\n\n" + body + (body.isEmpty ? "" : "\n")
        return StashHTTPFraming.redact(text)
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
        }
    }
}
