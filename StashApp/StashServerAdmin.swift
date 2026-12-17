import SwiftUI

func friendlyConfigError(_ error: Error) -> String {
    let text = StashHTTPFraming.redact(error.localizedDescription)
    let lower = text.lowercased()
    if lower.contains("unauthorized") || lower.contains("forbidden") || lower.contains("permission") {
        return "This login can't change server settings."
    }
    return text
}

func pluginSettingIsSecret(_ name: String) -> Bool {
    StashHTTPFraming.settingNameLooksSecret(name)
}

struct PluginFieldDraft: Identifiable {
    let id: String
    let pluginID: String
    let name: String
    let title: String
    let detail: String
    let kind: String
    var text: String
    var flag: Bool
}

struct ServerAdminSections: View {
    @State private var boxes: [StashBoxRef] = []
    @State private var scrapers: [StashScraper] = []
    @State private var userAgent = ""
    @State private var certCheck = true
    @State private var tagPatterns = ""
    @State private var plugins: [StashPlugin] = []
    @State private var enabled: [String: Bool] = [:]
    @State private var fields: [PluginFieldDraft] = []
    @State private var maps: [String: [String: Any]] = [:]
    @State private var mapsLoaded = false
    @State private var dlnaName = ""
    @State private var dlnaEnabled = false
    @State private var dlnaPort = ""
    @State private var dlnaSort = ""
    @State private var system: [String: String] = [:]
    @State private var apiKeySet: Bool?
    @State private var allowBlobBackup = false
    @State private var backupBlobs = false
    @State private var confirmBackup = false
    @State private var error: String?
    @State private var notice: String?
    var body: some View {
        Group {
            statusBlock
            securitySection
            providerSection
            scrapingSection
            pluginSection
            dlnaSection
            systemSection
            backupSection
            logsSection
            riskySection
        }
        .confirmationDialog("Back up the database?", isPresented: $confirmBackup, titleVisibility: .visible) {
            Button("Back up") { Task { await runBackup() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(backupBlobs && allowBlobBackup
                ? "Stash writes a backup zip on the server, including blob files. Nothing is deleted."
                : "Stash writes a backup zip on the server. Nothing is deleted.")
        }
    }

    @ViewBuilder
    private var statusBlock: some View {
        if let error {
            Text(error).foregroundStyle(.red)
        }
        if let notice {
            Text(notice).foregroundStyle(.secondary)
        }
    }

    private var securitySection: some View {
        Section {
            LabeledContent("API key", value: apiKeyText)
            Text("The key value is not shown here. Regenerating it is under Risky Actions. The new key is saved in this iPhone's Keychain and is not displayed.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Security")
        }
        .task { await load() }
    }

    private var apiKeyText: String {
        switch apiKeySet {
        case true: return "Set"
        case false: return "Not set"
        case nil: return "—"
        }
    }

    @ViewBuilder
    private var providerSection: some View {
        Section("Metadata providers") {
            if boxes.isEmpty {
                Text("No stash-box endpoints.")
            }
            ForEach(boxes) { box in
                VStack(alignment: .leading, spacing: 2) {
                    Text(box.name ?? "Stash-box")
                    Text(box.endpoint ?? "—")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            if scrapers.isEmpty {
                Text("No scrapers loaded.")
            }
            ForEach(scrapers) { scraper in
                Text(scraper.name ?? scraper.id)
            }
        }
    }

    private var scrapingSection: some View {
        Section {
            TextField("Scraper user agent", text: $userAgent)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Toggle("Check scraper certificates", isOn: $certCheck)
            TextField("Excluded tag patterns", text: $tagPatterns, axis: .vertical)
            Text("One regular expression per line. These values are the ones currently on the server. The browser path for scrapers is left unchanged.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Save scraping") { Task { await saveScraping() } }
                .accessibilityIdentifier("saveScraping")
        } header: {
            Text("Scraping")
        }
    }

    @ViewBuilder
    private var pluginSection: some View {
        Section("Plugins") {
            if plugins.isEmpty {
                Text("None loaded.")
            }
            ForEach(plugins) { plugin in
                Toggle(plugin.name ?? plugin.id, isOn: enabledBinding(plugin))
                if let description = plugin.description, !description.isEmpty {
                    Text(description).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach($fields) { $field in
                pluginField($field)
            }
            Button("Save plugins") { Task { await savePlugins() } }
                .disabled(plugins.isEmpty)
        }
    }

    @ViewBuilder
    private func pluginField(_ field: Binding<PluginFieldDraft>) -> some View {
        if field.wrappedValue.kind == "BOOLEAN" {
            Toggle(field.wrappedValue.title, isOn: field.flag)
        } else {
            TextField(field.wrappedValue.title, text: field.text)
                .keyboardType(field.wrappedValue.kind == "NUMBER" ? .decimalPad : .default)
                .textInputAutocapitalization(.never)
        }
        if !field.wrappedValue.detail.isEmpty {
            Text(field.wrappedValue.detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var dlnaSection: some View {
        Section {
            Toggle("Enabled", isOn: $dlnaEnabled)
            TextField("Server name", text: $dlnaName)
            TextField("Port", text: $dlnaPort).keyboardType(.numberPad)
            TextField("Video sort", text: $dlnaSort)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Text("Empty interface and allow-list values are left as they are on the server.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Save DLNA") { Task { await saveDLNA() } }
        } header: {
            Text("DLNA")
        }
    }

    @ViewBuilder
    private var systemSection: some View {
        Section("System") {
            if system.isEmpty {
                Text("System status was not loaded.")
            }
            ForEach(system.keys.sorted(), id: \.self) { key in
                LabeledContent(key, value: system[key] ?? "—")
            }
        }
    }

    private var backupSection: some View {
        Section {
            Text("Writes a backup zip on the server. This does not delete scenes, generated files, or the current database.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if allowBlobBackup {
                Toggle("Include blob files", isOn: $backupBlobs)
            } else {
                Text("This server is older than Stash 0.31, so the backup does not include blob files.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button("Back up database") { confirmBackup = true }
                .accessibilityIdentifier("backupDatabase")
        } header: {
            Text("Database backup")
        }
    }

    private var logsSection: some View {
        Section {
            NavigationLink("Logs", value: Nav.logs)
        }
    }

    private var riskySection: some View {
        Section {
            NavigationLink {
                RiskyActionsView()
            } label: {
                Label("Risky Actions", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            .accessibilityIdentifier("openRiskyActions")
        } footer: {
            Text("Clean, deleting files, removing a library path, migrations, database import, optimise, and regenerating the API key are on that screen. Each one asks again before it runs.")
        }
    }

    private func enabledBinding(_ plugin: StashPlugin) -> Binding<Bool> {
        Binding(
            get: { enabled[plugin.id] ?? (plugin.enabled ?? false) },
            set: { enabled[plugin.id] = $0 }
        )
    }

    private func load() async {
        do {
            let config = try await StashClient.shared.configuration()
            boxes = config.general.stashBoxes ?? []
            scrapers = (try? await StashClient.shared.scrapers()) ?? []
            let scraping = try await StashClient.shared.scrapingSettings()
            userAgent = scraping.userAgent
            certCheck = scraping.certCheck
            tagPatterns = scraping.excludeTags.joined(separator: "\n")
            let loadedPlugins = (try? await StashClient.shared.plugins()) ?? []
            plugins = loadedPlugins
            var switches: [String: Bool] = [:]
            for plugin in loadedPlugins {
                switches[plugin.id] = enabled[plugin.id] ?? (plugin.enabled ?? false)
            }
            enabled = switches
            if let loadedMaps = try? await StashClient.shared.pluginConfigMap() {
                maps = loadedMaps
                mapsLoaded = true
                fields = fieldsFrom(plugins: loadedPlugins, maps: loadedMaps)
            } else {
                mapsLoaded = false
            }
            let dlna = try await StashClient.shared.dlnaSettings()
            dlnaName = dlna.name
            dlnaEnabled = dlna.enabled
            dlnaPort = dlna.port == 0 ? "" : String(dlna.port)
            dlnaSort = dlna.sort
            system = (try? await StashClient.shared.systemDetails()) ?? [:]
            apiKeySet = try? await StashClient.shared.apiKeyIsSet()
            if let info = try? await StashClient.shared.version() {
                allowBlobBackup = StashHTTPFraming.stashAllowsBlobBackup(info.version)
            } else {
                allowBlobBackup = false
            }
            if !allowBlobBackup { backupBlobs = false }
            error = nil
        } catch {
            self.error = friendlyConfigError(error)
        }
    }

    private func fieldsFrom(plugins: [StashPlugin], maps: [String: [String: Any]]) -> [PluginFieldDraft] {
        var rows: [PluginFieldDraft] = []
        for plugin in plugins {
            let values = maps[plugin.id] ?? [:]
            for setting in plugin.settings ?? [] {
                if pluginSettingIsSecret(setting.name) || pluginSettingIsSecret(setting.displayName ?? "") { continue }
                let kind = setting.type ?? "STRING"
                if kind != "STRING" && kind != "NUMBER" && kind != "BOOLEAN" { continue }
                let value = values[setting.name]
                rows.append(PluginFieldDraft(
                    id: plugin.id + "." + setting.name,
                    pluginID: plugin.id,
                    name: setting.name,
                    title: setting.displayName ?? setting.name,
                    detail: setting.description ?? "",
                    kind: kind,
                    text: pluginFieldText(value),
                    flag: (value as? NSNumber)?.boolValue ?? (value as? Bool ?? false)
                ))
            }
        }
        return rows
    }

    private func pluginFieldText(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    private func saveScraping() async {
        let patterns = tagPatterns
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let input: [String: Any] = [
            "scraperUserAgent": userAgent,
            "scraperCertCheck": certCheck,
            "excludeTagPatterns": patterns
        ]
        do {
            try await StashClient.shared.configureScraping(input)
            notice = "Saved."
            error = nil
            await load()
        } catch {
            self.error = friendlyConfigError(error)
        }
    }

    private func saveDLNA() async {
        var input: [String: Any] = [
            "serverName": dlnaName,
            "enabled": dlnaEnabled,
            "videoSortOrder": dlnaSort
        ]
        if let port = Int(dlnaPort) { input["port"] = port }
        do {
            try await StashClient.shared.configureDLNA(input)
            notice = "Saved."
            error = nil
            await load()
        } catch {
            self.error = friendlyConfigError(error)
        }
    }

    private func savePlugins() async {
        do {
            var switches: [String: Bool] = [:]
            for plugin in plugins {
                switches[plugin.id] = enabled[plugin.id] ?? (plugin.enabled ?? false)
            }
            if !switches.isEmpty {
                try await StashClient.shared.setPluginsEnabled(switches)
            }
            if mapsLoaded {
                let grouped = Dictionary(grouping: fields, by: \.pluginID)
                for (id, rows) in grouped {
                    var next = maps[id] ?? [:]
                    for row in rows {
                        if row.kind == "BOOLEAN" {
                            next[row.name] = row.flag
                        } else if row.kind == "NUMBER" {
                            if let int = Int(row.text) {
                                next[row.name] = int
                            } else if let number = Double(row.text) {
                                next[row.name] = number
                            }
                        } else {
                            next[row.name] = row.text
                        }
                    }
                    try await StashClient.shared.configurePlugin(id: id, input: next)
                }
            }
            notice = mapsLoaded ? "Saved." : "Saved the plugin switches. Plugin values were left unchanged because they could not be read."
            error = nil
            await load()
        } catch {
            self.error = friendlyConfigError(error)
        }
    }

    private func runBackup() async {
        do {
            let path = try await StashClient.shared.backupDatabase(includeBlobs: allowBlobBackup && backupBlobs)
            notice = "Backup written. \(path)"
            error = nil
        } catch {
            self.error = friendlyConfigError(error)
        }
    }
}

struct RiskyConfirm: Identifiable {
    let id = UUID()
    let title: String
    let explanation: String
    let buttonTitle: String
    let word: String?
    let destructive: Bool
    let action: () async throws -> String
}

struct RiskyActionsView: View {
    @EnvironmentObject private var store: StashStore
    @State private var paths: [PathDraft] = []
    @State private var cleanDryRun = true
    @State private var generatedDryRun = true
    @State private var generatedSprites = true
    @State private var generatedScreenshots = true
    @State private var generatedTranscodes = true
    @State private var generatedMarkers = false
    @State private var generatedThumbnails = false
    @State private var generatedBlobs = false
    @State private var screenshotDelete = false
    @State private var screenshotOverwrite = false
    @State private var blobDeleteOld = false
    @State private var migrateBackupPath = ""
    @State private var error: String?
    @State private var notice: String?
    @State private var confirm: RiskyConfirm?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            cleanSection
            generatedSection
            pathSection
            databaseSection
            migrationSection
            apiSection
        }
        .navigationTitle("Risky Actions")
        .sheet(item: $confirm) { item in
            RiskyConfirmSheet(item: item) { message in
                notice = message
                error = nil
                Task { await loadPaths() }
            }
        }
        .task { await loadPaths() }
    }

    private var cleanSection: some View {
        Section {
            Text("Removes library files that are no longer in a stash folder. A dry run changes nothing. Turning dry run off deletes those files.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Toggle("Dry run", isOn: $cleanDryRun)
            Button("Clean metadata", role: .destructive) {
                confirm = RiskyConfirm(
                    title: "Clean metadata",
                    explanation: cleanDryRun
                        ? "This checks which files would be removed and does not delete them."
                        : "This deletes library files that Stash no longer finds in a stash folder. It cannot be undone.",
                    buttonTitle: cleanDryRun ? "Run clean" : "Delete missing files",
                    word: cleanDryRun ? nil : "CLEAN",
                    destructive: !cleanDryRun,
                    action: {
                        let job = try await StashClient.shared.startJob(
                            query: StashClient.cleanMutation,
                            input: StashGraphQL.cleanInput(dryRun: cleanDryRun),
                            root: "metadataClean"
                        )
                        return "Started clean (\(job))."
                    }
                )
            }
        } header: {
            Text("Clean")
        }
    }

    private var generatedSection: some View {
        Section {
            Text("Deletes generated files that no longer belong to a scene, image, or marker. Choose which kinds. A dry run changes nothing.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Toggle("Dry run", isOn: $generatedDryRun)
            Toggle("Sprites", isOn: $generatedSprites)
            Toggle("Screenshots and previews", isOn: $generatedScreenshots)
            Toggle("Transcodes", isOn: $generatedTranscodes)
            Toggle("Marker files", isOn: $generatedMarkers)
            Toggle("Image thumbnails", isOn: $generatedThumbnails)
            Toggle("Blob files", isOn: $generatedBlobs)
            Button("Delete generated files", role: .destructive) {
                confirm = RiskyConfirm(
                    title: "Delete generated files",
                    explanation: generatedDryRun
                        ? "This lists generated files that would be deleted and does not delete them."
                        : "This deletes the selected generated files that no longer have a matching library entry. The video files in your stash folders are not part of this task. It cannot be undone.",
                    buttonTitle: generatedDryRun ? "Run dry run" : "Delete generated files",
                    word: generatedDryRun ? nil : "DELETE",
                    destructive: !generatedDryRun,
                    action: {
                        let input: [String: Any] = [
                            "sprites": generatedSprites,
                            "screenshots": generatedScreenshots,
                            "transcodes": generatedTranscodes,
                            "markers": generatedMarkers,
                            "imageThumbnails": generatedThumbnails,
                            "blobFiles": generatedBlobs,
                            "dryRun": generatedDryRun
                        ]
                        let job = try await StashClient.shared.startJob(
                            query: StashClient.cleanGeneratedMutation,
                            input: input,
                            root: "metadataCleanGenerated"
                        )
                        return "Started generated-file clean (\(job))."
                    }
                )
            }
        } header: {
            Text("Generated files")
        }
    }

    @ViewBuilder
    private var pathSection: some View {
        Section {
            Text("Removing a path stops Stash from scanning that folder. It does not delete the files on disk. Add and edit paths on the previous screen, then save there. Removal is only here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if paths.isEmpty {
                Text("No library paths.")
            }
            ForEach(paths) { path in
                Button(path.path.isEmpty ? "Untitled path" : path.path, role: .destructive) {
                    let removed = path
                    confirm = RiskyConfirm(
                        title: "Remove library path",
                        explanation: "Stop scanning \(removed.path). The files stay on disk. Scan will no longer add scenes from this folder.",
                        buttonTitle: "Remove path",
                        word: "REMOVE",
                        destructive: true,
                        action: {
                            let remaining = paths.filter { $0.id != removed.id }
                            let stashes: [[String: Any]] = remaining.compactMap { draft in
                                let value = draft.path.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !value.isEmpty else { return nil }
                                return ["path": value, "excludeVideo": draft.excludeVideo, "excludeImage": draft.excludeImage]
                            }
                            try await StashClient.shared.configureGeneral(["stashes": stashes])
                            return "Removed the library path."
                        }
                    )
                }
            }
        } header: {
            Text("Library paths")
        }
    }

    private var databaseSection: some View {
        Section {
            Text("Stash 0.32 has no database restore in its API. A backup zip can be created from Stash settings. Putting that zip back is done on the server, outside this app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Optimise rewrites the database to reclaim space. The server is busy until it finishes. It does not delete scenes, but it cannot be undone as a separate step.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Optimise database", role: .destructive) {
                confirm = RiskyConfirm(
                    title: "Optimise database",
                    explanation: "Stash will rewrite its database. Leave this running until the job queue finishes. Do not restore or replace the database file while it runs.",
                    buttonTitle: "Optimise database",
                    word: "OPTIMISE",
                    destructive: true,
                    action: {
                        let job = try await StashClient.shared.startBareJob(query: "mutation { optimiseDatabase }", root: "optimiseDatabase")
                        return "Started optimise (\(job))."
                    }
                )
            }
            Text("A full import wipes the current database and loads whatever is in the metadata directory. Scenes, tags, and markers in the current database are replaced.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Import metadata", role: .destructive) {
                confirm = RiskyConfirm(
                    title: "Import metadata",
                    explanation: "This wipes the current database and imports from the metadata directory. It cannot be undone from this app.",
                    buttonTitle: "Wipe and import",
                    word: "IMPORT",
                    destructive: true,
                    action: {
                        let job = try await StashClient.shared.startBareJob(query: "mutation { metadataImport }", root: "metadataImport")
                        return "Started import (\(job))."
                    }
                )
            }
        } header: {
            Text("Database")
        }
    }

    private var migrationSection: some View {
        Section {
            migrationButton(
                title: "Migrate hash naming",
                explanation: "Moves generated files to the hash naming this server is using. It can take a long time. Library videos in the stash folders are not deleted.",
                button: "Migrate hash naming"
            ) {
                let job = try await StashClient.shared.startBareJob(query: "mutation { migrateHashNaming }", root: "migrateHashNaming")
                return "Started hash migration (\(job))."
            }
            Toggle("Delete screenshot files after", isOn: $screenshotDelete)
            Toggle("Overwrite existing covers", isOn: $screenshotOverwrite)
            migrationButton(
                title: "Migrate scene screenshots",
                explanation: screenshotDelete
                    ? "Copies legacy scene screenshots into blob storage, then deletes the old screenshot files."
                    : "Copies legacy scene screenshots into blob storage. The old screenshot files stay unless you turn on delete.",
                button: "Migrate screenshots"
            ) {
                let job = try await StashClient.shared.startJob(
                    query: "mutation($input: MigrateSceneScreenshotsInput!) { migrateSceneScreenshots(input: $input) }",
                    input: ["deleteFiles": screenshotDelete, "overwriteExisting": screenshotOverwrite],
                    root: "migrateSceneScreenshots"
                )
                return "Started screenshot migration (\(job))."
            }
            Toggle("Delete old blob storage", isOn: $blobDeleteOld)
            migrationButton(
                title: "Migrate blobs",
                explanation: blobDeleteOld
                    ? "Moves blobs to the current storage and then deletes the old blob data."
                    : "Moves blobs to the current storage. The old blob data stays unless you turn on delete.",
                button: "Migrate blobs"
            ) {
                let job = try await StashClient.shared.startJob(
                    query: "mutation($input: MigrateBlobsInput!) { migrateBlobs(input: $input) }",
                    input: ["deleteOld": blobDeleteOld],
                    root: "migrateBlobs"
                )
                return "Started blob migration (\(job))."
            }
            TextField("Schema migration backup path", text: $migrateBackupPath)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Text("Runs a pending database schema migration. Stash writes a backup to the path you type. This app does not choose a path for you.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Migrate database schema", role: .destructive) {
                let path = migrateBackupPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty else {
                    error = "Type a backup path before the schema migration."
                    return
                }
                confirm = RiskyConfirm(
                    title: "Migrate database schema",
                    explanation: "Applies pending schema changes and writes a backup to \(path). Do this only when you mean to migrate this server.",
                    buttonTitle: "Migrate schema",
                    word: "MIGRATE",
                    destructive: true,
                    action: {
                        let job = try await StashClient.shared.startJob(
                            query: "mutation($input: MigrateInput!) { migrate(input: $input) }",
                            input: ["backupPath": path],
                            root: "migrate"
                        )
                        return "Started schema migration (\(job))."
                    }
                )
            }
        } header: {
            Text("Migrations")
        }
    }

    private var apiSection: some View {
        Section {
            Text("Stash keeps one API key. Regenerating it makes the previous key stop working in every other app and script. This iPhone stores the new key in the Keychain. The value is never shown.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Regenerate API key", role: .destructive) {
                confirm = RiskyConfirm(
                    title: "Regenerate API key",
                    explanation: "The current server API key will stop working. This iPhone saves the new key in the Keychain and does not show it.",
                    buttonTitle: "Regenerate API key",
                    word: "REGENERATE",
                    destructive: true,
                    action: {
                        try await store.regenerateAPIKey()
                        return "The new API key is in the Keychain. It is not shown."
                    }
                )
            }
        } header: {
            Text("API key")
        }
    }

    private func migrationButton(
        title: String,
        explanation: String,
        button: String,
        action: @escaping () async throws -> String
    ) -> some View {
        Button(button, role: .destructive) {
            confirm = RiskyConfirm(
                title: title,
                explanation: explanation,
                    buttonTitle: button,
                    word: "MIGRATE",
                destructive: true,
                action: action
            )
        }
    }

    private func loadPaths() async {
        do {
            let config = try await StashClient.shared.configuration()
            paths = (config.general.stashes ?? []).map {
                PathDraft(path: $0.path ?? "", excludeVideo: $0.excludeVideo ?? false, excludeImage: $0.excludeImage ?? false)
            }
        } catch {
            self.error = friendlyConfigError(error)
        }
    }
}

struct RiskyConfirmSheet: View {
    let item: RiskyConfirm
    var finished: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Text(item.explanation)
                if let word = item.word {
                    Text("Type \(word) to continue.")
                    TextField(word, text: $typed)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("riskyConfirmText")
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                Button(item.buttonTitle, role: item.destructive ? .destructive : nil) {
                    Task { await run() }
                }
                .disabled(busy || typedWordMismatch)
                .accessibilityIdentifier("riskyConfirmButton")
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private var typedWordMismatch: Bool {
        guard let word = item.word else { return false }
        return typed != word
    }

    private func run() async {
        if let word = item.word, typed != word { return }
        busy = true
        defer { busy = false }
        do {
            let message = try await item.action()
            finished(message)
            dismiss()
        } catch {
            self.error = friendlyConfigError(error)
        }
    }
}
