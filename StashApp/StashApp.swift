import LocalAuthentication
import SwiftUI

@main
struct StashIOSApp: App {
    private let launchLog: Void = StashDebugLog.shared.start()
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = StashStore()
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = 0

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme((AppAppearance(rawValue: appearanceRaw) ?? .system).colorScheme)
                .task { await store.bootstrap() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: StashStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var locked = StashSettings.faceIDLock
    @State private var lockMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            if store.offline {
                Text("Offline")
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(.orange)
                    .foregroundStyle(.black)
                    .accessibilityIdentifier("offlineBanner")
            }
            switch store.phase {
            case .checking:
                ProgressView("Connecting")
            case .needsServer, .signedOut, .failed:
                SignInView()
            case .ready:
                MainTabView()
            }
        }
        .confirmationDialog("API key login", isPresented: existingKeyPresented, titleVisibility: .visible) {
            Button("Use the existing key") { Task { await store.useExistingAPIKey() } }
            Button("Generate a new key", role: .destructive) { store.confirmReplaceKey = true }
            Button("Not now", role: .cancel) { store.skipAPIKeyLogin() }
        } message: {
            Text("This server already has an API key. Use it for this app? Generating a new key replaces the only key on the server. Other apps and scripts using the old key will stop working until they are updated.")
        }
        .alert("Create an API key?", isPresented: missingKeyPresented) {
            Button("Create API key") { Task { await store.createAPIKey() } }
            Button("Not now", role: .cancel) { store.skipAPIKeyLogin() }
        } message: {
            Text("Stash has no API key yet. Create one and use it for this app? The password is not saved.")
        }
        .alert("Replace the server API key?", isPresented: replaceKeyPresented) {
            Button("Generate a new key", role: .destructive) {
                store.acceptReplace = true
                Task { await store.replaceAPIKey() }
            }
            Button("Cancel", role: .cancel) {
                store.confirmReplaceKey = false
                store.apiKeyOffer = .existing
            }
        } message: {
            Text("This replaces the only API key on the server. Other apps and scripts using the old key will stop working until they are updated.")
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .inactive, .background:
                if phase == .background {
                    store.appEnteredBackground()
                }
                if StashSettings.faceIDLock {
                    locked = true
                }
            case .active:
                store.appEnteredForeground()
                if StashSettings.faceIDLock { locked = true; Task { await unlock() } }
            default:
                break
            }
        }
        .overlay {
            if StashHTTPFraming.shouldCoverLibrary(faceIDLock: StashSettings.faceIDLock, sceneIsActive: scenePhase == .active, locked: locked) {
                VStack(spacing: 12) {
                    Text("Stash4iOS is locked")
                    if let lockMessage {
                        Text(lockMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                    Button("Unlock") { Task { await unlock() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background)
            }
        }
        .alert("Stash4iOS", isPresented: messagePresented) {
            Button("OK", role: .cancel) { store.alertMessage = nil }
        } message: {
            Text(store.alertMessage ?? "")
        }
    }

    private var existingKeyPresented: Binding<Bool> {
        Binding(
            get: { store.apiKeyOffer == .existing && !store.confirmReplaceKey },
            set: { shown in
                if !shown, store.apiKeyOffer == .existing, !store.confirmReplaceKey {
                    store.apiKeyOffer = .none
                }
            }
        )
    }

    private var missingKeyPresented: Binding<Bool> {
        Binding(
            get: { store.apiKeyOffer == .missing },
            set: { shown in
                if !shown, store.apiKeyOffer == .missing {
                    store.apiKeyOffer = .none
                }
            }
        )
    }

    private var replaceKeyPresented: Binding<Bool> {
        Binding(
            get: { store.confirmReplaceKey },
            set: { shown in
                if shown { return }
                let accepted = store.acceptReplace
                store.acceptReplace = false
                store.confirmReplaceKey = false
                if !accepted {
                    store.apiKeyOffer = .existing
                }
            }
        )
    }

    private func unlock() async {
        let context = LAContext()
        var failure: NSError?
        let canEvaluate = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &failure)
        let succeeded: Bool
        if canEvaluate {
            succeeded = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Stash4iOS")) ?? false
        } else {
            succeeded = false
        }
        let decision = StashHTTPFraming.deviceUnlockDecision(canEvaluate: canEvaluate, succeeded: succeeded)
        locked = !decision.unlocked
        lockMessage = decision.message
    }

    private var messagePresented: Binding<Bool> {
        Binding(get: { store.alertMessage != nil }, set: { if !$0 { store.alertMessage = nil } })
    }
}

struct MainTabView: View {
    var body: some View {
        TabView {
            NavigationStack {
                RecentlyAddedView()
                    .navigationDestination(for: Nav.self) { StashDestination(nav: $0) }
            }
            .tabItem { Label("Recently Added", systemImage: "clock") }

            NavigationStack {
                SceneBrowser()
                    .navigationDestination(for: Nav.self) { StashDestination(nav: $0) }
            }
            .tabItem { Label("Scenes", systemImage: "film") }

            NavigationStack {
                PerformerBrowser()
                    .navigationDestination(for: Nav.self) { StashDestination(nav: $0) }
            }
            .tabItem { Label("Performers", systemImage: "person.2") }

            NavigationStack {
                LibraryHome()
            }
            .tabItem { Label("Library", systemImage: "square.grid.2x2") }

            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}

struct SignInView: View {
    @EnvironmentObject private var store: StashStore
    @State private var server = StashSettings.serverURL ?? ""
    @State private var username = ""
    @State private var password = ""
    @State private var trust = StashSettings.trustServerCertificate

    var body: some View {
        NavigationStack {
            Form {
                if case .failed(let message) = store.phase {
                    Text(message).foregroundStyle(.red)
                }
                Section {
                    TextField("Server address", text: $server)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("serverAddress")
                    Toggle("Trust this server's certificate", isOn: $trust)
                    Text("Only for the address above. Use it for a self-signed or private certificate you expect. It does not trust any other server.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Save server") { store.saveServer(server, trust: trust) }
                }
                Section("Password") {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("username")
                    SecureField("Password", text: $password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("password")
                    Button("Sign in") { Task { await signIn() } }
                        .accessibilityIdentifier("signIn")
                        .disabled(store.busy)
                }
                Section("API key") {
                    APIKeyEditor()
                }
                Section {
                    Button("Continue without a password") { Task { await store.continueWithoutPassword() } }
                        .disabled(store.busy)
                }
                Section("Advanced") {
                    NavigationLink("Advanced") { AdvancedSettingsView() }
                        .accessibilityIdentifier("openAdvanced")
                }
            }
            .navigationTitle("Stash4iOS")
            .debugScreen("Sign in")
            .onAppear {
                server = StashSettings.serverURL ?? ""
                trust = StashSettings.trustServerCertificate
                applyUITestLaunchCredentials()
                store.refreshAuthStatus()
            }
            .onChange(of: trust) { _, newValue in
                StashSettings.trustServerCertificate = newValue
            }
        }
    }

    private func signIn() async {
        guard store.rememberServer(server, trust: trust) else { return }
        await store.signIn(username: username, password: password)
    }

    /// UI tests pass the throwaway server through launch arguments. A normal launch ignores them.
    private func applyUITestLaunchCredentials() {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--ui-testing") else { return }
        func value(after flag: String) -> String? {
            guard let index = args.firstIndex(of: flag) else { return nil }
            let next = args.index(after: index)
            guard next < args.endIndex else { return nil }
            let found = args[next]
            guard !found.hasPrefix("-") else { return nil }
            return found
        }
        if let found = value(after: "-stashServer") { server = found }
        if let found = value(after: "-stashUser") { username = found }
        let envPassword = ProcessInfo.processInfo.environment["STASH_UI_PASSWORD"] ?? ""
        if !envPassword.isEmpty { password = envPassword }
    }
}
