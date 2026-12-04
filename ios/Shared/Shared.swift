import SwiftUI
import Charts

/// A named list of stocks. The app can keep several and widgets can follow any of them.
struct Watchlist: Codable, Identifiable, Hashable {
    static let defaultID = "default"

    var id: String
    var name: String
    var symbols: [String]
}

/// State the app and its widgets both read, stored in the app group.
/// The app owns the watchlists (in its own preferences) and mirrors them here for the widgets.
enum SharedDefaults {
    static let group = "group.io.github.sebytzr16.stockwidget"
    static let defaultSymbols = ["AAPL", "MSFT", "NVDA", "GOOGL", "AMZN", "TSLA", "BTC-USD"]
    private static let symbolsKey = "watchlist.symbols"
    private static let listsKey = "watchlists.lists"
    private static let activeKey = "watchlists.active"

    private static var store: UserDefaults { UserDefaults(suiteName: group) ?? .standard }

    static var watchlists: [Watchlist] {
        if let data = store.data(forKey: listsKey), let lists = try? JSONDecoder().decode([Watchlist].self, from: data), !lists.isEmpty {
            return lists
        }
        // Before named lists existed there was one flat list.
        return [Watchlist(id: Watchlist.defaultID, name: "Watchlist", symbols: store.stringArray(forKey: symbolsKey) ?? defaultSymbols)]
    }

    static var activeID: String { store.string(forKey: activeKey) ?? Watchlist.defaultID }

    static func mirror(_ lists: [Watchlist], activeID: String) {
        if let data = try? JSONEncoder().encode(lists) { store.set(data, forKey: listsKey) }
        store.set(activeID, forKey: activeKey)
    }

    /// The symbols of one list, or of the list open in the app when `id` is nil or unknown.
    static func symbols(in id: String? = nil) -> [String] {
        let lists = watchlists
        let list = lists.first { $0.id == id } ?? lists.first { $0.id == activeID } ?? lists[0]
        return list.symbols
    }

    static var symbols: [String] { symbols() }
}

enum DeepLink {
    static func url(for symbol: String) -> URL {
        var components = URLComponents()
        components.scheme = "stockwidget"
        components.host = "stock"
        components.queryItems = [URLQueryItem(name: "symbol", value: symbol)]
        return components.url ?? URL(string: "stockwidget://stock")!
    }

    static func symbol(from url: URL) -> String? {
        guard url.scheme == "stockwidget" else { return nil }
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "symbol" }?.value
        return value.flatMap { $0.isEmpty ? nil : $0 }
    }
}

struct Sparkline: View {
    let points: [PricePoint]
    let baseline: Double?
    let color: Color
    var lineWidth: CGFloat = 1.5
    var filled = false

    var body: some View {
        let values = points.map(\.close) + (baseline.map { [$0] } ?? [])
        let low = values.min() ?? 0, high = values.max() ?? 1
        Chart {
            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                LineMark(x: .value("i", index), y: .value("p", point.close))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: lineWidth, lineJoin: .round))
                if filled {
                    AreaMark(x: .value("i", index), yStart: .value("low", low), yEnd: .value("p", point.close))
                        .foregroundStyle(.linearGradient(colors: [color.opacity(0.25), color.opacity(0)],
                                                         startPoint: .top, endPoint: .bottom))
                }
            }
            if let baseline {
                RuleMark(y: .value("prev", baseline))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: low...(high > low ? high : low + 1))
    }
}

extension Color {
    static func trend(_ change: Double?) -> Color {
        guard let change, change != 0 else { return .secondary }
        return change > 0 ? .green : .red
    }
}
