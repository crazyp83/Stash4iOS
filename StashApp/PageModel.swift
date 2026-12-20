import Foundation

@MainActor
final class PageModel<Item: Identifiable>: ObservableObject where Item.ID == String {
    @Published private(set) var items: [Item] = []
    @Published private(set) var total = 0
    @Published private(set) var loading = false
    @Published var error: String?
    private var page = 1
    private var hasMore = true
    private var generation = 0

    func reload(fetch: (Int) async throws -> (count: Int, items: [Item])) async {
        generation += 1
        let generation = generation
        page = 1
        hasMore = true
        loading = true
        error = nil
        do {
            let result = try await fetch(1)
            guard generation == self.generation, !Task.isCancelled else { return }
            items = result.items
            total = result.count
            hasMore = items.count < result.count && !result.items.isEmpty
            loading = false
        } catch is CancellationError {
            return
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            loading = false
            self.error = StashHTTPFraming.displayError(error.localizedDescription)
        }
    }

    func loadMoreIfNeeded(currentID: String, fetch: (Int) async throws -> (count: Int, items: [Item])) async {
        guard currentID == items.last?.id, hasMore, !loading else { return }
        loading = true
        let next = page + 1
        let generation = generation
        do {
            let result = try await fetch(next)
            guard generation == self.generation, !Task.isCancelled else { return }
            let existing = Set(items.map(\.id))
            let fresh = result.items.filter { !existing.contains($0.id) }
            items.append(contentsOf: fresh)
            total = result.count
            page = next
            hasMore = !fresh.isEmpty && items.count < result.count
            loading = false
        } catch is CancellationError {
            return
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            loading = false
            self.error = StashHTTPFraming.displayError(error.localizedDescription)
        }
    }
}
