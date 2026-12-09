import AVKit
import Combine
import SwiftUI

struct SceneBrowser: View {
    var lockedPerformerID: String?
    var lockedStudioID: String?
    var lockedTagID: String?
    var lockedGroupID: String?
    var title = "Scenes"

    @StateObject private var model = PageModel<StashScene>()
    @State private var query = ""
    @State private var committed = ""
    @State private var sort = "date"
    @State private var direction = "DESC"
    @State private var grid = true
    @State private var showFilters = false
    @State private var draft = SceneFilterDraft()
    @State private var saved: [SavedFilterItem] = []
    @AppStorage("sceneLayoutGrid") private var storedGrid = true

    private var loadKey: String {
        let lock = [lockedPerformerID, lockedStudioID, lockedTagID, lockedGroupID].compactMap { $0 }.joined(separator: ",")
        if let savedID = draft.savedID {
            return "saved|\(savedID)|\(committed)|\(sort)|\(direction)|\(lock)"
        }
        return [
            committed, sort, direction, lock,
            draft.tagIDs.joined(separator: ","),
            draft.performerIDs.joined(separator: ","),
            draft.studioIDs.joined(separator: ","),
            String(draft.ratingAtLeast),
            String(draft.organized),
            draft.dateFrom, draft.dateTo, draft.resolution,
            draft.durationMin, draft.durationMax, draft.oCounter,
            draft.includeChildTags ? "1" : "0"
        ].joined(separator: "|")
    }

    var body: some View {
        VStack(spacing: 0) {
            if let error = model.error {
                Text(error).foregroundStyle(.red).padding(.horizontal)
            } else if !model.loading && model.items.isEmpty {
                Text("No scenes.").foregroundStyle(.secondary).padding(.top, 24)
            }
            if grid {
                ScrollView {
                    VStack {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], spacing: 12) {
                            ForEach(model.items) { scene in
                                sceneLink(scene, card: true)
                            }
                        }
                        .padding(12)
                        if model.loading { ProgressView().padding() }
                    }
                }
            } else {
                List {
                    ForEach(model.items) { scene in
                        sceneLink(scene, card: false)
                    }
                    if model.loading { ProgressView() }
                }
            }
        }
        .navigationTitle(title)
        .debugScreen("Scenes")
        .searchable(text: $query)
        .refreshable { await reload() }
        .toolbar { toolbar }
        .sheet(isPresented: $showFilters) {
            SceneFilterSheet(draft: $draft, saved: saved)
        }
        .task(id: loadKey) { await reload() }
        .task {
            grid = storedGrid
            saved = (try? await StashClient.shared.savedFilters(mode: "SCENES")) ?? []
        }
        .onChange(of: query) { _, newValue in
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if query == newValue { committed = newValue }
            }
        }
        .onChange(of: grid) { _, newValue in storedGrid = newValue }
    }

    private func sceneLink(_ scene: StashScene, card: Bool) -> some View {
        NavigationLink(value: Nav.scene(scene.id)) {
            if card {
                SceneCard(scene: scene)
            } else {
                SceneRow(scene: scene)
            }
        }
        .buttonStyle(.plain)
        .task { await model.loadMoreIfNeeded(currentID: scene.id, fetch: fetch) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { showFilters = true } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                .accessibilityLabel("Filters")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Sort", selection: $sort) {
                    Text("Date").tag("date")
                    Text("Title").tag("title")
                    Text("Rating").tag("rating")
                    Text("Duration").tag("duration")
                    Text("O counter").tag("o_counter")
                    Text("Play count").tag("play_count")
                    Text("Last played").tag("last_played_at")
                    Text("Created").tag("created_at")
                    Text("Updated").tag("updated_at")
                    Text("Random").tag("random")
                }
                Picker("Direction", selection: $direction) {
                    Text("Ascending").tag("ASC")
                    Text("Descending").tag("DESC")
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { grid.toggle() } label: {
                Image(systemName: grid ? "list.bullet" : "square.grid.2x2")
            }
            .accessibilityLabel(grid ? "List" : "Grid")
        }
    }

    private func reload() async {
        await model.reload(fetch: fetch)
    }

    private func fetch(_ page: Int) async throws -> (count: Int, items: [StashScene]) {
        try await StashClient.shared.scenes(makeQuery(page: page))
    }

    private func makeQuery(page: Int) -> StashGraphQL.SceneQuery {
        var sceneQuery = StashGraphQL.SceneQuery()
        sceneQuery.page = page
        sceneQuery.text = committed
        sceneQuery.sort = sort
        sceneQuery.direction = direction
        if draft.savedID != nil {
            var object = draft.savedObject
            mergeLock(&object)
            sceneQuery.savedObjectFilter = object
            if let savedSort = draft.savedSort { sceneQuery.sort = savedSort }
            if let savedDirection = draft.savedDirection { sceneQuery.direction = savedDirection }
            if committed.isEmpty, let savedQuery = draft.savedQuery { sceneQuery.text = savedQuery }
            return sceneQuery
        }
        sceneQuery.tagIDs = draft.tagIDs
        sceneQuery.includeChildTags = draft.includeChildTags
        sceneQuery.performerIDs = draft.performerIDs
        sceneQuery.studioIDs = draft.studioIDs
        if let lockedPerformerID { sceneQuery.performerIDs.append(lockedPerformerID) }
        if let lockedStudioID { sceneQuery.studioIDs.append(lockedStudioID) }
        if let lockedTagID { sceneQuery.tagIDs.append(lockedTagID) }
        if let lockedGroupID { sceneQuery.groupIDs = [lockedGroupID] }
        if draft.ratingAtLeast > 0 { sceneQuery.ratingAtLeast = Int(draft.ratingAtLeast) }
        if draft.organized == 1 { sceneQuery.organized = true }
        if draft.organized == 2 { sceneQuery.organized = false }
        sceneQuery.dateFrom = draft.dateFrom
        sceneQuery.dateTo = draft.dateTo
        sceneQuery.resolution = draft.resolution
        sceneQuery.durationMin = Int(draft.durationMin)
        sceneQuery.durationMax = Int(draft.durationMax)
        sceneQuery.oCounterGreaterThan = Int(draft.oCounter)
        return sceneQuery
    }

    private func mergeLock(_ object: inout [String: Any]) {
        if let lockedPerformerID {
            object["performers"] = ["value": [lockedPerformerID], "modifier": "INCLUDES"]
        }
        if let lockedStudioID {
            object["studios"] = ["value": [lockedStudioID], "modifier": "INCLUDES", "depth": -1]
        }
        if let lockedTagID {
            object["tags"] = ["value": [lockedTagID], "modifier": "INCLUDES", "depth": -1]
        }
        if let lockedGroupID {
            object["groups"] = ["value": [lockedGroupID], "modifier": "INCLUDES", "depth": -1]
        }
    }
}

