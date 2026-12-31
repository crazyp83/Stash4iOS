import AVKit
import Combine
import SwiftUI

private enum RecentShortcut: Hashable {
    case watching, random
}

struct RecentlyAddedView: View {
    @State private var openedSceneID: String?
    @State private var shortcut: RecentShortcut?
    @State private var scenes: [StashScene] = []
    @State private var page = 1
    @State private var total = 0
    @State private var pageSize = 12
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Continue watching") { shortcut = .watching }
                    .accessibilityIdentifier("homeContinue")
                Spacer()
                Button("Random") { shortcut = .random }
                    .accessibilityIdentifier("homeRandom")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            GeometryReader { geo in
                recentPage(width: geo.size.width, height: geo.size.height)
            }
        }
        .navigationTitle("Recently Added")
        .debugScreen("Recently Added")
        .navigationDestination(item: $openedSceneID) { sceneID in
            SceneDetailView(id: sceneID)
        }
        .navigationDestination(item: $shortcut) { item in
            if item == .watching {
                SceneBrowser(title: "Continue watching", preset: .continueWatching)
            } else {
                SceneBrowser(title: "Random", preset: .random)
            }
        }
    }

    private func recentPage(width: CGFloat, height: CGFloat) -> some View {
        let layout = RecentLayout.fit(width: max(0, width - 32), height: height)
        return recentBody(layout: layout)
            .frame(width: width, height: height, alignment: .top)
            .task(id: layout.capacity) { await reload(limit: layout.capacity) }
    }

    @ViewBuilder
    private func recentBody(layout: RecentLayout) -> some View {
        if loading && scenes.isEmpty {
            RecentPlaceholderGrid(layout: layout)
        } else if let error, scenes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(error).foregroundStyle(.red)
                Button("Try again") { Task { await reload(limit: layout.capacity) } }
            }
            .padding(.horizontal, 16)
        } else if scenes.isEmpty {
            Text("No scenes have been added yet.")
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        } else {
            ScrollView {
                RecentSceneGrid(scenes: scenes, layout: layout, openScene: { openedSceneID = $0 }, onLast: {
                    Task { await loadMore() }
                })
            }
        }
    }

    private func reload(limit: Int) async {
        pageSize = max(limit, 1)
        page = 1
        loading = scenes.isEmpty
        defer { loading = false }
        do {
            let result = try await fetch(page: 1, perPage: pageSize)
            scenes = result.items
            total = result.count
            error = nil
        } catch {
            if scenes.isEmpty { self.error = error.localizedDescription }
        }
    }

    private func loadMore() async {
        guard !loading, scenes.count < total else { return }
        loading = true
        defer { loading = false }
        let next = page + 1
        do {
            let result = try await fetch(page: next, perPage: pageSize)
            let seen = Set(scenes.map(\.id))
            scenes.append(contentsOf: result.items.filter { !seen.contains($0.id) })
            total = result.count
            page = next
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func fetch(page: Int, perPage: Int) async throws -> (count: Int, items: [StashScene]) {
        var query = StashGraphQL.SceneQuery()
        query.sort = "created_at"
        query.direction = "DESC"
        query.perPage = perPage
        query.page = page
        return try await StashClient.shared.scenes(query)
    }
}

private struct RecentLayout {
    var columns: Int
    var rows: Int
    var thumb: CGSize

    var capacity: Int { max(columns, 1) * max(rows, 1) }

    var items: [GridItem] {
        Array(repeating: GridItem(.fixed(thumb.width), spacing: 8), count: max(columns, 1))
    }

    /// Readable 16:9 columns across the width, then as many full rows as the height can hold.
    static func fit(width: CGFloat, height: CGFloat) -> RecentLayout {
        let gap: CGFloat = 8
        let label: CGFloat = 22
        let minWidth: CGFloat = 96
        let safeWidth = max(width, 1)
        let safeHeight = max(height, 1)
        var columns = 2
        var cols = 8
        while cols >= 2 {
            let cellW = (safeWidth - gap * CGFloat(cols - 1)) / CGFloat(cols)
            if cellW >= minWidth {
                columns = cols
                break
            }
            cols -= 1
        }
        let cellW = max(44, (safeWidth - gap * CGFloat(columns - 1)) / CGFloat(columns))
        let thumbH = cellW * 9 / 16
        let rowH = thumbH + label + gap
        let rows = max(1, Int(floor((safeHeight + gap) / rowH)))
        return RecentLayout(columns: columns, rows: rows, thumb: CGSize(width: cellW, height: thumbH))
    }
}

private struct RecentPlaceholderGrid: View {
    var layout: RecentLayout

    var body: some View {
        LazyVGrid(columns: layout.items, alignment: .leading, spacing: 8) {
            ForEach(0..<layout.capacity, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.18))
                    .frame(width: layout.thumb.width, height: layout.thumb.height)
            }
        }
        .padding(.horizontal, 16)
        .accessibilityIdentifier("recentPlaceholders")
    }
}

