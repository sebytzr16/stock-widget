import WidgetKit

struct QuotesEntry: TimelineEntry {
    let date: Date
    let symbols: [String]
    let quotes: [String: Quote]

    static func sample(_ symbols: [String]) -> QuotesEntry {
        var quotes: [String: Quote] = [:]
        for (offset, symbol) in symbols.enumerated() {
            let base = 100.0 + Double(offset) * 55
            let points = (0..<40).map { i in
                PricePoint(time: Date(timeIntervalSince1970: Double(i) * 300),
                           close: base + sin(Double(i) / 5 + Double(offset)) * 2 + Double(i) * 0.05)
            }
            quotes[symbol] = Quote(symbol: symbol, name: symbol, currency: "USD", exchange: "",
                                   price: points.last?.close, previousClose: base, open: base + 0.4,
                                   dayHigh: nil, dayLow: nil, volume: nil, yearHigh: nil, yearLow: nil, points: points)
        }
        return QuotesEntry(date: .now, symbols: symbols, quotes: quotes)
    }
}

private func load(_ symbols: [String]) async -> Timeline<QuotesEntry> {
    let quotes = await YahooClient().quotes(symbols)
    let entry = QuotesEntry(date: .now, symbols: symbols, quotes: quotes)
    // Retry sooner when nothing came back (offline or rate limited).
    let minutes = quotes.isEmpty ? 5 : 15
    return Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(Double(minutes) * 60)))
}

/// The first `count` stocks of the chosen watchlist, or of the one open in the app.
struct WatchlistProvider: AppIntentTimelineProvider {
    let count: Int

    private func symbols(_ intent: SelectWatchlistIntent?) -> [String] {
        Array(SharedDefaults.symbols(in: intent?.list?.id).prefix(count))
    }

    func placeholder(in context: Context) -> QuotesEntry { .sample(symbols(nil)) }

    func snapshot(for configuration: SelectWatchlistIntent, in context: Context) async -> QuotesEntry {
        if context.isPreview { return .sample(symbols(configuration)) }
        return await load(symbols(configuration)).entries[0]
    }

    func timeline(for configuration: SelectWatchlistIntent, in context: Context) async -> Timeline<QuotesEntry> {
        await load(symbols(configuration))
    }
}

/// One stock chosen in the widget's settings.
struct StockProvider: AppIntentTimelineProvider {
    private func symbol(_ intent: SelectStockIntent) -> String {
        intent.stock?.id ?? SharedDefaults.symbols.first ?? "AAPL"
    }

    func placeholder(in context: Context) -> QuotesEntry { .sample(["AAPL"]) }

    func snapshot(for configuration: SelectStockIntent, in context: Context) async -> QuotesEntry {
        if context.isPreview { return .sample([symbol(configuration)]) }
        return await load([symbol(configuration)]).entries[0]
    }

    func timeline(for configuration: SelectStockIntent, in context: Context) async -> Timeline<QuotesEntry> {
        await load([symbol(configuration)])
    }
}
