import Network
import SwiftUI

struct DebugHub: View {
    @EnvironmentObject private var store: StashStore
    @StateObject private var tests = StashSelfTest.shared
    @State private var page = 0
    @State private var search = ""
    @State private var minimum = StashDebugLog.Level.debug
    @State private var entries: [StashDebugLog.Entry] = []
    @State private var shareItem: ShareFile?
    @State private var diagnostics = DiagnosticSnapshot.load()
    @State private var refreshing = false

    var body: some View {
        VStack(spacing: 0) {
            if let crash = StashDebugLog.shared.previousCrash, !crash.isEmpty {
                Text("Previous launch crashed: \(crash)")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.red.opacity(0.12))
            }
            Picker("Page", selection: $page) {
                Text("Log").tag(0)
                Text("Diagnostics").tag(1)
                Text("Self-test").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)
            Group {
                switch page {
                case 1: diagnosticsPage
                case 2: selfTestPage
                default: logPage
                }
            }
        }
        .debugScreen("Debug")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Share") { shareItem = ShareFile(url: StashDebugMail.writeLogFile()) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Send") { StashDebugMail.presentFromTop() }
            }
        }
        .sheet(item: $shareItem) { item in
            ActivityShare(url: item.url)
        }
        .onAppear(perform: reloadLog)
        .onReceive(NotificationCenter.default.publisher(for: .stashDebugLogUpdated)) { _ in
            reloadLog()
        }
    }

    private var logPage: some View {
        VStack {
            TextField("Search", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)
            Picker("Level", selection: $minimum) {
                Text("Trace").tag(StashDebugLog.Level.trace)
                Text("Debug").tag(StashDebugLog.Level.debug)
                Text("Info").tag(StashDebugLog.Level.info)
                Text("Warning").tag(StashDebugLog.Level.warn)
                Text("Error").tag(StashDebugLog.Level.error)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            List(StashDebugLog.shared.filtered(minimum: minimum, search: search)) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Self.stamp.string(from: entry.date)) \(entry.level.rawValue) \(entry.category)")
                        .font(.caption)
                        .foregroundStyle(entry.level == .error ? .red : .secondary)
                    Text(entry.summary)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var diagnosticsPage: some View {
        List {
            Section("App") {
                LabeledContent("Version", value: diagnostics.version)
                LabeledContent("Build", value: diagnostics.build)
                LabeledContent("iOS", value: diagnostics.ios)
                LabeledContent("Device", value: diagnostics.device)
                LabeledContent("Debug logging", value: StashSettings.debugLogging ? "On" : "Off")
            }
            Section("Server") {
                LabeledContent("Host", value: diagnostics.host)
                LabeledContent("Stash", value: diagnostics.serverVersion)
                LabeledContent("Latency", value: diagnostics.latency)
                LabeledContent("Reachable", value: diagnostics.reachable)
                LabeledContent("TLS", value: diagnostics.tls)
            }
            Section("Auth") {
                LabeledContent("Mode", value: diagnostics.authMode)
                LabeledContent("Session cookie", value: diagnostics.cookie)
                LabeledContent("API key saved", value: diagnostics.key)
            }
            Button(refreshing ? "Checking" : "Refresh") { Task { await refreshDiagnostics() } }
                .disabled(refreshing)
        }
    }

    private var selfTestPage: some View {
        List {
            Section {
                Toggle("Include write tests", isOn: $tests.includeWrites)
                    .accessibilityIdentifier("includeWriteTests")
                Text("Write tests are off unless you turn this on. They change one scene and then put the same fields back, add a temporary tag and remove it, and create a marker and delete that marker. They never scan, clean, generate, or delete existing scenes. Server hook plugins, such as RenameFile, can still run when the test scene is updated.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(tests.running ? "Running" : "Run all tests") { Task { await tests.runAll() } }
                    .disabled(tests.running)
                    .accessibilityIdentifier("runAllTests")
                if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                    Button("Simulate offline") { store.setOfflineForTest(true) }
                        .accessibilityIdentifier("simulateOffline")
                    Button("Simulate online") { store.setOfflineForTest(false) }
                        .accessibilityIdentifier("simulateOnline")
                }
            }
            Section("One area") {
                ForEach(["Auth", "Scenes", "Playback", "Library", "Tasks", "Search"], id: \.self) { area in
                    Button(area) { Task { await tests.run(area: area) } }
                        .disabled(tests.running)
                }
            }
            Section("Results") {
                if tests.results.isEmpty {
                    Text("No self-test has been run.")
                        .foregroundStyle(.secondary)
                }
                ForEach(tests.results) { result in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(result.status.rawValue.uppercased()) \(result.name)")
                            .foregroundStyle(color(result.status))
                        Text("\(result.area) · \(result.milliseconds) ms · \(result.detail)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func reloadLog() {
        entries = StashDebugLog.shared.snapshot()
    }

    private func refreshDiagnostics() async {
        refreshing = true
        defer { refreshing = false }
        var snapshot = DiagnosticSnapshot.load()
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "stash.debug.path")
        let reachable = await withCheckedContinuation { continuation in
            let box = PathBox()
            monitor.pathUpdateHandler = { path in
                guard box.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied ? "yes" : "no")
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) {
                guard box.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: "timed out")
            }
        }
        snapshot.reachable = reachable
        let started = Date()
        if let info = try? await StashClient.shared.version() {
            snapshot.serverVersion = info.version.isEmpty ? info.hash : info.version
            snapshot.latency = "\(Int(Date().timeIntervalSince(started) * 1000)) ms"
        } else {
            snapshot.serverVersion = "unavailable"
            snapshot.latency = "failed"
        }
        snapshot.tls = StashTrust.lastTLS
        snapshot.cookie = StashSettings.hasSessionCookie ? "yes" : "no"
        snapshot.key = StashSettings.apiKey == nil ? "no" : "yes"
        snapshot.authMode = authMode()
        diagnostics = snapshot
        StashDebugLog.shared.log(.info, "diagnostic", "refresh host=\(snapshot.host) stash=\(snapshot.serverVersion) latency=\(snapshot.latency) cookie=\(snapshot.cookie) key=\(snapshot.key) tls=\(snapshot.tls)")
    }

    private func authMode() -> String {
        if StashSettings.usesAPIKey, StashSettings.hasSessionCookie {
            return "API key header, session cookie kept as fallback"
        }
        if StashSettings.usesAPIKey { return "API key header" }
        if StashSettings.hasSessionCookie { return "password session" }
        if StashSettings.apiKey != nil { return "password session, key saved" }
        return "none saved"
    }

    private func color(_ status: SelfTestResult.Status) -> Color {
        switch status {
        case .pass: return .green
        case .fail: return .red
        case .skip: return .secondary
        }
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}

private struct DiagnosticSnapshot {
    var version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    var build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    var ios = UIDevice.current.systemVersion
    var device = UIDevice.current.model
    var host = StashHTTPFraming.serverHost(from: StashSettings.serverURL)
    var serverVersion = "—"
    var latency = "—"
    var reachable = "—"
    var tls = StashTrust.lastTLS
    var cookie = StashSettings.hasSessionCookie ? "yes" : "no"
    var key = StashSettings.apiKey == nil ? "no" : "yes"
    var authMode = "—"

    static func load() -> DiagnosticSnapshot { DiagnosticSnapshot() }
}

private final class PathBox {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

struct ActivityShare: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}