private struct RecentSceneGrid: View {
    var scenes: [StashScene]
    var layout: RecentLayout
    var openScene: (String) -> Void
    var onLast: () -> Void

    var body: some View {
        LazyVGrid(columns: layout.items, alignment: .leading, spacing: 8) {
            ForEach(scenes) { scene in
                Button {
                    openScene(scene.id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        RemoteImage(url: StashClient.shared.mediaURL(scene.paths?.screenshot))
                            .frame(width: layout.thumb.width, height: layout.thumb.height)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text(scene.displayTitle)
                            .font(.caption)
                            .lineLimit(1)
                            .frame(width: layout.thumb.width, alignment: .leading)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("recentScene-\(scene.displayTitle)")
                .onAppear {
                    if scene.id == scenes.last?.id { onLast() }
                }
            }
        }
        .padding(.horizontal, 16)
    }
}

struct SceneBrowser: View {
    enum Preset { case none, continueWatching, recent, random }
    var lockedPerformerID: String?
    var lockedStudioID: String?
    var lockedTagID: String?
    var lockedGroupID: String?
    var title = "Scenes"
    var preset: Preset = .none

    @StateObject private var model = PageModel<StashScene>()
    @State private var query = ""
    @State private var committed = ""
    @State private var sort = "date"
    @State private var direction = "DESC"
    @State private var grid = true
    @State private var showFilters = false
    @State private var draft = SceneFilterDraft()
    @State private var saved: [SavedFilterItem] = []
    @State private var openedSceneID: String?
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
            draft.durationMin, draft.durationMax, draft.oCounter, String(draft.watched),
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
        .navigationDestination(item: $openedSceneID) { sceneID in
            SceneDetailView(id: sceneID)
        }
        .searchable(text: $query)
        .refreshable { await reload() }
        .toolbar { toolbar }
        .sheet(isPresented: $showFilters) {
            SceneFilterSheet(draft: $draft, saved: saved)
        }
        .task(id: loadKey) { await reload() }
        .onAppear {
            switch preset {
            case .continueWatching:
                sort = "resume_time"
                direction = "DESC"
            case .recent:
                sort = "created_at"
                direction = "DESC"
            case .random:
                sort = "random"
            case .none:
                break
            }
        }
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
        Button {
            openedSceneID = scene.id
        } label: {
            if card {
                SceneCard(scene: scene)
            } else {
                SceneRow(scene: scene)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("scene-\(scene.displayTitle)")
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
        if preset == .continueWatching { sceneQuery.resumeGreaterThan = 0 }
        if draft.watched == 1 { sceneQuery.playCountAtLeast = 1 }
        if draft.watched == 2 { sceneQuery.unwatched = true }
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
    var watched = 0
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
                    Picker("Watched", selection: $draft.watched) {
                        Text("Any").tag(0)
                        Text("Watched").tag(1)
                        Text("Unwatched").tag(2)
                    }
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
                .overlay(alignment: .bottom) { ResumeBar(scene: scene) }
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
                .overlay(alignment: .bottom) { ResumeBar(scene: scene) }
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
    @State private var lastPlay: PlayTarget?
    @ObservedObject private var playback = StashPlayback.shared
    @State private var addingMarker = false

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if let scene {
                playbackSection(scene)
                detailsSection(scene)
                linkedPeople(scene)
                filesSection(scene)
                markersSection(scene)
            }
        }
        .navigationTitle(scene?.displayTitle ?? "Scene")
        .debugScreen("Scene")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = true }
                    .disabled(scene == nil)
                    .accessibilityIdentifier("editScene")
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $editing) {
            if let current = scene {
                SceneEditView(scene: current, onSaved: { await load() }, onOptimistic: { updated in
                    scene = updated
                }, onRollback: { previous, message in
                    scene = previous
                    error = message
                }, onPartialSave: { message in
                    await load()
                    error = message
                })
            }
        }
        .sheet(isPresented: $addingMarker) {
            MarkerCreateView(sceneID: id) { await load() }
        }
        .fullScreenCover(item: $playURL) { target in
            PlayerScreen(
                sceneID: id,
                url: target.url,
                fallback: target.fallback,
                badge: target.badge,
                resume: target.startAt,
                duration: scene.map { playDuration($0) } ?? 0
            )
        }
        .onChange(of: playURL) { _, target in
            if let target { lastPlay = target }
        }
        .onChange(of: playback.restoreToken) { _, _ in
            guard playURL == nil, var target = lastPlay else { return }
            let current = StashPlayback.shared.controller.player?.currentTime().seconds
            target.startAt = StashHTTPFraming.pipRestoreOffset(initialStart: target.startAt, currentTime: current)
            lastPlay = target
            playURL = target
        }
    }

