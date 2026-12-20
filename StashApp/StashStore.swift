import Foundation
import Network

@MainActor
final class StashStore: ObservableObject {
    enum Phase: Equatable {
        case checking
        case needsServer
        case signedOut
        case failed(String)
        case ready
    }

    @Published var phase: Phase = .checking
    @Published var versionText = ""
    enum APIKeyOffer: Equatable {
        case none
        case existing
        case missing
    }

    @Published var apiKeyOffer: APIKeyOffer = .none
    @Published var confirmReplaceKey = false
    var acceptReplace = false
    struct SavedAPIKeyState: Equatable {
        var present = false
        var masked = ""
        var usingHeader = false
        var length = 0
    }

    @Published var savedAPIKey = SavedAPIKeyState()
    @Published var authStatus = ""
    @Published var alertMessage: String?
    @Published var busy = false
    @Published var jobs: [StashJob] = []
    @Published var logs: [StashLogLine] = []
    @Published var socketNote = "Not connected"
    @Published var offline = false

    private let client = StashClient.shared
    private let pathMonitor = NWPathMonitor()
    private var pollTask: Task<Void, Never>?
    private var polling = false
    private var wasInBackground = false
    /// Set while a UI test forces the offline banner. Real path updates wait.
    private var offlineOverride: Bool?

    init() {
        client.onJob = { [weak self] type, job in
            Task { @MainActor in self?.apply(type: type, job: job) }
        }
        client.onLogs = { [weak self] lines in
            Task { @MainActor in self?.append(lines) }
        }
        client.onSocket = { [weak self] note in
            Task { @MainActor in self?.socketChanged(note) }
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied
            let expensive = path.isExpensive
            Task { @MainActor in
                guard let self, self.offlineOverride == nil else { return }
                self.applyPath(offline: offline, expensive: expensive)
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "stash.network"))
    }

    func setOfflineForTest(_ offline: Bool) {
        offlineOverride = offline ? true : nil
        applyPath(offline: offline, expensive: StashNetwork.shared.expensive)
    }

    private func applyPath(offline: Bool, expensive: Bool) {
        let was = self.offline
        self.offline = offline
        StashNetwork.shared.expensive = expensive
        client.setNetworkOffline(offline)
        if !offline, was, phase == .ready, socketNote != "live" {
            startPolling()
        }
    }

    func bootstrap() async {
        StashDebugLog.shared.log(.info, "launch", "bootstrap started")
        phase = .checking
        apiKeyOffer = .none
        guard StashSettings.serverURL.flatMap({ StashSettings.validatedServerURL(from: $0) }) != nil else {
            phase = .needsServer
            refreshAuthStatus()
            return
        }
        StashDebugLog.shared.log(.debug, "auth", StashSettings.usesAPIKey ? "bootstrap requests use the ApiKey header" : "bootstrap requests use the password session")
        do {
            let info = try await client.version()
            versionText = info.version.isEmpty ? info.hash : info.version
            phase = .ready
            client.connectSocket()
            refreshAuthStatus()
        } catch StashAPIError.unauthorized {
            client.disconnectSocket()
            phase = .signedOut
        } catch {
            client.disconnectSocket()
            phase = .failed(StashHTTPFraming.displayError(error.localizedDescription))
        }
    }

    func signIn(username: String, password: String) async {
        busy = true
        defer { busy = false }
        do {
            try await client.login(username: username, password: password)
            StashDebugLog.shared.log(.debug, "auth", "password login succeeded")
            let info = try await client.version()
            versionText = info.version.isEmpty ? info.hash : info.version
            phase = .ready
            client.connectSocket()
            refreshAuthStatus()
            await prepareAPIKeyOffer(force: false)
        } catch {
            alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
        }
    }

