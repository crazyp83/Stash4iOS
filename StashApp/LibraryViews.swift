import SwiftUI

struct LibraryHome: View {
    var body: some View {
        List {
            NavigationLink("Performers") { PerformerBrowser() }
            NavigationLink("Studios") { StudioBrowser() }
            NavigationLink("Tags") { TagBrowser() }
            NavigationLink("Groups") { GroupBrowser() }
            NavigationLink("Galleries") { GalleryBrowser() }
            NavigationLink("Images") { ImageBrowser() }
            NavigationLink("Markers") { MarkerBrowser() }
        }
        .navigationTitle("Library")
        .debugScreen("Library")
        .navigationDestination(for: Nav.self) { StashDestination(nav: $0) }
    }
}

private struct PerformerGenderFilter: View {
    @Binding var gender: String

    static let choices: [(String, String)] = [
        ("", "All"),
        ("FEMALE", "Female"),
        ("MALE", "Male"),
        ("TRANSGENDER_FEMALE", "Transgender Female"),
        ("TRANSGENDER_MALE", "Transgender Male"),
        ("INTERSEX", "Intersex"),
        ("NON_BINARY", "Non-Binary")
    ]

    private var title: String {
        Self.choices.first { $0.0 == gender }?.1 ?? "Female"
    }

    var body: some View {
        Menu {
            Picker("Gender", selection: $gender) {
                ForEach(Self.choices, id: \.0) { choice in
                    Text(choice.1).tag(choice.0)
                }
            }
        } label: {
            Text(title)
        }
        .accessibilityIdentifier("performerGender")
    }
}

struct PerformerBrowser: View {
    @StateObject private var model = PageModel<StashPerformer>()
    @State private var query = ""
    @State private var committed = ""
    @State private var sort = "name"
    @State private var direction = "ASC"
    @State private var gender = StashSettings.performerGender

    var body: some View {
        browser
            .safeAreaInset(edge: .top, spacing: 0) {
                if !gender.isEmpty {
                    HStack {
                        Text("Gender: \(PerformerGenderFilter.choices.first { $0.0 == gender }?.1 ?? gender)")
                        Spacer()
                        Button("All") { gender = "" }
                            .accessibilityIdentifier("performerGenderAll")
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.bar)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PerformerGenderFilter(gender: $gender)
                }
            }
            .task(id: "\(committed)|\(sort)|\(direction)|\(gender)") { await reload() }
            .onChange(of: query) { _, newValue in debounce(newValue) }
            .onChange(of: gender) { _, newValue in StashSettings.performerGender = newValue }
    }

    private var browser: some View {
        BrowserList(
            title: "Performers",
            model: model,
            sorts: [("name", "Name"), ("rating", "Rating"), ("scenes_count", "Scenes"), ("created_at", "Created")],
            sort: $sort,
            direction: $direction,
            query: $query,
            link: { Nav.performer($0.id) },
            image: { StashClient.shared.mediaURL($0.imagePath) },
            symbol: "person.fill",
            titleText: { $0.displayTitle },
            subtitle: { $0.subtitle },
            reload: reload,
            loadMore: { id in await model.loadMoreIfNeeded(currentID: id, fetch: fetch) }
        )
    }

    private func reload() async { await model.reload(fetch: fetch) }
    private func fetch(_ page: Int) async throws -> (count: Int, items: [StashPerformer]) {
        try await StashClient.shared.performers(text: committed, page: page, sort: sort, direction: direction, gender: gender)
    }
    private func debounce(_ newValue: String) {
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if query == newValue { committed = newValue }
        }
    }
}

struct StudioBrowser: View {
    @StateObject private var model = PageModel<StashStudio>()
    @State private var query = ""
    @State private var committed = ""
    @State private var sort = "name"
    @State private var direction = "ASC"

    var body: some View {
        BrowserList(
            title: "Studios",
            model: model,
            sorts: [("name", "Name"), ("rating", "Rating"), ("scenes_count", "Scenes")],
            sort: $sort,
            direction: $direction,
            query: $query,
            link: { Nav.studio($0.id) },
            image: { StashClient.shared.mediaURL($0.imagePath) },
            symbol: "building.2",
            titleText: { $0.displayTitle },
            subtitle: { "\($0.sceneCount ?? 0) scenes" },
            reload: { await model.reload(fetch: fetch) },
            loadMore: { id in await model.loadMoreIfNeeded(currentID: id, fetch: fetch) }
        )
        .task(id: "\(committed)|\(sort)|\(direction)") { await model.reload(fetch: fetch) }
        .onChange(of: query) { _, newValue in
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if query == newValue { committed = newValue }
            }
        }
    }

    private func fetch(_ page: Int) async throws -> (count: Int, items: [StashStudio]) {
        try await StashClient.shared.studios(text: committed, page: page, sort: sort, direction: direction)
    }
}

