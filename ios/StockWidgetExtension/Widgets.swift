import SwiftUI
import WidgetKit

@main
struct StockWidgets: WidgetBundle {
    var body: some Widget {
        OneStockWidget()
        WatchlistWidget()
        TickerStripWidget()
    }
}

// MARK: One stock (small) and its chart (medium)

struct OneStockWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "OneStock", intent: SelectStockIntent.self, provider: StockProvider()) { entry in
            OneStockView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("One Stock")
        .description("Price, today's change and chart for a stock you choose.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct OneStockView: View {
    let entry: QuotesEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let symbol = entry.symbols.first ?? ""
        let quote = entry.quotes[symbol]
        Group {
            if family == .systemSmall {
                VStack(alignment: .leading, spacing: 4) {
                    Text(symbol).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                    chart(quote, filled: false)
                    PriceText(quote: quote, font: .title3)
                    ChangeText(quote: quote, showsAmount: false)
                }
            } else {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(symbol).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                        Text(quote?.name ?? " ").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        PriceText(quote: quote, font: .title2)
                        ChangeText(quote: quote, showsAmount: true)
                        Text("Open \(Format.price(quote?.open)) · Prev \(Format.price(quote?.previousClose))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    chart(quote, filled: true)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .widgetURL(DeepLink.url(for: symbol))
    }

    @ViewBuilder private func chart(_ quote: Quote?, filled: Bool) -> some View {
        if let quote, quote.points.count > 1 {
            Sparkline(points: quote.points, baseline: quote.previousClose, color: .trend(quote.change),
                      lineWidth: 2, filled: filled)
                .accessibilityHidden(true)
        } else {
            Color.clear
        }
    }
}

// MARK: Watchlist (medium and large)

struct WatchlistWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Watchlist", intent: SelectWatchlistIntent.self, provider: WatchlistProvider(count: 6)) { entry in
            WatchlistWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Stock List")
        .description("A watchlist you choose, in the app's order, with a refresh button.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct WatchlistWidgetView: View {
    let entry: QuotesEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let symbols = entry.symbols.prefix(family == .systemLarge ? 6 : 3)
        VStack(spacing: 0) {
            if family == .systemLarge {
                HStack {
                    Text("Watchlist").font(.headline)
                    Spacer()
                    Text(entry.date, style: .time).font(.caption2).foregroundStyle(.secondary)
                    Button(intent: RefreshIntent()) {
                        Image(systemName: "arrow.clockwise").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Refresh")
                }
                .padding(.bottom, 6)
            }
            ForEach(Array(symbols.enumerated()), id: \.element) { index, symbol in
                if index > 0 { Divider() }
                Link(destination: DeepLink.url(for: symbol)) {
                    row(symbol, entry.quotes[symbol])
                }
                .frame(maxHeight: .infinity)
            }
            if symbols.isEmpty {
                Text("Add stocks in the app").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func row(_ symbol: String, _ quote: Quote?) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(symbol).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Text(quote?.name ?? " ").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let quote, quote.points.count > 1 {
                Sparkline(points: quote.points, baseline: quote.previousClose, color: .trend(quote.change))
                    .frame(width: 56, height: 24)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .trailing, spacing: 0) {
                PriceText(quote: quote, font: .subheadline)
                ChangeText(quote: quote, showsAmount: false)
            }
            .frame(minWidth: 70, alignment: .trailing)
        }
        .foregroundStyle(.primary)
    }
}

// MARK: Ticker strip (medium)

struct TickerStripWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "TickerStrip", intent: SelectWatchlistIntent.self, provider: WatchlistProvider(count: 4)) { entry in
            HStack(spacing: 10) {
                ForEach(entry.symbols.prefix(4), id: \.self) { symbol in
                    let quote = entry.quotes[symbol]
                    Link(destination: DeepLink.url(for: symbol)) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(symbol).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6)
                            if let quote, quote.points.count > 1 {
                                Sparkline(points: quote.points, baseline: quote.previousClose, color: .trend(quote.change))
                                    .accessibilityHidden(true)
                            } else {
                                Color.clear
                            }
                            PriceText(quote: quote, font: .footnote)
                            ChangeText(quote: quote, showsAmount: false)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(.primary)
                    }
                }
            }
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Ticker Strip")
        .description("The first four stocks of a watchlist you choose, side by side.")
        .supportedFamilies([.systemMedium])
    }
}

// MARK: Shared pieces

private struct PriceText: View {
    let quote: Quote?
    let font: Font

    var body: some View {
        Text(Format.price(quote?.price))
            .font(font.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

private struct ChangeText: View {
    let quote: Quote?
    let showsAmount: Bool

    var body: some View {
        Text(showsAmount ? "\(Format.signed(quote?.change)) (\(Format.percent(quote?.changePercent)))"
                         : Format.percent(quote?.changePercent))
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(Color.trend(quote?.change))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}
