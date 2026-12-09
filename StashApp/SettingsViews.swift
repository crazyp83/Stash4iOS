import LocalAuthentication
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: StashStore
    @AppStorage(AppAppearance.storageKey) private var appearance = 0
    @State private var server = StashSettings.serverURL ?? ""
    @State private var trust = StashSettings.trustServerCertificate
    @State private var showDebug = false
    @State private var confirmSignOut = false

    var body: some View {
        Form {
            Section {
                TextField("Server address", text: $server)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Toggle("Trust this server's certificate", isOn: $trust)
                Text("Only for the server address you save. Turn this on when that server uses a self-signed or private certificate you expect. It applies to this app's requests to that host and port, and to nowhere else. Leave it off for a normal public certificate. Video playback uses the system player.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Save server") {
                    store.saveServer(server, trust: trust)
                }
                Button("Test connection") { Task { await store.bootstrap() } }
                if !store.versionText.isEmpty {
                    LabeledContent("Stash", value: store.versionText)
                }
            } header: {
                Text("This iPhone")
            } footer: {
                Text("The API key is stored in the Keychain. Signing out removes it from this iPhone and does not delete it on the server.")
            }

            Section {
                APIKeyEditor()
                Text(store.authStatus.isEmpty ? "No API key is in use." : store.authStatus)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if StashSettings.usesAPIKey {
                    Button("Switch back to password") { store.usePasswordSession() }
                } else {
                    Button("Set up API key login") { Task { await store.prepareAPIKeyOffer(force: true) } }
                }
            } header: {
                Text("API key login")
            } footer: {
                Text("Stash keeps one API key per user. Generating a new key makes the old one stop working in every other app and script until they are updated. Switching back stops sending the key from this iPhone and does not delete it on the server. The password is never stored.")
            }

            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    Text("System").tag(0)
                    Text("Light").tag(1)
                    Text("Dark").tag(2)
                }
            }

            Section("Server") {
                NavigationLink("Stash settings", value: Nav.serverSettings)
                Button("Sign out", role: .destructive) { confirmSignOut = true }
            }

            Section {
                Toggle("Debug logging", isOn: Binding(
                    get: { StashSettings.debugLogging },
                    set: { enabled in
                        StashSettings.debugLogging = enabled
                        StashDebugLog.shared.log(.info, "settings", enabled ? "debug logging on" : "debug logging off", force: true)
                    }
                ))
                Text("On from the first launch. It records requests, sign-in, playback, and the screens you open. API keys, passwords, and cookies are left out. Turn it off when you do not need that detail.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Debug") { showDebug = true }
            }
        }
        .navigationTitle("Settings")
        .debugScreen("Settings")
        .navigationDestination(for: Nav.self) { StashDestination(nav: $0) }
        .sheet(isPresented: $showDebug) {
            NavigationStack {
                DebugScreen()
                    .navigationTitle("Debug")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { showDebug = false }
                        }
                    }
            }
        }
        .confirmationDialog("Sign out on this iPhone?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await store.signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the session and the saved API key from this iPhone. The key on the server stays.")
        }
        .onAppear {
            server = StashSettings.serverURL ?? ""
            trust = StashSettings.trustServerCertificate
            store.refreshAuthStatus()
        }
        .onChange(of: trust) { _, newValue in
            StashSettings.trustServerCertificate = newValue
        }
    }

}

struct APIKeyEditor: View {
    @EnvironmentObject private var store: StashStore
    @State private var draft = ""
    @State private var revealed = ""
    @State private var showing = false
    @State private var replacing = false
    @State private var confirmRemove = false
    @State private var authError: String?