struct SceneFilterDraft {
    var tagIDs: [String] = []
    var tagNames: [String: String] = [:]
    var performerIDs: [String] = []
    var performerNames: [String: String] = [:]
    var studioIDs: [String] = []
    var studioNames: [String: String] = [:]
    var ratingAtLeast = 0.0
    var organized = 0
    var dateFrom = ""
    var dateTo = ""
    var resolution = ""
    var durationMin = ""
    var durationMax = ""
    var oCounter = ""
    var includeChildTags = true
    var savedID: String?
    var savedSort: String?
    var savedDirection: String?
    var savedQuery: String?
    var savedObject: [String: Any] = [:]
}

private struct SceneFilterSheet: View {
    @Binding var draft: SceneFilterDraft
    let saved: [SavedFilterItem]
    @Environment(\.dismiss) private var dismiss
    @State private var picking: Pick?

    private enum Pick: String, Identifiable {
        case tags, performers, studios
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            Form {
                if !saved.isEmpty {
                    Picker("Saved filter", selection: savedSelection) {
                        Text("None").tag(Optional<String>.none)
                        ForEach(saved) { item in
                            Text(item.name).tag(Optional(item.id))
                        }
                    }
                }
                Section("People and tags") {
                    Toggle("Include child tags", isOn: $draft.includeChildTags)
                    pickRow("Tags", names: draft.tagNames) { picking = .tags }
                    pickRow("Performers", names: draft.performerNames) { picking = .performers }
                    pickRow("Studios", names: draft.studioNames) { picking = .studios }
                }
                Section("Details") {
                    VStack(alignment: .leading) {
                        Text("Rating at least \(StashFormat.stars(draft.ratingAtLeast > 0 ? Int(draft.ratingAtLeast) : nil))")
                        Slider(value: $draft.ratingAtLeast, in: 0...100, step: 20)
                    }
                    Picker("Organized", selection: $draft.organized) {
                        Text("Any").tag(0)
                        Text("Yes").tag(1)
                        Text("No").tag(2)
                    }
                    TextField("Date after (yyyy-mm-dd)", text: $draft.dateFrom)
                    TextField("Date before (yyyy-mm-dd)", text: $draft.dateTo)
                    Picker("Resolution", selection: $draft.resolution) {
                        Text("Any").tag("")
                        Text("480p").tag("STANDARD")
                        Text("720p").tag("STANDARD_HD")
                        Text("1080p").tag("FULL_HD")
                        Text("4K").tag("FOUR_K")
                        Text("8K").tag("EIGHT_K")
                    }
                    TextField("Longer than (seconds)", text: $draft.durationMin)
                        .keyboardType(.numberPad)
                    TextField("Shorter than (seconds)", text: $draft.durationMax)
                        .keyboardType(.numberPad)
                    TextField("O counter greater than", text: $draft.oCounter)
                        .keyboardType(.numberPad)
                }
            }
            .navigationTitle("Filters")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") { draft = SceneFilterDraft() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $picking) { pick in
                picker(pick)
            }
        }
    }

    private var savedSelection: Binding<String?> {
        Binding(
            get: { draft.savedID },
            set: { newValue in
                draft.savedID = newValue
                guard let newValue, let item = saved.first(where: { $0.id == newValue }) else {
                    draft.savedSort = nil
                    draft.savedDirection = nil
                    draft.savedQuery = nil
                    draft.savedObject = [:]
                    return
                }
                draft.savedSort = item.sort
                draft.savedDirection = item.direction
                draft.savedQuery = item.query
                draft.savedObject = item.objectFilter
            }
        )
    }

    private func pickRow(_ title: String, names: [String: String], action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Text(names.values.sorted().joined(separator: ", "))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder private func picker(_ pick: Pick) -> some View {
        switch pick {
        case .tags:
            EntityPicker(title: "Tags", single: false, ids: $draft.tagIDs, names: $draft.tagNames) { text in
                let page = try await StashClient.shared.tags(text: text, page: 1, sort: "name", direction: "ASC")
                return page.items.map { NamedRef(id: $0.id, name: $0.name) }
            }
        case .performers:
            EntityPicker(title: "Performers", single: false, ids: $draft.performerIDs, names: $draft.performerNames) { text in
                let page = try await StashClient.shared.performers(text: text, page: 1, sort: "name", direction: "ASC")
                return page.items.map { NamedRef(id: $0.id, name: $0.name) }
            }
        case .studios:
            EntityPicker(title: "Studios", single: false, ids: $draft.studioIDs, names: $draft.studioNames) { text in
                let page = try await StashClient.shared.studios(text: text, page: 1, sort: "name", direction: "ASC")
                return page.items.map { NamedRef(id: $0.id, name: $0.name) }
            }
        }
    }
}

