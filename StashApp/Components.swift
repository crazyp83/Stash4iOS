import SwiftUI

struct RemoteImage: View {
    let url: URL?
    var mode: ContentMode = .fill
    var symbol: String = "photo"
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: mode)
            } else {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: url?.absoluteString) {
            image = nil
            guard let url else { return }
            switch await StashClient.shared.picture(url) {
            case .raster(let loaded), .svg(let loaded):
                image = loaded
            case .placeholder:
                image = nil
            }
        }
    }
}

struct DebugScreen: View {
    var body: some View {
        DebugHub()
    }
}

struct StashDestination: View {
    let nav: Nav

    var body: some View {
        switch nav {
        case .scene(let id):
            SceneDetailView(id: id)
        case .performer(let id):
            PerformerDetailView(id: id)
        case .studio(let id):
            StudioDetailView(id: id)
        case .tag(let id):
            TagDetailView(id: id)
        case .group(let id):
            GroupDetailView(id: id)
        case .gallery(let id):
            GalleryDetailView(id: id)
        case .image(let id):
            ImageDetailView(id: id)
        case .serverSettings:
            ServerSettingsView()
        case .tasks:
            TasksView()
        case .logs:
            LogsView()
        case .debug:
            DebugScreen()
        }
    }
}

struct EntityPicker: View {
    let title: String
    let single: Bool
    @Binding var ids: [String]
    @Binding var names: [String: String]
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [NamedRef] = []
    @State private var error: String?

    let search: (String) async throws -> [NamedRef]

    var body: some View {
        NavigationStack {
            List {
                if !ids.isEmpty {
                    Section("Selected") {
                        ForEach(ids, id: \.self) { id in
                            Button(names[id] ?? id) { toggle(id, name: names[id] ?? id) }
                        }
                    }
                }
                Section("Results") {
                    if let error {
                        Text(error).foregroundStyle(.red)
                    }
                    ForEach(results) { item in
                        Button {
                            toggle(item.id, name: item.display)
                        } label: {
                            HStack {
                                Text(item.display)
                                Spacer()
                                if ids.contains(item.id) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search")
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: query) {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await load()
            }
        }
    }

    private func load() async {
        do {
            results = try await search(query)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func toggle(_ id: String, name: String) {
        if single {
            if ids == [id] {
                ids = []
                names = [:]
            } else {
                ids = [id]
                names = [id: name]
            }
            return
        }
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
            names[id] = nil
        } else {
            ids.append(id)
            names[id] = name
        }
    }
}

struct BrowserList<Item: Identifiable>: View where Item.ID == String {
    let title: String
    @ObservedObject var model: PageModel<Item>
    let sorts: [(String, String)]
    @Binding var sort: String
    @Binding var direction: String
    @Binding var query: String
    let link: (Item) -> Nav
    let image: (Item) -> URL?
    var symbol: String = "photo"
    let titleText: (Item) -> String
    let subtitle: (Item) -> String
    let reload: () async -> Void
    let loadMore: (String) async -> Void

    var body: some View {
        List {
            if let error = model.error {
                Text(error).foregroundStyle(.red)
            }
            ForEach(model.items) { item in
                NavigationLink(value: link(item)) {
                    HStack(spacing: 12) {
                        RemoteImage(url: image(item), symbol: symbol)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(titleText(item)).lineLimit(1)
                            Text(subtitle(item))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                .task { await loadMore(item.id) }
            }
            if model.loading {
                ProgressView()
            } else if model.items.isEmpty && model.error == nil {
                Text("Nothing here yet.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(title)
        .debugScreen(title)
        .searchable(text: $query)
        .refreshable { await reload() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $sort) {
                        ForEach(sorts, id: \.0) { item in
                            Text(item.1).tag(item.0)
                        }
                    }
                    Picker("Direction", selection: $direction) {
                        Text("Ascending").tag("ASC")
                        Text("Descending").tag("DESC")
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
            }
        }
    }
}

extension AppAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
