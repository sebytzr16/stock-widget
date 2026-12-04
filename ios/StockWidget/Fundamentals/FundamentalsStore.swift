import Foundation

/// Snapshots by symbol, in memory and in `fundamentals-cache.json`. A snapshot is fresh for a day;
/// an older one is still returned when a refresh fails, because old figures with their date beat
/// an empty page.
@MainActor
final class FundamentalsStore {
    static let shared = FundamentalsStore()
    nonisolated private static let file = "fundamentals-cache.json"

    private var snapshots: [String: FundamentalsSnapshot]
    private var inFlight: [String: Task<FundamentalsSnapshot, Error>] = [:]

    private init() {
        snapshots = Storage.load([String: FundamentalsSnapshot].self, from: Self.file) ?? [:]
    }

    func cached(_ symbol: String) -> FundamentalsSnapshot? { snapshots[symbol] }

    /// The fresh snapshot for a symbol, fetching it when the cached one is missing or a day old.
    /// Nil when Yahoo has nothing or refuses and nothing is cached.
    func load(_ symbol: String) async -> FundamentalsSnapshot? {
        if let cached = snapshots[symbol], !FundamentalsRules.isStale(cached) { return cached }
        // The fetch is not tied to the view that asked: leaving the page still fills the cache,
        // and a second request for the same symbol waits for the first.
        let task = inFlight[symbol] ?? Task { try await FundamentalsClient.shared.fundamentals(symbol) }
        inFlight[symbol] = task
        let fetched = try? await task.value
        inFlight[symbol] = nil
        guard let fetched else { return snapshots[symbol] }
        if snapshots[symbol] != fetched {
            snapshots[symbol] = fetched
            // Dropping day-old snapshots on every save keeps the file from growing forever.
            snapshots = snapshots.filter { !FundamentalsRules.isStale($0.value) }
            let copy = snapshots
            Task.detached(priority: .utility) { Storage.save(copy, to: Self.file) }
        }
        return fetched
    }
}