    var body: some View {
        let saved = store.savedAPIKey
        Group {
            if saved.present, !replacing {
                VStack(alignment: .leading, spacing: 4) {
                    Text("API key")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(showing ? revealed : saved.masked)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                }
                Text(saved.usingHeader ? "Saved in Keychain. Auth is using this key." : "Saved in Keychain. Auth is using the password session.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let authError {
                    Text(authError).font(.footnote).foregroundStyle(.red)
                }
                if showing {
                    Button("Hide") { hide() }
                } else {
                    Button("Show") { Task { await show() } }
                }
                Button("Replace") {
                    hide()
                    draft = ""
                    replacing = true
                }
                Button("Remove", role: .destructive) { confirmRemove = true }
            } else {
                SecureField(replacing ? "New API key" : "API key", text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(replacing ? "Save replacement" : "Use API key") { Task { await save() } }
                    .disabled(store.busy)
                if replacing {
                    Button("Cancel") {
                        replacing = false
                        draft = ""
                    }
                }
            }
        }
        .confirmationDialog("Remove the API key from this iPhone?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove from Keychain", role: .destructive) {
                hide()
                store.removeSavedAPIKey()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the key from the Keychain on this iPhone. The key on the server stays.")
        }
        .onAppear {
            store.refreshAuthStatus()
            logDisplay("load")
        }
        .onDisappear { hide() }
        .onChange(of: store.savedAPIKey) { _, newValue in
            if !newValue.present {
                hide()
                replacing = false
                draft = ""
            }
            logDisplay("refresh")
        }
    }

    private func save() async {
        let typed = draft
        if await store.useAPIKey(typed) {
            draft = ""
            replacing = false
        }
    }

    private func show() async {
        let context = LAContext()
        var failure: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &failure) else {
            authError = "Set a device passcode to show the API key."
            StashDebugLog.shared.log(.debug, "auth", "api key reveal unavailable")
            return
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Show the Stash API key saved in the Keychain.")
            guard ok, let key = StashSettings.apiKey, !key.isEmpty else {
                StashDebugLog.shared.log(.debug, "auth", "api key reveal declined")
                return
            }
            revealed = key
            showing = true
            authError = nil
            StashDebugLog.shared.log(.debug, "auth", "api key field revealed length=\(key.count)")
        } catch {
            StashDebugLog.shared.log(.debug, "auth", "api key reveal declined")
        }
    }

    private func hide() {
        if showing {
            StashDebugLog.shared.log(.debug, "auth", "api key field hidden")
        }
        revealed = ""
        showing = false
    }

    private func logDisplay(_ event: String) {
        let saved = store.savedAPIKey
        StashDebugLog.shared.log(.debug, "auth", "api key field \(event) \(saved.present ? "masked" : "empty") saved=\(saved.present) using=\(saved.usingHeader) length=\(saved.length)")
    }
}

struct ServerSettingsView: View {
    @State private var config: ServerConfig?
    @State private var plugins: [StashPlugin] = []
    @State private var scrapers: [StashScraper] = []
    @State private var error: String?
    @State private var notice: String?
    @State private var parallel = ""
    @State private var logLevel = "Info"
    @State private var logAccess = false
    @State private var logOut = false
    @State private var calculateMD5 = false
    @State private var previewAudio = false
    @State private var previewSegments = ""
    @State private var previewDuration = ""
    @State private var previewExcludeStart = ""
    @State private var previewExcludeEnd = ""
    @State private var writeThumbnails = false
    @State private var galleriesFromFolders = false
    @State private var username = ""
    @State private var password = ""
    @State private var maxSessionAge = ""
    @State private var paths: [PathDraft] = []
    @State private var language = ""
    @State private var wallShowTitle = false
    @State private var soundOnPreview = false
    @State private var showScrubber = false
    @State private var maximumLoop = ""
    @State private var autostart = false
    @State private var studioAsText = false
    @State private var disableCustomizations = false
    @State private var noBrowser = false
    @State private var notifications = false
    @State private var cssEnabled = false
    @State private var javascriptEnabled = false