    @ViewBuilder
    private func playbackSection(_ scene: StashScene) -> some View {
        let decision = StashHTTPFraming.resumeDecision(
            resume: scene.resumeTime ?? 0,
            duration: playDuration(scene)
        )
        Section {
            RemoteImage(url: StashClient.shared.mediaURL(scene.paths?.screenshot))
                .frame(height: 220)
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets())
            if decision.showsResume {
                resumeButtons(scene, decision: decision)
            } else {
                playButton(scene, decision: decision)
            }
        }
    }

    @ViewBuilder
    private func resumeButtons(_ scene: StashScene, decision: StashHTTPFraming.ResumeDecision) -> some View {
        Button("Resume from \(StashFormat.clock(decision.startAt))") {
            play(scene, forced: nil, startAt: decision.startAt, resumeNote: decision.reason)
        }
        .accessibilityIdentifier("resumeButton")
        .disabled(playbackChoice(scene, forced: nil) == nil)
        .contextMenu { playChoices(scene, startAt: decision.startAt, resumeNote: decision.reason) }
        Button("Start from beginning") {
            Task { await startFromBeginning(scene) }
        }
        .accessibilityIdentifier("startFromBeginning")
        .disabled(playbackChoice(scene, forced: nil) == nil)
    }

    @ViewBuilder
    private func playButton(_ scene: StashScene, decision: StashHTTPFraming.ResumeDecision) -> some View {
        Button("Play") {
            play(scene, forced: nil, startAt: 0, resumeNote: decision.reason)
        }
        .accessibilityIdentifier("playButton")
        .disabled(playbackChoice(scene, forced: nil) == nil)
        .contextMenu { playChoices(scene, startAt: 0, resumeNote: decision.reason) }
    }

    @ViewBuilder
    private func playChoices(_ scene: StashScene, startAt: Double, resumeNote: String) -> some View {
        if directURL(scene) != nil {
            Button("Play direct") { play(scene, forced: .direct, startAt: startAt, resumeNote: resumeNote) }
        }
        if hlsURL(scene) != nil {
            Button("Play HLS") { play(scene, forced: .hls, startAt: startAt, resumeNote: resumeNote) }
        }
    }

    @ViewBuilder
    private func detailsSection(_ scene: StashScene) -> some View {
        Section("Details") {
            LabeledContent("Title", value: scene.displayTitle)
            if let date = scene.date, !date.isEmpty { LabeledContent("Date", value: date) }
            LabeledContent("Rating", value: StashFormat.stars(scene.rating100))
            LabeledContent("Organized", value: (scene.organized ?? false) ? "Yes" : "No")
            LabeledContent("O counter", value: "\(scene.oCounter ?? 0)")
            LabeledContent("Play count", value: "\(scene.playCount ?? 0)")
            if let details = scene.details, !details.isEmpty { Text(details) }
            counterButtons(scene)
        }
    }

    @ViewBuilder
    private func linkedPeople(_ scene: StashScene) -> some View {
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
    }

    @ViewBuilder
    private func filesSection(_ scene: StashScene) -> some View {
        if let files = scene.files, !files.isEmpty {
            Section("Files") {
                ForEach(files) { file in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.basename ?? file.path ?? "File")
                        Text(fileCaption(file))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func markersSection(_ scene: StashScene) -> some View {
        Section("Markers") {
            ForEach(scene.sceneMarkers ?? []) { marker in
                markerRow(marker)
            }
            Button("Add marker") { addingMarker = true }
        }
    }

    private func markerRow(_ marker: StashMarker) -> some View {
        let seconds = marker.seconds ?? 0
        return VStack(alignment: .leading) {
            Text(marker.title ?? marker.primaryTag?.display ?? "Marker")
            Text(StashFormat.clock(seconds))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .swipeActions {
            Button("Delete", role: .destructive) {
                Task { await deleteMarker(marker.id) }
            }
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

    private enum ForcedPlay {
        case direct
        case hls
    }

    private func namedStreams() -> [StashHTTPFraming.NamedStream] {
        streams.map { StashHTTPFraming.NamedStream(label: $0.label ?? "", mimeType: $0.mimeType ?? "", url: $0.url) }
    }

    private func directURL(_ scene: StashScene) -> URL? {
        if let raw = StashHTTPFraming.directStreamURL(namedStreams()) {
            return StashClient.shared.mediaURL(raw)
        }
        return StashClient.shared.mediaURL(scene.paths?.stream)
    }

    private func hlsURL(_ scene: StashScene) -> URL? {
        let raw: String?
        if let listed = StashHTTPFraming.hlsStreamURL(namedStreams()) {
            raw = listed
        } else if let stream = StashClient.shared.mediaURL(scene.paths?.stream), stream.absoluteString.hasSuffix("/stream") {
            raw = stream.absoluteString + ".m3u8"
        } else {
            raw = nil
        }
        guard let raw, var url = StashClient.shared.mediaURL(raw) ?? URL(string: raw) else { return nil }
        url = StashPlayback.applyCellularCap(url)
        return url
    }

    private func playFiles(_ scene: StashScene) -> [StashHTTPFraming.FilePlayInfo] {
        (scene.files ?? []).map {
            StashHTTPFraming.FilePlayInfo(
                format: $0.format ?? "",
                videoCodec: $0.videoCodec ?? "",
                audioCodec: $0.audioCodec ?? ""
            )
        }
    }

    private func fileDecision(_ scene: StashScene) -> StashHTTPFraming.DirectPlayDecision {
        StashHTTPFraming.sceneDirectPlayDecision(files: playFiles(scene))
    }

    private func playDuration(_ scene: StashScene) -> Double {
        let files = scene.files ?? []
        if let index = StashHTTPFraming.preferredPlayFileIndex(files: playFiles(scene)),
           files.indices.contains(index),
           let duration = files[index].duration {
            return duration
        }
        return files.compactMap(\.duration).first ?? 0
    }

    private func playbackChoice(_ scene: StashScene, forced: ForcedPlay?) -> PlayTarget? {
        let decision = fileDecision(scene)
        let direct = directURL(scene)
        let hls = hlsURL(scene)
        switch forced {
        case .direct:
            guard let direct else { return nil }
            return PlayTarget(url: direct, fallback: hls, badge: "Direct")
        case .hls:
            guard let hls else { return nil }
            return PlayTarget(url: hls, fallback: nil, badge: "HLS")
        case nil:
            if decision.playDirect, let direct {
                return PlayTarget(url: direct, fallback: hls, badge: "Direct")
            }
            if let hls {
                return PlayTarget(url: hls, fallback: nil, badge: "HLS")
            }
            if let direct {
                return PlayTarget(url: direct, fallback: nil, badge: "Direct")
            }
            return nil
        }
    }

    private func fileCaption(_ file: SceneFile) -> String {
        var parts: [String] = []
        if let resolution = file.resolution { parts.append(resolution) }
        if let duration = file.duration { parts.append(StashFormat.clock(duration)) }
        if let codec = file.videoCodec, !codec.isEmpty { parts.append(codec) }
        return parts.joined(separator: " · ")
    }

    private func play(_ scene: StashScene, forced: ForcedPlay?, startAt: Double, resumeNote: String) {
        guard var choice = playbackChoice(scene, forced: forced) else { return }
        choice.startAt = startAt
        let decision = fileDecision(scene)
        let forcedName: String
        switch forced {
        case .direct: forcedName = " forced direct"
        case .hls: forcedName = " forced hls"
        case nil: forcedName = ""
        }
        StashDebugLog.shared.log(.debug, "player", "play \(choice.badge) \(decision.reason); \(resumeNote)\(forcedName)")
        playURL = choice
    }

    private func startFromBeginning(_ scene: StashScene) async {
        StashDebugLog.shared.log(.debug, "player", "start from beginning scene \(scene.id)")
        do {
            try await StashClient.shared.saveActivity(id: scene.id, resume: 0, playDuration: nil)
            if var current = self.scene {
                current.resumeTime = 0
                self.scene = current
            }
        } catch {
            self.error = error.localizedDescription
        }
        play(scene, forced: nil, startAt: 0, resumeNote: "start from beginning")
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
    let onOptimistic: (StashScene) -> Void
    let onRollback: (StashScene, String) -> Void
    let onPartialSave: (String) async -> Void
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
    @State private var confirmDelete = false

    init(scene: StashScene, onSaved: @escaping () async -> Void, onOptimistic: @escaping (StashScene) -> Void, onRollback: @escaping (StashScene, String) -> Void, onPartialSave: @escaping (String) async -> Void) {
        self.scene = scene
        self.onSaved = onSaved
        self.onOptimistic = onOptimistic
        self.onRollback = onRollback
        self.onPartialSave = onPartialSave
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
                    .accessibilityIdentifier("sceneTitle")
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
                Button("Identify this scene") { Task { await identify() } }
                Button("Delete scene", role: .destructive) { confirmDelete = true }
            }
            .navigationTitle("Edit scene")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving)
                        .accessibilityIdentifier("saveScene")
                }
            }
            .confirmationDialog("Delete this scene from Stash?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete scene", role: .destructive) { Task { await deleteScene() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The scene record is removed. The video file is kept.")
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
        var updated = scene
        updated.title = title
        updated.details = details
        updated.date = date
        updated.organized = organized
        updated.rating100 = rating > 0 ? Int(rating) : nil
        onOptimistic(updated)
        var metadataSaved = false
        do {
            try await StashClient.shared.updateScene(id: scene.id, fields: fields)
            metadataSaved = true
            if let seconds = Double(resume.trimmingCharacters(in: .whitespacesAndNewlines)) {
                try await StashClient.shared.saveResume(id: scene.id, seconds: seconds)
            }
            dismiss()
            await onSaved()
        } catch {
            if StashHTTPFraming.sceneEditShouldRollback(metadataSaved: metadataSaved) {
                onRollback(scene, error.localizedDescription)
            } else {
                dismiss()
                await onPartialSave("The scene was saved, but the resume time was not. \(error.localizedDescription)")
            }
        }
    }

    private func identify() async {
        do {
            let scrapers = try await StashClient.shared.scrapers()
            guard let scraper = scrapers.first else {
                error = "This server has no scrapers."
                return
            }
            try await StashClient.shared.identifyScene(id: scene.id, scraperID: scraper.id)
            error = "Identify started with \(scraper.name ?? scraper.id). Watch Tasks for progress."
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func deleteScene() async {
        do {
            try await StashClient.shared.deleteScene(id: scene.id)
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
    let fallback: URL?
    let badge: String
    let resume: Double
    let duration: Double
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var activeURL: URL?
    @State private var activeBadge = ""
    @State private var counted = false
    @State private var droppedKey = false
    @State private var fellBack = false
    @State private var frameLogged = false
    @State private var playbackBegan = Date()
    @State private var watcher: AnyCancellable?
    @State private var trackWatch: Task<Void, Never>?
    @State private var handlingFailure = false
    @State private var playbackError: String?
    @StateObject private var activity = PlaybackActivity()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                PlayerLayer(player: player, sceneID: sceneID)
                    .ignoresSafeArea()
            }
            if let playbackError {
                VStack(spacing: 12) {
                    Text(playbackError)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                    Button("Retry") { retryPlayback() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("retryPlayback")
                }
                .padding()
                .accessibilityIdentifier("playbackError")
            }
        }
        .overlay(alignment: .top) {
            Button("Close") { dismiss() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("closePlayer")
                .padding(.top, 8)
        }
        .onAppear {
            activeBadge = badge
            activity.sceneID = sceneID
            activity.duration = duration
            activity.bindFlush()
            start(url, includeKey: true, seek: resume)
            activity.attach(player)
            activity.startTicking()
        }
        .onDisappear {
            activity.flush(reason: "close")
            activity.stopTicking()
            if StashPlayback.shared.pictureInPictureActive || UIApplication.shared.applicationState != .active {
                StashPlayback.shared.holdForBackground()
                StashDebugLog.shared.log(.debug, "player", "keeping playback for picture in picture scene \(sceneID)")
                return
            }
            stop()
        }
    }

    private func start(_ target: URL, includeKey: Bool, seek: Double?) {
        if includeKey, player != nil, activeURL == target { return }
        try? StashPlayback.prepareSession()
        playbackError = nil
        handlingFailure = false
        activeURL = target
        let item = StashClient.shared.playerItem(for: target, includeKey: includeKey)
        item.preferredForwardBufferDuration = (seek ?? 0) > 1 ? 2 : 8
        let created = AVPlayer(playerItem: item)
        created.automaticallyWaitsToMinimizeStalling = false
        StashPlayback.shared.controller.player = created
        player = created
        activity.attach(created)
        playbackBegan = Date()
        frameLogged = false
        StashDebugLog.shared.log(.info, "player", "start scene \(sceneID) \(activeBadge)")
        watcher = created.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { status in
                StashDebugLog.shared.log(.debug, "player", "timeControl \(status.rawValue) scene \(sceneID)")
                if created.currentItem?.status == .failed || created.currentItem?.error != nil {
                    if let error = created.currentItem?.error {
                        StashDebugLog.shared.log(.error, "player", error.localizedDescription)
                    }
                    Task { await handlePlaybackFailure(from: created, target: target, includeKey: includeKey, seek: seek) }
                    return
                }
                if status == .paused {
                    activity.flush(reason: "pause")
                }
                if status == .playing, !counted {
                    counted = true
                    if !frameLogged {
                        frameLogged = true
                        let ms = Int(Date().timeIntervalSince(playbackBegan) * 1000)
                        StashDebugLog.shared.log(.debug, "player", "first frame \(ms)ms scene \(sceneID)")
                    }
                    if let event = created.currentItem?.accessLog()?.events.last {
                        StashDebugLog.shared.log(.debug, "player", "access stalls \(event.numberOfStalls)")
                    }
                }
            }
        armTrackWatch(created, seek: seek)
        if let seek, seek > 1 {
            let time = CMTime(seconds: seek, preferredTimescale: 600)
            let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
            item.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
                DispatchQueue.main.async { created.play() }
            }
        } else {
            created.play()
        }
    }

    private func handlePlaybackFailure(from created: AVPlayer, target: URL, includeKey: Bool, seek: Double?) async {
        guard !handlingFailure, playbackError == nil else { return }
        handlingFailure = true
        if includeKey, !droppedKey, StashSettings.usesAPIKey {
            let status = try? await StashClient.shared.streamAuthStatus(target, includeKey: true)
            let rejected = status.map(StashHTTPFraming.httpStatusLooksUnauthorized)
                ?? StashHTTPFraming.failureLooksUnauthorized(created.currentItem?.error?.localizedDescription ?? "")
            if rejected, StashSettings.hasSessionCookie {
                droppedKey = true
                StashDebugLog.shared.log(.debug, "auth", "playback rejected the API key; retrying with the session cookie")
                let seconds = created.currentTime().seconds
                handlingFailure = false
                start(target, includeKey: false, seek: seconds.isFinite && seconds > 1 ? seconds : seek)
                return
            }
        }
        if fallback != nil, !fellBack {
            handlingFailure = false
            switchToHLS(from: created, fallbackSeek: seek)
            return
        }
        playbackError = "Playback failed. Try again."
        StashDebugLog.shared.log(.error, "player", "playback failed with no HLS fallback scene \(sceneID)")
    }

    private func armTrackWatch(_ created: AVPlayer, seek: Double?) {
        trackWatch?.cancel()
        guard !fellBack else { return }
        trackWatch = Task {
            let began = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, !fellBack else { return }
                let itemReady = created.currentItem?.status == .readyToPlay
                let tracks = itemReady ? try? await created.currentItem?.asset.loadTracks(withMediaType: .video) : nil
                let loaded = itemReady && tracks != nil
                var playable = false
                for track in tracks ?? [] {
                    if (try? await track.load(.isPlayable)) == true {
                        playable = true
                        break
                    }
                }
                let action = StashHTTPFraming.trackWatchAction(
                    elapsed: Date().timeIntervalSince(began),
                    playing: created.timeControlStatus == .playing,
                    itemFailed: created.currentItem?.status == .failed,
                    tracksLoaded: loaded,
                    hasPlayableVideo: playable,
                    hasHLSFallback: fallback != nil
                )
                switch action {
                case .keepWatching:
                    continue
                case .stop:
                    return
                case .fallbackToHLS:
                    await MainActor.run {
                        StashDebugLog.shared.log(.debug, "player", "no playable tracks")
                        switchToHLS(from: created, fallbackSeek: seek)
                    }
                    return
                case .showRecovery:
                    await MainActor.run {
                        playbackError = "Playback failed. Try again."
                        StashDebugLog.shared.log(.error, "player", "direct playback did not start and no HLS URL is available scene \(sceneID)")
                    }
                    return
                }
            }
        }
    }

    private func switchToHLS(from created: AVPlayer, fallbackSeek: Double?) {
        guard !fellBack, let fallback, activeURL != fallback else {
            if fallback == nil {
                playbackError = "Playback failed. Try again."
            }
            return
        }
        fellBack = true
        trackWatch?.cancel()
        let seconds = created.currentTime().seconds
        let position = seconds.isFinite && seconds > 1 ? seconds : fallbackSeek
        activeBadge = "HLS"
        StashDebugLog.shared.log(.debug, "player", "direct playback failed; switching to HLS at \(position ?? 0)s")
        counted = false
        start(fallback, includeKey: !droppedKey, seek: position)
    }

    private func retryPlayback() {
        playbackError = nil
        handlingFailure = false
        fellBack = false
        droppedKey = false
        counted = false
        activeBadge = badge
        player = nil
        activeURL = nil
        start(url, includeKey: true, seek: resume)
    }

    private func stop() {
        activity.stopTicking()
        let seconds = player?.currentTime().seconds ?? 0
        StashDebugLog.shared.log(.info, "player", "pause scene \(sceneID)")
        player?.pause()
        StashPlayback.shared.controller.player = nil
        watcher = nil
        trackWatch?.cancel()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        guard let point = StashHTTPFraming.closeResumePoint(position: seconds, duration: duration) else { return }
        Task { try? await StashClient.shared.saveResume(id: sceneID, seconds: point) }
    }
}

@MainActor
final class StashPlayback: ObservableObject {
    static let shared = StashPlayback()

    let controller: AVPlayerViewController
    @Published var restoreToken = 0
    var pictureInPictureActive = false
    var flushResume: (() -> Void)?

    private init() {
        let controller = AVPlayerViewController()
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.showsPlaybackControls = true
        self.controller = controller
    }

    static func prepareSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .moviePlayback, options: [])
        try session.setActive(true)
    }

    /// Keeps the player controller alive if SwiftUI drops the screen while picture in picture is starting.
    static func applyCellularCap(_ url: URL) -> URL {
        guard StashNetwork.shared.expensive else { return url }
        let cap = StashSettings.cellularResolution
        guard !cap.isEmpty, cap != "ORIGINAL" else { return url }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = components.queryItems ?? []
        items.removeAll { $0.name == "resolution" }
        items.append(URLQueryItem(name: "resolution", value: cap))
        components.queryItems = items
        return components.url ?? url
    }

    func holdForBackground() {
        guard controller.view.window == nil else { return }
        let root = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?
            .rootViewController
        guard let root else { return }
        var host = root
        while let presented = host.presentedViewController {
            host = presented
        }
        if controller.parent != nil {
            controller.willMove(toParent: nil)
            controller.view.removeFromSuperview()
            controller.removeFromParent()
        }
        host.addChild(controller)
        controller.view.frame = host.view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(controller.view)
        controller.didMove(toParent: host)
    }
}

private struct PlayerLayer: UIViewControllerRepresentable {
    let player: AVPlayer
    let sceneID: String

    func makeCoordinator() -> Coordinator {
        Coordinator(sceneID: sceneID)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = StashPlayback.shared.controller
        if controller.parent != nil {
            controller.willMove(toParent: nil)
            controller.view.removeFromSuperview()
            controller.removeFromParent()
        }
        controller.player = player
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.sceneID = sceneID
        controller.delegate = context.coordinator
        if controller.player !== player {
            controller.player = player
        }
    }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        var sceneID: String

        init(sceneID: String) {
            self.sceneID = sceneID
        }

        func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            let sceneID = sceneID
            MainActor.assumeIsolated {
                StashPlayback.shared.pictureInPictureActive = true
                StashDebugLog.shared.log(.debug, "player", "picture in picture starting scene \(sceneID)")
            }
        }

        func playerViewControllerDidStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            let sceneID = sceneID
            MainActor.assumeIsolated {
                StashPlayback.shared.pictureInPictureActive = true
                StashDebugLog.shared.log(.debug, "player", "picture in picture start scene \(sceneID)")
            }
        }

        func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            let sceneID = sceneID
            MainActor.assumeIsolated {
                StashPlayback.shared.pictureInPictureActive = false
                StashDebugLog.shared.log(.debug, "player", "picture in picture stop scene \(sceneID)")
                StashPlayback.shared.flushResume?()
            }
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            let sceneID = sceneID
            Task { @MainActor in
                StashDebugLog.shared.log(.debug, "player", "picture in picture restore scene \(sceneID)")
                StashPlayback.shared.restoreToken += 1
                completionHandler(true)
            }
        }

        func playerViewController(_ playerViewController: AVPlayerViewController, failedToStartPictureInPictureWithError error: Error) {
            let sceneID = sceneID
            let message = error.localizedDescription
            MainActor.assumeIsolated {
                StashPlayback.shared.pictureInPictureActive = false
                StashDebugLog.shared.log(.debug, "player", "picture in picture failed scene \(sceneID) \(message)")
            }
        }
    }
}