struct TagBrowser: View {
    @StateObject private var model = PageModel<StashTag>()
    @State private var query = ""
    @State private var committed = ""
    @State private var sort = "name"
    @State private var direction = "ASC"

    var body: some View {
        BrowserList(
            title: "Tags",
            model: model,
            sorts: [("name", "Name"), ("scenes_count", "Scenes")],
            sort: $sort,
            direction: $direction,
            query: $query,
            link: { Nav.tag($0.id) },
            image: { StashClient.shared.mediaURL($0.imagePath) },
            symbol: "tag",
            titleText: { $0.displayTitle },
            subtitle: { "\($0.sceneCount ?? 0) scenes" },
            reload: { await model.reload(fetch: fetch) },
            loadMore: { id in await model.loadMoreIfNeeded(currentID: id, fetch: fetch) }
        )
        .task(id: "\(committed)|\(sort)|\(direction)") { await model.reload(fetch: fetch) }
        .onChange(of: query) { _, newValue in
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if query == newValue { committed = newValue }
            }
        }
    }

    private func fetch(_ page: Int) async throws -> (count: Int, items: [StashTag]) {
        try await StashClient.shared.tags(text: committed, page: page, sort: sort, direction: direction)
    }
}

struct GroupBrowser: View {
    @StateObject private var model = PageModel<StashGroup>()
    @State private var query = ""
    @State private var committed = ""
    @State private var sort = "name"
    @State private var direction = "ASC"

    var body: some View {
        BrowserList(
            title: "Groups",
            model: model,
            sorts: [("name", "Name"), ("date", "Date"), ("rating", "Rating")],
            sort: $sort,
            direction: $direction,
            query: $query,
            link: { Nav.group($0.id) },
            image: { StashClient.shared.mediaURL($0.frontImagePath) },
            symbol: "rectangle.stack",
            titleText: { $0.displayTitle },
            subtitle: { [$0.date, "\($0.sceneCount ?? 0) scenes"].compactMap { $0 }.joined(separator: " · ") },
            reload: { await model.reload(fetch: fetch) },
            loadMore: { id in await model.loadMoreIfNeeded(currentID: id, fetch: fetch) }
        )
        .task(id: "\(committed)|\(sort)|\(direction)") { await model.reload(fetch: fetch) }
        .onChange(of: query) { _, newValue in
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if query == newValue { committed = newValue }
            }
        }
    }

    private func fetch(_ page: Int) async throws -> (count: Int, items: [StashGroup]) {
        try await StashClient.shared.groups(text: committed, page: page, sort: sort, direction: direction)
    }
}

struct GalleryBrowser: View {
    @StateObject private var model = PageModel<StashGallery>()
    @State private var query = ""
    @State private var committed = ""
    @State private var sort = "date"
    @State private var direction = "DESC"

    var body: some View {
        BrowserList(
            title: "Galleries",
            model: model,
            sorts: [("title", "Title"), ("date", "Date"), ("rating", "Rating")],
            sort: $sort,
            direction: $direction,
            query: $query,
            link: { Nav.gallery($0.id) },
            image: { StashClient.shared.mediaURL($0.paths?.cover) },
            symbol: "photo.on.rectangle",
            titleText: { $0.displayTitle },
            subtitle: { "\($0.imageCount ?? 0) images" },
            reload: { await model.reload(fetch: fetch) },
            loadMore: { id in await model.loadMoreIfNeeded(currentID: id, fetch: fetch) }
        )
        .task(id: "\(committed)|\(sort)|\(direction)") { await model.reload(fetch: fetch) }
        .onChange(of: query) { _, newValue in
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if query == newValue { committed = newValue }
            }
        }
    }

    private func fetch(_ page: Int) async throws -> (count: Int, items: [StashGallery]) {
        try await StashClient.shared.galleries(text: committed, page: page, sort: sort, direction: direction)
    }
}