    @discardableResult
    func useAPIKey(_ key: String) async -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            alertMessage = "Enter an API key."
            return false
        }
        let snapshot = AuthSnapshot.take()
        busy = true
        defer { busy = false }
        do {
            try storeAPIKey(trimmed, origin: .manual)
            let info = try await confirmAPIKeyWorks()
            versionText = info.version.isEmpty ? info.hash : info.version
            phase = .ready
            client.connectSocket()
            refreshAuthStatus()
            return true
        } catch {
            snapshot.restore()
            refreshAuthStatus()
            alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
            return false
        }
    }

    func continueWithoutPassword() async {
        let snapshot = AuthSnapshot.take()
        busy = true
        defer { busy = false }
        StashSettings.apiKey = nil
        StashSettings.apiKeyOrigin = nil
        StashSettings.authMode = .session
        StashDebugLog.shared.log(.debug, "auth", "continuing without a password or API key")
        do {
            let info = try await client.version()
            versionText = info.version.isEmpty ? info.hash : info.version
            phase = .ready
            client.connectSocket()
            refreshAuthStatus()
        } catch {
            snapshot.restore()
            refreshAuthStatus()
            alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
        }
    }

    @discardableResult
    func rememberServer(_ raw: String, trust: Bool) -> Bool {
        guard let url = StashSettings.validatedServerURL(from: raw) else {
            alertMessage = "Use an http or https address, for example https://stash.example.com."
            return false
        }
        if let previous = StashSettings.serverURL.flatMap({ StashSettings.validatedServerURL(from: $0) }),
           !sameServer(previous, url) {
            StashSettings.clearCookies(for: previous)
            StashSettings.apiKey = nil
            StashSettings.apiKeyOrigin = nil
            StashSettings.authMode = nil
            StashSettings.declinedAPIKeyGenerate = false
            StashDebugLog.shared.add(.diagnostic, "cleared the saved API key because the server changed")
        }
        StashSettings.serverURL = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        StashSettings.trustServerCertificate = trust
        return true
    }

    func saveServer(_ raw: String, trust: Bool) {
        guard rememberServer(raw, trust: trust) else { return }
        client.disconnectSocket()
        Task { await bootstrap() }
    }

    func signOut() async {
        client.disconnectSocket()
        pollTask?.cancel()
        polling = false
        await client.logout()
        StashSettings.apiKey = nil
        StashSettings.apiKeyOrigin = nil
        StashSettings.authMode = nil
        StashSettings.declinedAPIKeyGenerate = false
        apiKeyOffer = .none
        confirmReplaceKey = false
        jobs = []
        logs = []
        socketNote = "Not connected"
        phase = .signedOut
        refreshAuthStatus()
        StashDebugLog.shared.add(.diagnostic, "signed out on this iPhone; the server key was not cleared")
    }

    func prepareAPIKeyOffer(force: Bool) async {
        if !force {
            if StashSettings.usesAPIKey {
                StashDebugLog.shared.log(.debug, "auth", "API key login is already on")
                return
            }
            if StashSettings.declinedAPIKeyGenerate {
                StashDebugLog.shared.log(.debug, "auth", "API key prompt skipped because it was dismissed")
                return
            }
        }
        StashDebugLog.shared.log(.debug, "auth", "checking whether the server has an API key")
        do {
            let key = try await client.readAPIKey()
            if key.isEmpty {
                StashDebugLog.shared.log(.debug, "auth", "server API key present: no")
                apiKeyOffer = .missing
            } else {
                StashDebugLog.shared.log(.debug, "auth", "server API key present: yes")
                apiKeyOffer = .existing
            }
        } catch {
            StashDebugLog.shared.log(.warn, "auth", "could not read the API key: \(error.localizedDescription)")
            alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
        }
    }

    func useExistingAPIKey() async {
        StashDebugLog.shared.log(.debug, "auth", "using the existing server API key")
        busy = true
        defer { busy = false }
        let snapshot = AuthSnapshot.take()
        do {
            let key = try await client.readAPIKey()
            guard !key.isEmpty else {
                StashDebugLog.shared.log(.debug, "auth", "server API key present: no")
                apiKeyOffer = .missing
                return
            }
            try storeAPIKey(key, origin: .account)
            let info = try await confirmAPIKeyWorks()
            versionText = info.version.isEmpty ? info.hash : info.version
            apiKeyOffer = .none
            confirmReplaceKey = false
            phase = .ready
            StashDebugLog.shared.log(.debug, "auth", "saved the existing API key to the Keychain and switched requests to the ApiKey header")
            client.connectSocket()
            alertMessage = "API key login is on. The key is in the Keychain."
        } catch {
            snapshot.restore()
            refreshAuthStatus()
            alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
        }
    }

    func createAPIKey() async {
        StashDebugLog.shared.log(.debug, "auth", "creating an API key")
        busy = true
        defer { busy = false }
        let snapshot = AuthSnapshot.take()
        apiKeyOffer = .none
        let created: String
        do {
            created = try await client.generateAPIKey()
        } catch {
            snapshot.restore()
            refreshAuthStatus()
            alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
            return
        }
        do {
            try storeAPIKey(created, origin: .account)
        } catch {
            refreshAuthStatus()
            alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
            return
        }
        do {
            let info = try await confirmAPIKeyWorks()
            versionText = info.version.isEmpty ? info.hash : info.version
            phase = .ready
            StashDebugLog.shared.log(.debug, "auth", "saved the new API key to the Keychain and switched requests to the ApiKey header")
            client.connectSocket()
            alertMessage = "API key saved in the Keychain. Requests now use it."
        } catch {
            refreshAuthStatus()
            alertMessage = "The new API key is saved. A request with it did not succeed yet. \(StashHTTPFraming.displayError(error.localizedDescription))"
        }
    }

    func replaceAPIKey() async {
        do {
            try await regenerateAPIKey()
            alertMessage = "The new API key is in the Keychain. Other clients still using the old key need this one."
        } catch {
            alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
        }
    }

    /// Replaces the server key and stores the new value only in the Keychain. Throws when that fails.
    func regenerateAPIKey() async throws {
        StashDebugLog.shared.log(.debug, "auth", "replacing the server API key after confirmation")
        busy = true
        defer { busy = false }
        confirmReplaceKey = false
        apiKeyOffer = .none
        let created: String
        do {
            created = try await client.replaceAPIKey()
        } catch {
            refreshAuthStatus()
            throw error
        }
        do {
            try storeAPIKey(created, origin: .account)
        } catch {
            refreshAuthStatus()
            throw StashAPIError.message("Stash replaced the server key, but this iPhone could not save it. \(error.localizedDescription)")
        }
        do {
            let info = try await confirmAPIKeyWorks()
            versionText = info.version.isEmpty ? info.hash : info.version
            phase = .ready
            StashDebugLog.shared.log(.debug, "auth", "saved the replacement API key to the Keychain and switched requests to the ApiKey header")
            client.connectSocket()
        } catch {
            refreshAuthStatus()
            throw StashAPIError.message("The new API key is saved in the Keychain. A request with it did not succeed yet. \(error.localizedDescription)")
        }
    }

    func skipAPIKeyLogin() {
        StashSettings.authMode = .session
        StashSettings.declinedAPIKeyGenerate = true
        apiKeyOffer = .none
        confirmReplaceKey = false
        refreshAuthStatus()
        StashDebugLog.shared.log(.debug, "auth", "API key login dismissed; requests stay on the password session and the server key was not changed")
    }

    func appEnteredBackground() {
        wasInBackground = true
        stopPolling()
        client.suspendSocket()
        StashPlayback.shared.flushResume?()
    }

    func appEnteredForeground() {
        guard wasInBackground else { return }
        wasInBackground = false
        guard phase == .ready else { return }
        client.resumeSocket()
        if socketNote != "live" {
            startPolling()
        }
    }

    func usePasswordSession() {
        StashSettings.authMode = .session
        refreshAuthStatus()
        client.connectSocket()
        StashDebugLog.shared.log(.debug, "auth", "switched back to the password session; the server API key was not changed")
    }

    /// Deletes the key from this iPhone only. The server key is left as it is.
    func removeSavedAPIKey() {
        StashDebugLog.shared.log(.debug, "auth", "removing the API key from the Keychain; the server key was not changed")
        StashSettings.apiKey = nil
        StashSettings.apiKeyOrigin = nil
        if StashSettings.authMode == .apiKey {
            StashSettings.authMode = .session
        }
        refreshAuthStatus()
        client.connectSocket()
    }

    func refreshJobs() async {
        do {
            jobs = try await client.jobs()
        } catch {
            if !polling { alertMessage = StashHTTPFraming.displayError(error.localizedDescription) }
        }
    }

    func refreshLogs(reportError: Bool = true) async {
        do {
            logs = try await client.logs()
        } catch {
            if reportError {
                alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
            }
        }
    }

    func stopJob(_ id: String) async {
        do {
            try await client.stopJob(id: id)
        } catch {
            alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
        }
    }

    func stopAllJobs() async {
        do {
            try await client.stopAllJobs()
        } catch {
            alertMessage = StashHTTPFraming.displayError(error.localizedDescription)
        }
    }

    private struct AuthSnapshot {
        let key: String?
        let origin: StashSettings.APIKeyOrigin?
        let mode: StashSettings.AuthMode?
        let declined: Bool

        static func take() -> AuthSnapshot {
            AuthSnapshot(
                key: StashSettings.apiKey,
                origin: StashSettings.apiKeyOrigin,
                mode: StashSettings.authMode,
                declined: StashSettings.declinedAPIKeyGenerate
            )
        }

        func restore() {
            StashSettings.apiKey = key
            StashSettings.apiKeyOrigin = origin
            StashSettings.authMode = mode
            StashSettings.declinedAPIKeyGenerate = declined
        }
    }

    private func confirmAPIKeyWorks() async throws -> (version: String, hash: String) {
        let info = try await client.version()
        guard info.usedAPIKey else {
            throw StashAPIError.message("The server rejected the API key.")
        }
        StashDebugLog.shared.log(.debug, "auth", "a version request succeeded with the ApiKey header")
        return (info.version, info.hash)
    }

    private func storeAPIKey(_ key: String, origin: StashSettings.APIKeyOrigin) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StashAPIError.message("Enter an API key.")
        }
        StashSettings.apiKey = trimmed
        let loaded = StashKeychain.read(ignoringCache: true)
        guard loaded == trimmed else {
            StashSettings.apiKey = nil
            StashDebugLog.shared.log(.error, "auth", "keychain save failed read-back length=\(trimmed.count)")
            throw StashAPIError.message("The API key could not be saved in the Keychain.")
        }
        StashSettings.apiKeyOrigin = origin
        StashSettings.authMode = .apiKey
        StashSettings.declinedAPIKeyGenerate = false
        StashDebugLog.shared.log(.debug, "auth", "keychain save ok length=\(trimmed.count)")
        refreshAuthStatus()
    }

    func refreshAuthStatus() {
        let key = StashSettings.apiKey ?? ""
        let present = !key.isEmpty
        let next = SavedAPIKeyState(
            present: present,
            masked: StashHTTPFraming.maskedSecret(key),
            usingHeader: StashSettings.usesAPIKey,
            length: key.count
        )
        let changed = next != savedAPIKey
        savedAPIKey = next
        if next.usingHeader {
            authStatus = "Saved in Keychain. Requests use this key."
        } else if present {
            authStatus = "Saved in Keychain. Requests use the password session."
        } else if StashSettings.hasSessionCookie {
            authStatus = "No API key is saved on this iPhone. Requests use the password session."
        } else {
            authStatus = "No API key is in use."
        }
        if changed {
            StashDebugLog.shared.log(.debug, "auth", "api key field \(present ? "masked" : "empty") saved=\(present) using=\(next.usingHeader) length=\(next.length)")
        }
    }

    private func apply(type: String, job: StashJob) {
        if type == "REMOVE" {
            jobs.removeAll { $0.id == job.id }
            return
        }
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.insert(job, at: 0)
        }
    }

    private func append(_ lines: [StashLogLine]) {
        logs.append(contentsOf: lines)
        if logs.count > 400 {
            logs.removeFirst(logs.count - 400)
        }
    }

    private func socketChanged(_ note: String) {
        socketNote = note
        if note == "live" {
            let wasPolling = polling
            stopPolling()
            if wasPolling {
                StashDebugLog.shared.log(.info, "websocket", "polling stopped; socket is live")
            }
            return
        }
        startPolling()
    }

    private func stopPolling() {
        polling = false
        pollTask?.cancel()
        pollTask = nil
    }

    private func startPolling() {
        guard !offline else { return }
        guard !polling else { return }
        polling = true
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshJobs()
                await self?.refreshLogs(reportError: false)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func sameServer(_ lhs: URL, _ rhs: URL) -> Bool {
        let leftPort = lhs.port ?? (lhs.scheme?.lowercased() == "https" ? 443 : 80)
        let rightPort = rhs.port ?? (rhs.scheme?.lowercased() == "https" ? 443 : 80)
        return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.caseInsensitiveCompare(rhs.host ?? "") == .orderedSame
            && leftPort == rightPort
    }
}

final class StashNetwork {
    static let shared = StashNetwork()
    var expensive = false
    private init() {}
}
