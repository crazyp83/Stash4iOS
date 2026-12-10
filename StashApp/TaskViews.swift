import SwiftUI

struct TasksView: View {
    @EnvironmentObject private var store: StashStore
    @State private var rescan = false
    @State private var covers = true
    @State private var previews = true
    @State private var imagePreviews = true
    @State private var sprites = true
    @State private var phashes = true
    @State private var thumbnails = true
    @State private var clipPreviews = false
    @State private var generateCovers = true
    @State private var generateSprites = true
    @State private var generatePreviews = true
    @State private var generateMarkers = true
    @State private var generatePhashes = false
    @State private var generateThumbnails = true
    @State private var overwrite = false
    @State private var tagPerformers = true
    @State private var tagStudios = true
    @State private var tagTags = true
    @State private var cleanDryRun = true
    @State private var cleanGeneratedDryRun = true
    @State private var scrapers: [StashScraper] = []
    @State private var boxes: [StashBoxRef] = []
    @State private var pluginTasks: [StashPluginTask] = []
    @State private var plugins: [StashPlugin] = []
    @State private var identifySource = ""
    @State private var notice: String?

    var body: some View {
        List {
            if let notice { Text(notice).foregroundStyle(.secondary) }
            Section {
                Text(store.socketNote).font(.footnote).foregroundStyle(.secondary)
                if store.jobs.isEmpty {
                    Text("No jobs in the queue.")
                }
                ForEach(store.jobs) { job in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.description)
                        Text(job.status).font(.caption).foregroundStyle(.secondary)
                        if let progress = job.progress, progress > 0 {
                            ProgressView(value: min(max(progress, 0), 1))
                        }
                        if let error = job.error, !error.isEmpty {
                            Text(error).font(.caption).foregroundStyle(.red)
                        }
                    }
                    .swipeActions {
                        if job.status == "RUNNING" || job.status == "READY" || job.status == "STOPPING" {
                            Button("Stop") { Task { await store.stopJob(job.id) } }
                        }
                    }
                }
                Button("Stop all") { Task { await store.stopAllJobs() } }
                    .disabled(store.jobs.isEmpty)
            } header: {
                Text("Queue")
            }

