import Foundation
import Observation

/// The movers lists Yahoo serves without a key, in the order the Android app offers them.
enum MoversCategory: String, CaseIterable, Identifiable {
    case trending, gainers, losers, mostActive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .trending: "Trending"
        case .gainers: "Gainers"
        case .losers: "Losers"
        case .mostActive: "Most active"
        }
    }

    /// Yahoo's predefined screener; trending has its own endpoint.
    var screenerID: String? {
        switch self {
        case .trending: nil
        case .gainers: "day_gainers"
        case .losers: "day_losers"
        case .mostActive: "most_actives"
        }
    }
}

/// One mover. Price, change and volume stay nil when Yahoo leaves them out, so nothing missing shows as zero.
struct MoversItem: Identifiable, Hashable {
    let symbol: String
    var name: String?
    var price: Double?
    var changePercent: Double?
    var volume: Double?
    var id: String { symbol }
}

extension YahooClient {
    func movers(_ category: MoversCategory) async throws -> [MoversItem] {
        let json: [String: Any]
        if let id = category.screenerID {
            json = try await get("v1/finance/screener/predefined/saved?scrIds=\(enc(id))&count=25&region=US")
        } else {
            json = try await get("v1/finance/trending/US")
        }
        let items = Self.parseMovers(json)
        guard !items.isEmpty else { throw Failure.noData("Yahoo returned no movers") }
        return items
    }

    /// Screener and trending responses share one shape; trending rows carry only the symbol.
    static func parseMovers(_ json: [String: Any]) -> [MoversItem] {
        let result = ((json["finance"] as? [String: Any])?["result"] as? [[String: Any]])?.first
        var seen = Set<String>()
        return (result?["quotes"] as? [[String: Any]] ?? []).compactMap { o in
            guard let symbol = text(o["symbol"])?.uppercased(), seen.insert(symbol).inserted else { return nil }
            func number(_ key: String) -> Double? {
                guard let d = (o[key] as? NSNumber)?.doubleValue, d.isFinite else { return nil }
                return d
            }
            return MoversItem(symbol: symbol,
                              name: text(o["shortName"]) ?? text(o["longName"]),
                              price: number("regularMarketPrice").flatMap { $0 > 0 ? $0 : nil },
                              changePercent: number("regularMarketChangePercent"),
                              volume: number("regularMarketVolume").flatMap { $0 > 0 ? $0 : nil })
        }
    }

    private static func text(_ value: Any?) -> String? {
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
}

@MainActor
@Observable
final class MoversModel {
    struct Snapshot {
        var items: [MoversItem]
        var fetchedAt: Date
    }

    /// A list is reused for this long before the next visit fetches it again.
    static let lifetime: TimeInterval = 15 * 60

    var snapshots: [MoversCategory: Snapshot] = [:]
    var errors: [MoversCategory: String] = [:]
    var loading: Set<MoversCategory> = []
    /// Day charts for trending symbols: the trending list has no prices of its own.
    var quotes: [String: Quote] = [:]

    private let client = YahooClient()

    func load(_ category: MoversCategory, force: Bool = false) async {
        if !force, let snapshot = snapshots[category], Date.now.timeIntervalSince(snapshot.fetchedAt) < Self.lifetime { return }
        guard !loading.contains(category) else { return }
        loading.insert(category)
        defer { loading.remove(category) }
        do {
            let items = try await client.movers(category)
            snapshots[category] = Snapshot(items: items, fetchedAt: .now)
            errors[category] = nil
            let unpriced = items.filter { $0.price == nil }.map(\.symbol)
            if !unpriced.isEmpty { await fill(category, symbols: unpriced) }
        } catch {
            if Task.isCancelled { return }
            errors[category] = error.localizedDescription
        }
    }

    private func fill(_ category: MoversCategory, symbols: [String]) async {
        let found = await client.quotes(symbols)
        guard !found.isEmpty, var snapshot = snapshots[category] else { return }
        quotes.merge(found) { _, new in new }
        for index in snapshot.items.indices {
            guard let quote = found[snapshot.items[index].symbol] else { continue }
            snapshot.items[index].name = snapshot.items[index].name ?? quote.name
            snapshot.items[index].price = quote.price
            snapshot.items[index].changePercent = quote.changePercent
            snapshot.items[index].volume = quote.volume.flatMap { $0 > 0 ? $0 : nil }
        }
        snapshots[category] = snapshot
    }
}