    var body: some View {
        Form {
            if let error { Text(error).foregroundStyle(.red) }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            if config == nil && error == nil { ProgressView() }
            Section("General") {
                TextField("Parallel tasks", text: $parallel).keyboardType(.numberPad)
                Picker("Log level", selection: $logLevel) {
                    ForEach(["Trace", "Debug", "Info", "Warning", "Error"], id: \.self) { Text($0).tag($0) }
                }
                Toggle("Log HTTP access", isOn: $logAccess)
                Toggle("Log to stderr", isOn: $logOut)
                Toggle("Calculate MD5", isOn: $calculateMD5)
                Toggle("Preview audio", isOn: $previewAudio)
                TextField("Preview segments", text: $previewSegments).keyboardType(.numberPad)
                TextField("Preview segment seconds", text: $previewDuration).keyboardType(.decimalPad)
                TextField("Exclude start", text: $previewExcludeStart)
                TextField("Exclude end", text: $previewExcludeEnd)
                Toggle("Write image thumbnails", isOn: $writeThumbnails)
                Toggle("Create galleries from folders", isOn: $galleriesFromFolders)
                TextField("Session age (seconds)", text: $maxSessionAge).keyboardType(.numberPad)
                TextField("Username", text: $username)
                    .textInputAutocapitalization(.never)
                SecureField("New password", text: $password)
                Text("A new password is sent only if you type one. Changing the username needs a new password too. An empty password is never sent, so this cannot clear the server password.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Save general") { Task { await saveGeneral() } }
                    .disabled(config == nil)
            }
            Section("Library paths") {
                ForEach($paths) { $path in
                    TextField("Path", text: $path.path)
                    Toggle("Exclude video", isOn: $path.excludeVideo)
                    Toggle("Exclude images", isOn: $path.excludeImage)
                }
                .onDelete { paths.remove(atOffsets: $0) }
                Button("Add path") { paths.append(PathDraft()) }
                Button("Save library paths") { Task { await savePaths() } }
                    .disabled(config == nil)
            }
            if let general = config?.general {
                Section("Paths") {
                    readOnly("Database", general.databasePath)
                    readOnly("Generated", general.generatedPath)
                    readOnly("Cache", general.cachePath)
                    readOnly("Blobs", general.blobsPath)
                    readOnly("Metadata", general.metadataPath)
                    readOnly("Scrapers folder", general.scrapersPath)
                    readOnly("Plugins folder", general.pluginsPath)
                    readOnly("Hash algorithm", general.videoFileNamingAlgorithm)
                }
            }
            Section("Interface") {
                TextField("Language", text: $language)
                Toggle("Wall titles", isOn: $wallShowTitle)
                Toggle("Sound on preview", isOn: $soundOnPreview)
                Toggle("Show scrubber", isOn: $showScrubber)
                TextField("Max loop seconds", text: $maximumLoop).keyboardType(.numberPad)
                Toggle("Autostart video", isOn: $autostart)
                Toggle("Studio as text", isOn: $studioAsText)
                Toggle("Disable customizations", isOn: $disableCustomizations)
                Toggle("No browser on startup", isOn: $noBrowser)
                Toggle("Desktop notifications", isOn: $notifications)
                Toggle("Custom CSS enabled", isOn: $cssEnabled)
                Toggle("Custom JavaScript enabled", isOn: $javascriptEnabled)
                Button("Save interface") { Task { await saveInterface() } }
            }
            Section("Plugins") {
                if plugins.isEmpty { Text("None loaded.") }
                ForEach(plugins) { plugin in
                    VStack(alignment: .leading) {
                        Text(plugin.name ?? plugin.id)
                        Text([plugin.version, (plugin.enabled ?? false) ? "Enabled" : "Disabled"].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                        if let description = plugin.description, !description.isEmpty {
                            Text(description).font(.caption)
                        }
                    }
                }
            }
            Section("Scrapers") {
                if scrapers.isEmpty { Text("None loaded.") }
                ForEach(scrapers) { scraper in
                    Text(scraper.name ?? scraper.id)
                }
            }
        }
        .navigationTitle("Stash settings")
        .task { await load() }
    }

    private func readOnly(_ title: String, _ value: String?) -> some View {
        LabeledContent(title, value: value?.isEmpty == false ? value! : "—")
    }

    private func load() async {
        do {
            let loaded = try await StashClient.shared.configuration()
            config = loaded
            let general = loaded.general
            parallel = general.parallelTasks.map(String.init) ?? ""
            logLevel = general.logLevel ?? "Info"
            logAccess = general.logAccess ?? false
            logOut = general.logOut ?? false
            calculateMD5 = general.calculateMD5 ?? false
            previewAudio = general.previewAudio ?? false
            previewSegments = general.previewSegments.map(String.init) ?? ""
            previewDuration = general.previewSegmentDuration.map { String($0) } ?? ""
            previewExcludeStart = general.previewExcludeStart ?? ""
            previewExcludeEnd = general.previewExcludeEnd ?? ""
            writeThumbnails = general.writeImageThumbnails ?? false
            galleriesFromFolders = general.createGalleriesFromFolders ?? false
            username = general.username ?? ""
            maxSessionAge = general.maxSessionAge.map(String.init) ?? ""
            paths = (general.stashes ?? []).map {
                PathDraft(path: $0.path ?? "", excludeVideo: $0.excludeVideo ?? false, excludeImage: $0.excludeImage ?? false)
            }
            let interface = loaded.interface
            language = interface.language ?? ""
            wallShowTitle = interface.wallShowTitle ?? false
            soundOnPreview = interface.soundOnPreview ?? false
            showScrubber = interface.showScrubber ?? false
            maximumLoop = interface.maximumLoopDuration.map(String.init) ?? ""
            autostart = interface.autostartVideo ?? false
            studioAsText = interface.showStudioAsText ?? false
            disableCustomizations = interface.disableCustomizations ?? false
            noBrowser = interface.noBrowser ?? false
            notifications = interface.notificationsEnabled ?? false
            cssEnabled = interface.cssEnabled ?? false
            javascriptEnabled = interface.javascriptEnabled ?? false
            plugins = (try? await StashClient.shared.plugins()) ?? []
            scrapers = (try? await StashClient.shared.scrapers()) ?? []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func saveGeneral() async {
        var input: [String: Any] = [
            "logLevel": logLevel,
            "logAccess": logAccess,
            "logOut": logOut,
            "calculateMD5": calculateMD5,
            "previewAudio": previewAudio,
            "previewExcludeStart": previewExcludeStart,
            "previewExcludeEnd": previewExcludeEnd,
            "writeImageThumbnails": writeThumbnails,
            "createGalleriesFromFolders": galleriesFromFolders
        ]
        if let value = Int(parallel) { input["parallelTasks"] = value }
        if let value = Int(previewSegments) { input["previewSegments"] = value }
        if let value = Double(previewDuration) { input["previewSegmentDuration"] = value }
        if let value = Int(maxSessionAge) { input["maxSessionAge"] = value }
        let typedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let typedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if typedUsername != (config?.general.username ?? "") {
            guard !typedPassword.isEmpty else {
                error = "Enter a new password to change the username. The app will not send a blank password."
                return
            }
            input["username"] = typedUsername
            input["password"] = typedPassword
        } else if !typedPassword.isEmpty {
            input["password"] = typedPassword
        }
        await sendGeneral(input)
        password = ""
    }

    private func savePaths() async {
        let stashes: [[String: Any]] = paths.compactMap { draft in
            let path = draft.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return nil }
            return ["path": path, "excludeVideo": draft.excludeVideo, "excludeImage": draft.excludeImage]
        }
        await sendGeneral(["stashes": stashes])
    }

    private func sendGeneral(_ input: [String: Any]) async {
        do {
            try await StashClient.shared.configureGeneral(input)
            notice = "Saved."
            error = nil
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func saveInterface() async {
        var input: [String: Any] = [
            "language": language,
            "wallShowTitle": wallShowTitle,
            "soundOnPreview": soundOnPreview,
            "showScrubber": showScrubber,
            "autostartVideo": autostart,
            "showStudioAsText": studioAsText,
            "disableCustomizations": disableCustomizations,
            "noBrowser": noBrowser,
            "notificationsEnabled": notifications,
            "cssEnabled": cssEnabled,
            "javascriptEnabled": javascriptEnabled
        ]
        if let value = Int(maximumLoop) { input["maximumLoopDuration"] = value }
        do {
            try await StashClient.shared.configureInterface(input)
            notice = "Saved."
            error = nil
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct PathDraft: Identifiable {
    let id = UUID()
    var path = ""
    var excludeVideo = false
    var excludeImage = false
}