            Section("Scan") {
                Toggle("Rescan unchanged files", isOn: $rescan)
                Toggle("Covers", isOn: $covers)
                Toggle("Previews", isOn: $previews)
                Toggle("Image previews", isOn: $imagePreviews)
                Toggle("Sprites", isOn: $sprites)
                Toggle("Video phashes", isOn: $phashes)
                Toggle("Thumbnails", isOn: $thumbnails)
                Toggle("Clip previews", isOn: $clipPreviews)
                Button("Start scan") { Task { await runScan() } }
            }
            Section("Generate") {
                Toggle("Covers", isOn: $generateCovers)
                Toggle("Sprites", isOn: $generateSprites)
                Toggle("Previews", isOn: $generatePreviews)
                Toggle("Markers", isOn: $generateMarkers)
                Toggle("Phashes", isOn: $generatePhashes)
                Toggle("Image thumbnails", isOn: $generateThumbnails)
                Toggle("Overwrite", isOn: $overwrite)
                Button("Start generate") { Task { await runGenerate() } }
            }
            Section("Auto tag") {
                Toggle("Performers", isOn: $tagPerformers)
                Toggle("Studios", isOn: $tagStudios)
                Toggle("Tags", isOn: $tagTags)
                Button("Start auto tag") { Task { await runAutoTag() } }
            }
            Section("Clean") {
                Toggle("Dry run", isOn: $cleanDryRun)
                Button("Clean metadata") { Task { await runClean() } }
                Toggle("Dry run generated files", isOn: $cleanGeneratedDryRun)
                Button("Clean generated files") { Task { await runCleanGenerated() } }
            }
            Section("Identify") {
                if scrapers.isEmpty && boxes.isEmpty {
                    Text("No scene scrapers or stash-box endpoints are configured.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Source", selection: $identifySource) {
                        Text("Choose").tag("")
                        ForEach(boxes) { box in
                            Text(box.name ?? box.endpoint ?? "Stash-box").tag("box:" + (box.endpoint ?? ""))
                        }
                        ForEach(scrapers) { scraper in
                            Text(scraper.name ?? scraper.id).tag("scraper:" + scraper.id)
                        }
                    }
                    Button("Start identify") { Task { await runIdentify() } }
                        .disabled(identifySource.isEmpty)
                }
            }
            if !pluginTasks.isEmpty {
                Section("Plugin tasks") {
                    ForEach(pluginTasks) { task in
                        Button {
                            Task { await runPlugin(task) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pluginTaskTitle(task))
                                Text(pluginTaskDescription(task))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            Section {
                NavigationLink("Logs", value: Nav.logs)
            }
        }
        .navigationTitle("Tasks")
        .debugScreen("Tasks")
        .navigationDestination(for: Nav.self) { StashDestination(nav: $0) }
        .refreshable { await store.refreshJobs() }
        .task {
            await store.refreshJobs()
            scrapers = (try? await StashClient.shared.scrapers()) ?? []
            pluginTasks = (try? await StashClient.shared.pluginTasks()) ?? []
            plugins = (try? await StashClient.shared.plugins()) ?? []
            if let config = try? await StashClient.shared.configuration() {
                boxes = config.general.stashBoxes ?? []
            }
        }
    }

    private func runScan() async {
        let input = StashGraphQL.scanInput(
            rescan: rescan, covers: covers, previews: previews, imagePreviews: imagePreviews,
            sprites: sprites, phashes: phashes, imagePhashes: false, thumbnails: thumbnails, clipPreviews: clipPreviews
        )
        await start(StashClient.scanMutation, input, "metadataScan", "Scan")
    }

    private func runGenerate() async {
        let input = StashGraphQL.generateInput(
            covers: generateCovers, sprites: generateSprites, previews: generatePreviews,
            markers: generateMarkers, phashes: generatePhashes, imageThumbnails: generateThumbnails, overwrite: overwrite
        )
        await start(StashClient.generateMutation, input, "metadataGenerate", "Generate")
    }

    private func runAutoTag() async {
        let input = StashGraphQL.autoTagInput(performers: tagPerformers, studios: tagStudios, tags: tagTags)
        guard !input.isEmpty else { notice = "Pick at least one auto-tag target."; return }
        await start(StashClient.autoTagMutation, input, "metadataAutoTag", "Auto tag")
    }

    private func runClean() async {
        await start(StashClient.cleanMutation, StashGraphQL.cleanInput(dryRun: cleanDryRun), "metadataClean", "Clean")
    }

    private func runCleanGenerated() async {
        await start(StashClient.cleanGeneratedMutation, StashGraphQL.cleanGeneratedInput(dryRun: cleanGeneratedDryRun), "metadataCleanGenerated", "Clean generated")
    }

    private func runIdentify() async {
        let input: [String: Any]?
        if identifySource.hasPrefix("box:") {
            input = StashGraphQL.identifyInput(scraperID: nil, stashBoxEndpoint: String(identifySource.dropFirst(4)))
        } else if identifySource.hasPrefix("scraper:") {
            input = StashGraphQL.identifyInput(scraperID: String(identifySource.dropFirst(8)), stashBoxEndpoint: nil)
        } else {
            input = nil
        }
        guard let input else { notice = "Choose an identify source."; return }
        await start(StashClient.identifyMutation, input, "metadataIdentify", "Identify")
    }

    private func pluginTaskTitle(_ task: StashPluginTask) -> String {
        let taskName = task.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let pluginName = task.plugin?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pluginName, !pluginName.isEmpty {
            return "\(pluginName): \(taskName?.isEmpty == false ? taskName! : "Task")"
        }
        return taskName?.isEmpty == false ? taskName! : "Task"
    }

    private func pluginTaskDescription(_ task: StashPluginTask) -> String {
        let taskName = task.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let pluginName = task.plugin?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = (taskName?.isEmpty == false) ? taskName! : "this task"
        let pluginLabel = (pluginName?.isEmpty == false) ? pluginName! : "plugin"
        if let pluginID = task.plugin?.id, let plugin = plugins.first(where: { $0.id == pluginID }) {
            let fromTask = plugin.tasks?.first { $0.name == task.name }?.description?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !fromTask.isEmpty { return fromTask }
            let fromPlugin = plugin.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !fromPlugin.isEmpty { return fromPlugin }
        }
        return "Runs \(named) from the \(pluginLabel) plugin."
    }

    private func runPlugin(_ task: StashPluginTask) async {
        guard let pluginID = task.plugin?.id, let name = task.name else { return }
        do {
            let job = try await StashClient.shared.runPluginTask(pluginID: pluginID, taskName: name)
            notice = "Started \(name) (\(job))."
            await store.refreshJobs()
        } catch {
            notice = error.localizedDescription
        }
    }

    private func start(_ query: String, _ input: [String: Any], _ root: String, _ name: String) async {
        do {
            let job = try await StashClient.shared.startJob(query: query, input: input, root: root)
            notice = "Started \(name) (\(job))."
            await store.refreshJobs()
        } catch {
            notice = error.localizedDescription
        }
    }
}

struct LogsView: View {
    @EnvironmentObject private var store: StashStore

    var body: some View {
        List(store.logs) { line in
            VStack(alignment: .leading, spacing: 2) {
                Text("\(line.time) \(line.level)")
                    .font(.caption)
                    .foregroundStyle(color(line.level))
                Text(line.message)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("Logs")
        .refreshable { await store.refreshLogs() }
        .task { await store.refreshLogs() }
    }

    private func color(_ level: String) -> Color {
        switch level.lowercased() {
        case "error": return .red
        case "warning": return .orange
        default: return .secondary
        }
    }
}