@MainActor
private final class PlaybackActivity: ObservableObject {
    var sceneID = ""
    var duration = 0.0
    private var player: AVPlayer?
    private var pending = 0.0
    private var played = 0.0
    private var countedPlay = false
    private var lastSent = -1.0
    private var ticker: Task<Void, Never>?

    func attach(_ player: AVPlayer?) {
        self.player = player
    }

    func bindFlush() {
        StashPlayback.shared.flushResume = { [weak self] in
            self?.flush(reason: "background")
        }
    }

    func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await self?.tick()
            }
        }
    }

    func stopTicking() {
        ticker?.cancel()
        ticker = nil
    }

    deinit {
        ticker?.cancel()
    }

    private func tick() async {
        guard let player, player.timeControlStatus == .playing else { return }
        pending += 1
        played += 1
        if !countedPlay, played >= 1 {
            countedPlay = true
            do {
                _ = try await StashClient.shared.sceneAddPlay(id: sceneID)
                StashDebugLog.shared.log(.debug, "player", "play count incremented scene \(sceneID)")
            } catch {
                countedPlay = false
                StashDebugLog.shared.log(.warn, "player", "play count failed \(error.localizedDescription)")
            }
        }
        if pending >= 10 {
            await send(reason: "interval")
        }
    }

    func flush(reason: String) {
        Task { await send(reason: reason) }
    }

    private func send(reason: String) async {
        guard let player else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        let point = StashHTTPFraming.resumeSavePoint(position: seconds, duration: duration)
        let delta = pending
        let moved = abs(point - lastSent) >= 1
        guard delta >= 1 || (played >= 1 && moved) else { return }
        pending = 0
        lastSent = point
        do {
            try await StashClient.shared.saveActivity(id: sceneID, resume: point, playDuration: delta > 0 ? delta : nil)
            StashDebugLog.shared.log(.debug, "player", "resume save \(reason) \(StashFormat.clock(point)) scene \(sceneID) play +\(Int(delta))s")
        } catch {
            pending += delta
            StashDebugLog.shared.log(.warn, "player", "resume save failed \(error.localizedDescription)")
        }
    }
}