struct ImageBrowser: View {
    var galleryID: String?
    @StateObject private var model = PageModel<StashImage>()
    @State private var query = ""
    @State private var committed = ""
    @State private var sort = "date"
    @State private var direction = "DESC"
    @State private var viewer: ImageViewerTarget?

    var body: some View {
        ScrollView {
            VStack {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, image in
                        Button {
                            viewer = ImageViewerTarget(images: model.items, index: index)
                        } label: {
                            RemoteImage(url: StashClient.shared.mediaURL(image.paths?.thumbnail ?? image.paths?.image))
                                .frame(height: 110)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .task { await model.loadMoreIfNeeded(currentID: image.id, fetch: fetch) }
                    }
                }
                .padding(12)
                if let error = model.error { Text(error).foregroundStyle(.red) }
                if model.loading { ProgressView() }
            }
        }
        .navigationTitle(galleryID == nil ? "Images" : "Gallery images")
        .searchable(text: $query)
        .refreshable { await model.reload(fetch: fetch) }
        .task(id: "\(committed)|\(sort)|\(direction)|\(galleryID ?? "")") { await model.reload(fetch: fetch) }
        .onChange(of: query) { _, newValue in
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if query == newValue { committed = newValue }
            }
        }
        .fullScreenCover(item: $viewer) { target in
            ImageViewer(images: target.images, index: target.index)
        }
    }

    private func fetch(_ page: Int) async throws -> (count: Int, items: [StashImage]) {
        try await StashClient.shared.images(text: committed, page: page, sort: sort, direction: direction, galleryID: galleryID)
    }
}

private struct ImageViewerTarget: Identifiable {
    let id = UUID()
    let images: [StashImage]
    let index: Int
}

struct ImageViewer: View {
    let images: [StashImage]
    @State var index: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(images.enumerated()), id: \.element.id) { offset, image in
                    RemoteImage(url: StashClient.shared.mediaURL(image.paths?.image ?? image.paths?.preview ?? image.paths?.thumbnail), mode: .fit)
                        .tag(offset)
                        .padding()
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .automatic))
            Button("Close") { dismiss() }
                .buttonStyle(.borderedProminent)
                .padding()
        }
    }
}

struct MarkerBrowser: View {
    @StateObject private var model = PageModel<StashMarker>()
    @State private var query = ""
    @State private var committed = ""

    var body: some View {
        List {
            if let error = model.error { Text(error).foregroundStyle(.red) }
            ForEach(model.items) { marker in
                NavigationLink(value: Nav.scene(marker.scene?.id ?? "")) {
                    HStack {
                        RemoteImage(url: StashClient.shared.mediaURL(marker.screenshot))
                            .frame(width: 96, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading) {
                            Text(marker.title ?? marker.primaryTag?.display ?? "Marker")
                            Text([marker.scene?.display, StashFormat.clock(marker.seconds ?? 0)].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(marker.scene?.id == nil)
                .task { await model.loadMoreIfNeeded(currentID: marker.id) { page in
                    try await StashClient.shared.markers(text: committed, page: page)
                } }
            }
        }
        .navigationTitle("Markers")
        .searchable(text: $query)
        .task(id: committed) {
            await model.reload { page in try await StashClient.shared.markers(text: committed, page: page) }
        }
        .onChange(of: query) { _, newValue in
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if query == newValue { committed = newValue }
            }
        }
    }
}

struct PerformerDetailView: View {
    let id: String
    @State private var performer: StashPerformer?
    @State private var error: String?
    @State private var editing = false

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let performer {
                RemoteImage(url: StashClient.shared.mediaURL(performer.imagePath), symbol: "person.fill")
                    .frame(height: 240)
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets())
                LabeledContent("Name", value: performer.displayTitle)
                if let gender = performer.gender { LabeledContent("Gender", value: gender) }
                if let birthdate = performer.birthdate, !birthdate.isEmpty { LabeledContent("Birthdate", value: birthdate) }
                if let country = performer.country, !country.isEmpty { LabeledContent("Country", value: country) }
                if let height = performer.heightCm { LabeledContent("Height", value: "\(height) cm") }
                LabeledContent("Rating", value: StashFormat.stars(performer.rating100))
                LabeledContent("Favorite", value: (performer.favorite ?? false) ? "Yes" : "No")
                if let details = performer.details, !details.isEmpty { Text(details) }
                Section {
                    NavigationLink("Scenes") { SceneBrowser(lockedPerformerID: id, title: performer.displayTitle) }
                }
            }
        }
        .navigationTitle(performer?.displayTitle ?? "Performer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = true }.disabled(performer == nil) }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $editing) {
            if let performer { PerformerEditView(performer: performer) { await load() } }
        }
    }