private struct SceneCard: View {
    let scene: StashScene

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemoteImage(url: StashClient.shared.mediaURL(scene.paths?.screenshot))
                .frame(height: 110)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(scene.displayTitle).font(.subheadline).lineLimit(2)
            Text(scene.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SceneRow: View {
    let scene: StashScene

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: StashClient.shared.mediaURL(scene.paths?.screenshot))
                .frame(width: 96, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(scene.displayTitle).lineLimit(2)
                Text(scene.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

struct SceneDetailView: View {
    let id: String
    @State private var scene: StashScene?
    @State private var streams: [StreamEndpoint] = []
    @State private var error: String?
    @State private var editing = false
    @State private var playURL: PlayTarget?
    @State private var addingMarker = false

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if let scene {
                Section {
                    RemoteImage(url: StashClient.shared.mediaURL(scene.paths?.screenshot))
                        .frame(height: 220)
                        .frame(maxWidth: .infinity)
                        .listRowInsets(EdgeInsets())
                    Button("Play") {
                        if let url = preferredStream(scene) { playURL = PlayTarget(url: url) }
                    }
                        .disabled(preferredStream(scene) == nil)
                    if let hls = hlsStream(scene) {
                        Button("Play HLS") { playURL = PlayTarget(url: hls) }
                    }
                    if let preview = StashClient.shared.mediaURL(scene.paths?.preview) {
                        Button("Play preview") { playURL = PlayTarget(url: preview) }
                    }
                }
                Section("Details") {
                    LabeledContent("Title", value: scene.displayTitle)
                    if let date = scene.date, !date.isEmpty { LabeledContent("Date", value: date) }
                    LabeledContent("Rating", value: StashFormat.stars(scene.rating100))
                    LabeledContent("Organized", value: (scene.organized ?? false) ? "Yes" : "No")
                    LabeledContent("O counter", value: "\(scene.oCounter ?? 0)")
                    LabeledContent("Play count", value: "\(scene.playCount ?? 0)")
                    if let resume = scene.resumeTime { LabeledContent("Resume", value: StashFormat.clock(resume)) }
                    if let details = scene.details, !details.isEmpty { Text(details) }
                    counterButtons(scene)
                }
                if let studio = scene.studio {
                    Section("Studio") {
                        NavigationLink(studio.display, value: Nav.studio(studio.id))
                    }
                }
                if let performers = scene.performers, !performers.isEmpty {
                    Section("Performers") {
                        ForEach(performers) { performer in
                            NavigationLink(performer.display, value: Nav.performer(performer.id))
                        }
                    }
                }
                if let tags = scene.tags, !tags.isEmpty {
                    Section("Tags") {
                        ForEach(tags) { tag in
                            NavigationLink(tag.display, value: Nav.tag(tag.id))
                        }
                    }
                }
                if let files = scene.files, !files.isEmpty {
                    Section("Files") {
                        ForEach(files) { file in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.basename ?? file.path ?? "File")
                                Text([file.resolution, file.duration.map(StashFormat.clock), file.videoCodec].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Markers") {
                    ForEach(scene.sceneMarkers ?? []) { marker in
                        VStack(alignment: .leading) {
                            Text(marker.title ?? marker.primaryTag?.display ?? "Marker")
                            Text(StashFormat.clock(marker.seconds ?? 0))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                Task { await deleteMarker(marker.id) }
                            }
                        }
                    }
                    Button("Add marker") { addingMarker = true }
                }
            }
        }
        .navigationTitle(scene?.displayTitle ?? "Scene")
        .debugScreen("Scene")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if scene != nil {
                Button("Edit") { editing = true }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $editing) {
            if let scene {
                SceneEditView(scene: scene) { await load() }
            }
        }
        .sheet(isPresented: $addingMarker) {
            MarkerCreateView(sceneID: id) { await load() }
        }
        .fullScreenCover(item: $playURL) { target in
            PlayerScreen(sceneID: id, url: target.url, resume: scene?.resumeTime)
        }
    }

    private func counterButtons(_ scene: StashScene) -> some View {
        HStack {
            Button("O −") { Task { await changeO(down: true) } }
            Button("O +") { Task { await changeO(down: false) } }
            Button("Play −") { Task { await changePlay(down: true) } }
            Button("Play +") { Task { await changePlay(down: false) } }
        }
        .buttonStyle(.bordered)
    }

    private func preferredStream(_ scene: StashScene) -> URL? {
        if let match = streams.first(where: { ($0.mimeType ?? "").localizedCaseInsensitiveContains("mp4") }) {
            return StashClient.shared.mediaURL(match.url)
        }
        if let first = streams.first {
            return StashClient.shared.mediaURL(first.url)
        }
        return StashClient.shared.mediaURL(scene.paths?.stream)
    }

    private func hlsStream(_ scene: StashScene) -> URL? {
        if let match = streams.first(where: {
            let mime = ($0.mimeType ?? "").lowercased()
            return mime.contains("mpegurl") || $0.url.contains("m3u8")
        }) {
            return StashClient.shared.mediaURL(match.url)
        }
        guard let stream = StashClient.shared.mediaURL(scene.paths?.stream) else { return nil }
        let text = stream.absoluteString
        guard text.hasSuffix("/stream") else { return nil }
        return URL(string: text + ".m3u8")
    }

    private func load() async {
        do {
            let result = try await StashClient.shared.scene(id: id)
            scene = result.0
            streams = result.1
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func changeO(down: Bool) async {
        do {
            if down { _ = try await StashClient.shared.sceneDeleteO(id: id) }
            else { _ = try await StashClient.shared.sceneAddO(id: id) }
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func changePlay(down: Bool) async {
        do {
            if down { _ = try await StashClient.shared.sceneDeletePlay(id: id) }
            else { _ = try await StashClient.shared.sceneAddPlay(id: id) }
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func deleteMarker(_ markerID: String) async {
        do {
            try await StashClient.shared.deleteMarker(id: markerID)
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct SceneEditView: View {
    let scene: StashScene
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var details: String
    @State private var date: String
    @State private var rating: Double
    @State private var organized: Bool
    @State private var resume: String
    @State private var tagIDs: [String]
    @State private var tagNames: [String: String]
    @State private var performerIDs: [String]
    @State private var performerNames: [String: String]
    @State private var studioIDs: [String]
    @State private var studioNames: [String: String]
    @State private var picking: SceneEditPick?
    @State private var error: String?
    @State private var saving = false

    init(scene: StashScene, onSaved: @escaping () async -> Void) {
        self.scene = scene
        self.onSaved = onSaved
        _title = State(initialValue: scene.title ?? "")
        _details = State(initialValue: scene.details ?? "")
        _date = State(initialValue: scene.date ?? "")
        _rating = State(initialValue: Double(scene.rating100 ?? 0))
        _organized = State(initialValue: scene.organized ?? false)
        _resume = State(initialValue: scene.resumeTime.map { String(Int($0)) } ?? "")
        _tagIDs = State(initialValue: scene.tags?.map(\.id) ?? [])
        _tagNames = State(initialValue: Dictionary(uniqueKeysWithValues: (scene.tags ?? []).map { ($0.id, $0.display) }))
        _performerIDs = State(initialValue: scene.performers?.map(\.id) ?? [])
        _performerNames = State(initialValue: Dictionary(uniqueKeysWithValues: (scene.performers ?? []).map { ($0.id, $0.display) }))
        _studioIDs = State(initialValue: scene.studio.map { [$0.id] } ?? [])
        _studioNames = State(initialValue: scene.studio.map { [$0.id: $0.display] } ?? [:])
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                TextField("Title", text: $title)
                TextField("Details", text: $details, axis: .vertical)
                TextField("Date (yyyy-mm-dd)", text: $date)
                TextField("Resume time (seconds)", text: $resume).keyboardType(.numberPad)
                Toggle("Organized", isOn: $organized)
                VStack(alignment: .leading) {
                    Text("Rating \(Int(rating))")
                    Slider(value: $rating, in: 0...100, step: 1)
                }
                Button("Tags") { picking = .tags }
                Button("Performers") { picking = .performers }
                Button("Studio") { picking = .studio }
            }
            .navigationTitle("Edit scene")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(saving)
                }
            }
            .sheet(item: $picking) { kind in
                switch kind {
                case .tags:
                    EntityPicker(title: "Tags", single: false, ids: $tagIDs, names: $tagNames) { text in
                        (try await StashClient.shared.tags(text: text, page: 1, sort: "name", direction: "ASC")).items.map { NamedRef(id: $0.id, name: $0.name) }
                    }
                case .performers:
                    EntityPicker(title: "Performers", single: false, ids: $performerIDs, names: $performerNames) { text in
                        (try await StashClient.shared.performers(text: text, page: 1, sort: "name", direction: "ASC")).items.map { NamedRef(id: $0.id, name: $0.name) }
                    }
                default:
                    EntityPicker(title: "Studio", single: true, ids: $studioIDs, names: $studioNames) { text in
                        (try await StashClient.shared.studios(text: text, page: 1, sort: "name", direction: "ASC")).items.map { NamedRef(id: $0.id, name: $0.name) }
                    }
                }
            }
        }
    }

    private func save() async {
        guard StashFormat.validDay(date) else {
            error = "Use a date like 2024-01-31, or leave it blank."
            return
        }
        saving = true
        defer { saving = false }
        var fields: [String: Any] = [
            "title": title,
            "details": details,
            "organized": organized,
            "tag_ids": tagIDs,
            "performer_ids": performerIDs
        ]
        fields["date"] = date.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NSNull() : date
        fields["rating100"] = rating > 0 ? Int(rating) : NSNull()
        fields["studio_id"] = studioIDs.first ?? NSNull()
        do {
            try await StashClient.shared.updateScene(id: scene.id, fields: fields)
            if let seconds = Double(resume.trimmingCharacters(in: .whitespacesAndNewlines)) {
                try await StashClient.shared.saveResume(id: scene.id, seconds: seconds)
            }
            await onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct MarkerCreateView: View {
    let sceneID: String
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var seconds = ""
    @State private var tagIDs: [String] = []
    @State private var tagNames: [String: String] = [:]
    @State private var picking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                TextField("Title", text: $title)
                TextField("Start (seconds)", text: $seconds).keyboardType(.decimalPad)
                Button(tagNames.values.first ?? "Primary tag") { picking = true }
            }
            .navigationTitle("New marker")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
            .sheet(isPresented: $picking) {
                EntityPicker(title: "Primary tag", single: true, ids: $tagIDs, names: $tagNames) { text in
                    (try await StashClient.shared.tags(text: text, page: 1, sort: "name", direction: "ASC")).items.map { NamedRef(id: $0.id, name: $0.name) }
                }
            }
        }
    }

    private func save() async {
        guard let start = Double(seconds), let tagID = tagIDs.first else {
            error = "A start time and a primary tag are required."
            return
        }
        let markerTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await StashClient.shared.createMarker(
                sceneID: sceneID,
                title: markerTitle.isEmpty ? (tagNames[tagID] ?? "Marker") : markerTitle,
                seconds: start,
                tagID: tagID
            )
            await onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct PlayerScreen: View {
    let sceneID: String
    let url: URL
    let resume: Double?
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var counted = false
    @State private var droppedKey = false
    @State private var watcher: AnyCancellable?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player).ignoresSafeArea()
            }
            Button("Close") { dismiss() }
                .buttonStyle(.borderedProminent)
                .padding()
        }
        .onAppear { start(includeKey: true) }
        .onDisappear(perform: stop)
    }

    private func start(includeKey: Bool) {
        if includeKey, player != nil { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let created = AVPlayer(playerItem: StashClient.shared.playerItem(for: url, includeKey: includeKey))
        player = created
        if includeKey, let resume, resume > 1 {
            created.seek(to: CMTime(seconds: resume, preferredTimescale: 600))
        }
        StashDebugLog.shared.log(.info, "player", "start scene \(sceneID)")
        watcher = created.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { status in
                StashDebugLog.shared.log(.debug, "player", "timeControl \(status.rawValue) scene \(sceneID)")
                if let error = created.currentItem?.error {
                    StashDebugLog.shared.log(.error, "player", error.localizedDescription)
                    if includeKey, !droppedKey, StashSettings.usesAPIKey, StashSettings.hasSessionCookie {
                        droppedKey = true
                        StashDebugLog.shared.log(.debug, "auth", "playback rejected the API key; retrying with the session cookie")
                        start(includeKey: false)
                        return
                    }
                }
                if status == .playing, !counted {
                    counted = true
                    if let event = created.currentItem?.accessLog()?.events.last {
                        StashDebugLog.shared.log(.debug, "player", "access stalls \(event.numberOfStalls)")
                    }
                    Task { try? await StashClient.shared.sceneAddPlay(id: sceneID) }
                }
            }
        created.play()
    }

    private func stop() {
        let seconds = player?.currentTime().seconds ?? 0
        StashDebugLog.shared.log(.info, "player", "pause scene \(sceneID)")
        player?.pause()
        watcher = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        guard seconds.isFinite, seconds > 1 else { return }
        Task { try? await StashClient.shared.saveResume(id: sceneID, seconds: seconds) }
    }
}

private struct PlayTarget: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

private enum SceneEditPick: String, Identifiable {
    case tags, performers, studio
    var id: String { rawValue }
}