private struct ResumeBar: View {
    let scene: StashScene

    var body: some View {
        let duration = resumeDuration(scene)
        let decision = StashHTTPFraming.resumeDecision(resume: scene.resumeTime ?? 0, duration: duration)
        if decision.showsResume, duration > 0 {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.45))
                    Rectangle()
                        .fill(.white)
                        .frame(width: geo.size.width * CGFloat(min(decision.startAt / duration, 1)))
                }
            }
            .frame(height: 3)
        }
    }

    private func resumeDuration(_ scene: StashScene) -> Double {
        let files = (scene.files ?? []).map {
            StashHTTPFraming.FilePlayInfo(format: $0.format ?? "", videoCodec: $0.videoCodec ?? "", audioCodec: $0.audioCodec ?? "")
        }
        if let index = StashHTTPFraming.preferredPlayFileIndex(files: files),
           let sceneFiles = scene.files,
           sceneFiles.indices.contains(index),
           let value = sceneFiles[index].duration {
            return value
        }
        return scene.files?.compactMap(\.duration).first ?? 0
    }
}

private struct PlayTarget: Identifiable, Equatable {
    let url: URL
    let fallback: URL?
    let badge: String
    var startAt: Double = 0
    var id: String { badge + url.absoluteString }
}

private enum SceneEditPick: String, Identifiable {
    case tags, performers, studio
    var id: String { rawValue }
}
