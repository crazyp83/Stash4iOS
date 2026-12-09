import Foundation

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
    @Published var offerGenerateKey = false
    @Published var alertMessage: String?
    @Published var busy = false
    @Published var jobs: [StashJob] = []
    @Published var logs: [StashLogLine] = []
    @Published var socketNote = "Not connected"

    private let client = StashClient.shared
    private var pollTask: Task<Void, Never>?
    private var polling = false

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
    }

    func bootstrap() async {
        StashDebugLog.shared.log(.info, "launch", "bootstrap started")
        phase = .checking
        offerGenerateKey = false
        guard StashSettings.serverURL.flatMap({ StashSettings.validatedServerURL(from: $0) }) != nil else {
            phase = .needsServer
            return
        }
        do {
            let info = try await client.version()
            versionText = info.version.isEmpty ? info.hash : info.version
            await adoptAPIKey()
            phase = .ready
            client.connectSocket()
        } catch StashAPIError.unauthorized {
            client.disconnectSocket()
            phase = .signedOut
        } catch {
            client.disconnectSocket()
            phase = .failed(error.localizedDescription)
        }
    }

    func signIn(username: String, password: String) async {
        busy = true
        defer { busy = false }
        do {
            try await client.login(username: username, password: password)
            let info = try await client.version()
            versionText = info.version.isEmpty ? info.hash : info.version
            await adoptAPIKey()
            phase = .ready
            client.connectSocket()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func useAPIKey(_ key: String) async {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            alertMessage = "Enter an API key."
            return
        }
        let previous = StashSettings.apiKey
        let previousOrigin = StashSettings.apiKeyOrigin
        busy = true
        defer { busy = false }
        StashSettings.apiKey = trimmed
        StashSettings.apiKeyOrigin = .manual
        do {
            let info = try await client.version()
            versionText = info.version.isEmpty ? info.hash : info.version
            await adoptAPIKey()
            phase = .ready
            client.connectSocket()
        } catch {
            StashSettings.apiKey = previous
            StashSettings.apiKeyOrigin = previousOrigin
            alertMessage = error.localizedDescription
        }
    }

    func continueWithoutPassword() async {
        let previous = StashSettings.apiKey
        let previousOrigin = StashSettings.apiKeyOrigin
        busy = true
        defer { busy = false }
        StashSettings.apiKey = nil
        StashSettings.apiKeyOrigin = nil
        do {
            let info = try await client.version()
            versionText = info.version.isEmpty ? info.hash : info.version
            await adoptAPIKey()
            phase = .ready
            client.connectSocket()
        } catch {
            StashSettings.apiKey = previous
            StashSettings.apiKeyOrigin = previousOrigin
            alertMessage = error.localizedDescription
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
        jobs = []
        logs = []
        socketNote = "Not connected"
        phase = .signedOut
        StashDebugLog.shared.add(.diagnostic, "signed out on this iPhone; the server key was not cleared")
    }

    func createAPIKey() async {
        busy = true
        defer { busy = false }
        do {
            let existing = try await client.readAPIKey()
            if !existing.isEmpty {
                StashSettings.apiKey = existing
                StashSettings.apiKeyOrigin = .account
                offerGenerateKey = false
                alertMessage = "This server already has an API key. It was saved on this iPhone."
                return
            }
            let created = try await client.generateAPIKey()
            StashSettings.apiKey = created
            StashSettings.apiKeyOrigin = .account
            StashSettings.declinedAPIKeyGenerate = false
            offerGenerateKey = false
            StashDebugLog.shared.add(.diagnostic, "saved a new API key")
            alertMessage = "API key saved in the Keychain."
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func declineAPIKey() {
        StashSettings.declinedAPIKeyGenerate = true
        offerGenerateKey = false
        StashDebugLog.shared.add(.diagnostic, "left the server without an API key")
    }

    func refreshJobs() async {
        do {
            jobs = try await client.jobs()
        } catch {
            if !polling { alertMessage = error.localizedDescription }
        }
    }

    func refreshLogs() async {
        do {
            logs = try await client.logs()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func stopJob(_ id: String) async {
        do {
            try await client.stopJob(id: id)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func stopAllJobs() async {
        do {
            try await client.stopAllJobs()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func adoptAPIKey() async {
        do {
            let key = try await client.readAPIKey()
            if key.isEmpty {
                if !StashSettings.declinedAPIKeyGenerate {
                    offerGenerateKey = true
                }
                return
            }
            StashSettings.apiKey = key
            StashSettings.apiKeyOrigin = .account
            StashDebugLog.shared.add(.diagnostic, "saved API key from the server")
        } catch {
            StashDebugLog.shared.add(.error, "could not read the API key: \(error.localizedDescription)", isError: true)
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
            polling = false
            pollTask?.cancel()
            pollTask = nil
            return
        }
        startPolling()
    }

    private func startPolling() {
        guard !polling else { return }
        polling = true
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshJobs()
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