    private func load() async {
        do { performer = try await StashClient.shared.performer(id: id); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct PerformerEditView: View {
    let performer: StashPerformer
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var disambiguation: String
    @State private var details: String
    @State private var gender: String
    @State private var birthdate: String
    @State private var country: String
    @State private var ethnicity: String
    @State private var eye: String
    @State private var hair: String
    @State private var height: String
    @State private var favorite: Bool
    @State private var rating: Double
    @State private var aliases: String
    @State private var urls: String
    @State private var error: String?

    init(performer: StashPerformer, onSaved: @escaping () async -> Void) {
        self.performer = performer
        self.onSaved = onSaved
        _name = State(initialValue: performer.name ?? "")
        _disambiguation = State(initialValue: performer.disambiguation ?? "")
        _details = State(initialValue: performer.details ?? "")
        _gender = State(initialValue: performer.gender ?? "")
        _birthdate = State(initialValue: performer.birthdate ?? "")
        _country = State(initialValue: performer.country ?? "")
        _ethnicity = State(initialValue: performer.ethnicity ?? "")
        _eye = State(initialValue: performer.eyeColor ?? "")
        _hair = State(initialValue: performer.hairColor ?? "")
        _height = State(initialValue: performer.heightCm.map(String.init) ?? "")
        _favorite = State(initialValue: performer.favorite ?? false)
        _rating = State(initialValue: Double(performer.rating100 ?? 0))
        _aliases = State(initialValue: (performer.aliasList ?? []).joined(separator: "\n"))
        _urls = State(initialValue: (performer.urls ?? []).joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                TextField("Name", text: $name)
                TextField("Disambiguation", text: $disambiguation)
                TextField("Details", text: $details, axis: .vertical)
                Picker("Gender", selection: $gender) {
                    Text("Unset").tag("")
                    Text("Female").tag("FEMALE")
                    Text("Male").tag("MALE")
                    Text("Transgender female").tag("TRANSGENDER_FEMALE")
                    Text("Transgender male").tag("TRANSGENDER_MALE")
                    Text("Intersex").tag("INTERSEX")
                    Text("Non-binary").tag("NON_BINARY")
                }
                TextField("Birthdate", text: $birthdate)
                TextField("Country", text: $country)
                TextField("Ethnicity", text: $ethnicity)
                TextField("Eye color", text: $eye)
                TextField("Hair color", text: $hair)
                TextField("Height (cm)", text: $height).keyboardType(.numberPad)
                Toggle("Favorite", isOn: $favorite)
                Slider(value: $rating, in: 0...100, step: 1)
                TextField("Aliases, one per line", text: $aliases, axis: .vertical)
                TextField("URLs, one per line", text: $urls, axis: .vertical)
            }
            .navigationTitle("Edit performer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
        }
    }

    private func save() async {
        guard StashFormat.validDay(birthdate) else { error = "Use a birthdate like 1990-04-02, or leave it blank."; return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { error = "A name is required."; return }
        var fields: [String: Any] = [
            "name": trimmed,
            "disambiguation": disambiguation,
            "details": details,
            "country": country,
            "ethnicity": ethnicity,
            "eye_color": eye,
            "hair_color": hair,
            "favorite": favorite,
            "alias_list": lines(aliases),
            "urls": lines(urls)
        ]
        fields["gender"] = gender.isEmpty ? NSNull() : gender
        fields["birthdate"] = birthdate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NSNull() : birthdate
        fields["height_cm"] = Int(height).map { $0 as Any } ?? NSNull()
        fields["rating100"] = rating > 0 ? Int(rating) : NSNull()
        do {
            try await StashClient.shared.updatePerformer(id: performer.id, fields: fields)
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct StudioDetailView: View {
    let id: String
    @State private var studio: StashStudio?
    @State private var error: String?
    @State private var editing = false

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let studio {
                RemoteImage(url: StashClient.shared.mediaURL(studio.imagePath), symbol: "building.2")
                    .frame(height: 180).frame(maxWidth: .infinity).listRowInsets(EdgeInsets())
                LabeledContent("Name", value: studio.displayTitle)
                LabeledContent("Rating", value: StashFormat.stars(studio.rating100))
                LabeledContent("Favorite", value: (studio.favorite ?? false) ? "Yes" : "No")
                LabeledContent("Organized", value: (studio.organized ?? false) ? "Yes" : "No")
                if let details = studio.details, !details.isEmpty { Text(details) }
                NavigationLink("Scenes") { SceneBrowser(lockedStudioID: id, title: studio.displayTitle) }
            }
        }
        .navigationTitle(studio?.displayTitle ?? "Studio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = true }.disabled(studio == nil) }
        .task { await load() }
        .sheet(isPresented: $editing) {
            if let studio { StudioEditView(studio: studio) { await load() } }
        }
    }

    private func load() async {
        do { studio = try await StashClient.shared.studio(id: id); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct StudioEditView: View {
    let studio: StashStudio
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var details: String
    @State private var favorite: Bool
    @State private var organized: Bool
    @State private var rating: Double
    @State private var aliases: String
    @State private var urls: String
    @State private var error: String?

    init(studio: StashStudio, onSaved: @escaping () async -> Void) {
        self.studio = studio
        self.onSaved = onSaved
        _name = State(initialValue: studio.name ?? "")
        _details = State(initialValue: studio.details ?? "")
        _favorite = State(initialValue: studio.favorite ?? false)
        _organized = State(initialValue: studio.organized ?? false)
        _rating = State(initialValue: Double(studio.rating100 ?? 0))
        _aliases = State(initialValue: (studio.aliases ?? []).joined(separator: "\n"))
        _urls = State(initialValue: (studio.urls ?? []).joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                TextField("Name", text: $name)
                TextField("Details", text: $details, axis: .vertical)
                Toggle("Favorite", isOn: $favorite)
                Toggle("Organized", isOn: $organized)
                Slider(value: $rating, in: 0...100, step: 1)
                TextField("Aliases, one per line", text: $aliases, axis: .vertical)
                TextField("URLs, one per line", text: $urls, axis: .vertical)
            }
            .navigationTitle("Edit studio")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
        }
    }

    private func save() async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { error = "A name is required."; return }
        let fields: [String: Any] = [
            "name": trimmed,
            "details": details,
            "favorite": favorite,
            "organized": organized,
            "rating100": rating > 0 ? Int(rating) : NSNull(),
            "aliases": lines(aliases),
            "urls": lines(urls)
        ]
        do {
            try await StashClient.shared.updateStudio(id: studio.id, fields: fields)
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct TagDetailView: View {
    let id: String
    @State private var tag: StashTag?
    @State private var error: String?
    @State private var editing = false

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let tag {
                RemoteImage(url: StashClient.shared.mediaURL(tag.imagePath), symbol: "tag")
                    .frame(height: 160).frame(maxWidth: .infinity).listRowInsets(EdgeInsets())
                LabeledContent("Name", value: tag.displayTitle)
                if let sort = tag.sortName, !sort.isEmpty { LabeledContent("Sort name", value: sort) }
                LabeledContent("Favorite", value: (tag.favorite ?? false) ? "Yes" : "No")
                if let description = tag.description, !description.isEmpty { Text(description) }
                NavigationLink("Scenes") { SceneBrowser(lockedTagID: id, title: tag.displayTitle) }
            }
        }
        .navigationTitle(tag?.displayTitle ?? "Tag")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = true }.disabled(tag == nil) }
        .task { await load() }
        .sheet(isPresented: $editing) {
            if let tag { TagEditView(tag: tag) { await load() } }
        }
    }

    private func load() async {
        do { tag = try await StashClient.shared.tag(id: id); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct TagEditView: View {
    let tag: StashTag
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var sortName: String
    @State private var description: String
    @State private var favorite: Bool
    @State private var aliases: String
    @State private var error: String?

    init(tag: StashTag, onSaved: @escaping () async -> Void) {
        self.tag = tag
        self.onSaved = onSaved
        _name = State(initialValue: tag.name ?? "")
        _sortName = State(initialValue: tag.sortName ?? "")
        _description = State(initialValue: tag.description ?? "")
        _favorite = State(initialValue: tag.favorite ?? false)
        _aliases = State(initialValue: (tag.aliases ?? []).joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                TextField("Name", text: $name)
                TextField("Sort name", text: $sortName)
                TextField("Description", text: $description, axis: .vertical)
                Toggle("Favorite", isOn: $favorite)
                TextField("Aliases, one per line", text: $aliases, axis: .vertical)
            }
            .navigationTitle("Edit tag")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
        }
    }

    private func save() async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { error = "A name is required."; return }
        let fields: [String: Any] = [
            "name": trimmed,
            "sort_name": sortName,
            "description": description,
            "favorite": favorite,
            "aliases": lines(aliases)
        ]
        do {
            try await StashClient.shared.updateTag(id: tag.id, fields: fields)
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct GroupDetailView: View {
    let id: String
    @State private var group: StashGroup?
    @State private var error: String?
    @State private var editing = false

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let group {
                RemoteImage(url: StashClient.shared.mediaURL(group.frontImagePath), symbol: "rectangle.stack")
                    .frame(height: 200).frame(maxWidth: .infinity).listRowInsets(EdgeInsets())
                LabeledContent("Name", value: group.displayTitle)
                if let date = group.date, !date.isEmpty { LabeledContent("Date", value: date) }
                if let director = group.director, !director.isEmpty { LabeledContent("Director", value: director) }
                if let duration = group.duration { LabeledContent("Duration", value: StashFormat.clock(Double(duration))) }
                LabeledContent("Rating", value: StashFormat.stars(group.rating100))
                if let synopsis = group.synopsis, !synopsis.isEmpty { Text(synopsis) }
                NavigationLink("Scenes") { SceneBrowser(lockedGroupID: id, title: group.displayTitle) }
            }
        }
        .navigationTitle(group?.displayTitle ?? "Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = true }.disabled(group == nil) }
        .task { await load() }
        .sheet(isPresented: $editing) {
            if let group { GroupEditView(group: group) { await load() } }
        }
    }

    private func load() async {
        do { group = try await StashClient.shared.group(id: id); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct GroupEditView: View {
    let group: StashGroup
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var synopsis: String
    @State private var date: String
    @State private var director: String
    @State private var duration: String
    @State private var rating: Double
    @State private var error: String?

    init(group: StashGroup, onSaved: @escaping () async -> Void) {
        self.group = group
        self.onSaved = onSaved
        _name = State(initialValue: group.name ?? "")
        _synopsis = State(initialValue: group.synopsis ?? "")
        _date = State(initialValue: group.date ?? "")
        _director = State(initialValue: group.director ?? "")
        _duration = State(initialValue: group.duration.map(String.init) ?? "")
        _rating = State(initialValue: Double(group.rating100 ?? 0))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                TextField("Name", text: $name)
                TextField("Synopsis", text: $synopsis, axis: .vertical)
                TextField("Date", text: $date)
                TextField("Director", text: $director)
                TextField("Duration (seconds)", text: $duration).keyboardType(.numberPad)
                Slider(value: $rating, in: 0...100, step: 1)
            }
            .navigationTitle("Edit group")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
        }
    }

    private func save() async {
        guard StashFormat.validDay(date) else { error = "Use a date like 2024-01-31, or leave it blank."; return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { error = "A name is required."; return }
        var fields: [String: Any] = [
            "name": trimmed,
            "synopsis": synopsis,
            "director": director,
            "rating100": rating > 0 ? Int(rating) : NSNull()
        ]
        fields["date"] = date.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NSNull() : date
        fields["duration"] = Int(duration).map { $0 as Any } ?? NSNull()
        do {
            try await StashClient.shared.updateGroup(id: group.id, fields: fields)
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct GalleryDetailView: View {
    let id: String
    @State private var gallery: StashGallery?
    @State private var error: String?
    @State private var editing = false

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let gallery {
                RemoteImage(url: StashClient.shared.mediaURL(gallery.paths?.cover), symbol: "photo.on.rectangle")
                    .frame(height: 200).frame(maxWidth: .infinity).listRowInsets(EdgeInsets())
                LabeledContent("Title", value: gallery.displayTitle)
                if let date = gallery.date, !date.isEmpty { LabeledContent("Date", value: date) }
                if let photographer = gallery.photographer, !photographer.isEmpty { LabeledContent("Photographer", value: photographer) }
                LabeledContent("Rating", value: StashFormat.stars(gallery.rating100))
                LabeledContent("Images", value: "\(gallery.imageCount ?? 0)")
                if let details = gallery.details, !details.isEmpty { Text(details) }
                NavigationLink("Open images") { ImageBrowser(galleryID: id) }
            }
        }
        .navigationTitle(gallery?.displayTitle ?? "Gallery")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = true }.disabled(gallery == nil) }
        .task { await load() }
        .sheet(isPresented: $editing) {
            if let gallery { GalleryEditView(gallery: gallery) { await load() } }
        }
    }

    private func load() async {
        do { gallery = try await StashClient.shared.gallery(id: id); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct GalleryEditView: View {
    let gallery: StashGallery
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var details: String
    @State private var date: String
    @State private var photographer: String
    @State private var organized: Bool
    @State private var rating: Double
    @State private var error: String?

    init(gallery: StashGallery, onSaved: @escaping () async -> Void) {
        self.gallery = gallery
        self.onSaved = onSaved
        _title = State(initialValue: gallery.title ?? "")
        _details = State(initialValue: gallery.details ?? "")
        _date = State(initialValue: gallery.date ?? "")
        _photographer = State(initialValue: gallery.photographer ?? "")
        _organized = State(initialValue: gallery.organized ?? false)
        _rating = State(initialValue: Double(gallery.rating100 ?? 0))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                TextField("Title", text: $title)
                TextField("Details", text: $details, axis: .vertical)
                TextField("Date", text: $date)
                TextField("Photographer", text: $photographer)
                Toggle("Organized", isOn: $organized)
                Slider(value: $rating, in: 0...100, step: 1)
            }
            .navigationTitle("Edit gallery")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
        }
    }

    private func save() async {
        guard StashFormat.validDay(date) else { error = "Use a date like 2024-01-31, or leave it blank."; return }
        var fields: [String: Any] = [
            "title": title,
            "details": details,
            "photographer": photographer,
            "organized": organized,
            "rating100": rating > 0 ? Int(rating) : NSNull()
        ]
        fields["date"] = date.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NSNull() : date
        do {
            try await StashClient.shared.updateGallery(id: gallery.id, fields: fields)
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct ImageDetailView: View {
    let id: String
    @State private var image: StashImage?
    @State private var error: String?
    @State private var editing = false
    @State private var viewing = false

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let image {
                Button { viewing = true } label: {
                    RemoteImage(url: StashClient.shared.mediaURL(image.paths?.image ?? image.paths?.thumbnail), mode: .fit)
                        .frame(height: 280)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets())
                LabeledContent("Title", value: image.displayTitle)
                if let date = image.date, !date.isEmpty { LabeledContent("Date", value: date) }
                LabeledContent("Rating", value: StashFormat.stars(image.rating100))
                if let details = image.details, !details.isEmpty { Text(details) }
            }
        }
        .navigationTitle(image?.displayTitle ?? "Image")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = true }.disabled(image == nil) }
        .task { await load() }
        .sheet(isPresented: $editing) {
            if let image { ImageEditView(image: image) { await load() } }
        }
        .fullScreenCover(isPresented: $viewing) {
            if let image { ImageViewer(images: [image], index: 0) }
        }
    }

    private func load() async {
        do { image = try await StashClient.shared.image(id: id); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct ImageEditView: View {
    let image: StashImage
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var details: String
    @State private var date: String
    @State private var photographer: String
    @State private var organized: Bool
    @State private var rating: Double
    @State private var error: String?

    init(image: StashImage, onSaved: @escaping () async -> Void) {
        self.image = image
        self.onSaved = onSaved
        _title = State(initialValue: image.title ?? "")
        _details = State(initialValue: image.details ?? "")
        _date = State(initialValue: image.date ?? "")
        _photographer = State(initialValue: image.photographer ?? "")
        _organized = State(initialValue: image.organized ?? false)
        _rating = State(initialValue: Double(image.rating100 ?? 0))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                TextField("Title", text: $title)
                TextField("Details", text: $details, axis: .vertical)
                TextField("Date", text: $date)
                TextField("Photographer", text: $photographer)
                Toggle("Organized", isOn: $organized)
                Slider(value: $rating, in: 0...100, step: 1)
            }
            .navigationTitle("Edit image")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
        }
    }

    private func save() async {
        guard StashFormat.validDay(date) else { error = "Use a date like 2024-01-31, or leave it blank."; return }
        var fields: [String: Any] = [
            "title": title,
            "details": details,
            "photographer": photographer,
            "organized": organized,
            "rating100": rating > 0 ? Int(rating) : NSNull()
        ]
        fields["date"] = date.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NSNull() : date
        do {
            try await StashClient.shared.updateImage(id: image.id, fields: fields)
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private func lines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}
