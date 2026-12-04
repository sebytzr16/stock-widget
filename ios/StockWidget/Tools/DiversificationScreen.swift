import SwiftUI

/// Concentration and mix of the holdings by value in the home currency. It reports
/// measurements with plain-language notes and makes no recommendation.
struct DiversificationScreen: View {
    @State private var store = LedgerStore.shared
    /// Instrument type by symbol, filled in from the fundamentals once they load.
    @State private var types: [String: String] = [:]

    var body: some View {
        let summary = store.summary
        let report = Diversification.analyze(summary.holdings.map { holding in
            DiversificationHolding(symbol: holding.symbol, value: holding.marketValue, currency: holding.priceCurrency,
                                   type: types[holding.symbol] ?? "", exchange: holding.exchange)
        }, home: summary.currency)
        ToolsPage { wide in
            if summary.holdings.isEmpty {
                ToolsNoHoldings(detail: "Add holdings to see how concentrated your portfolio is.")
            } else if let report {
                ToolsColumns(wide: wide) {
                    overview(report)
                    ToolsCard("Holdings") {
                        ForEach(report.weights) { ToolsWeightBar(label: $0.key, weight: $0.weight) }
                    }
                } right: {
                    category("By currency", report.byCurrency)
                    if !types.isEmpty { category("By type", report.byType) }
                    category("By exchange", report.byExchange)
                    if !report.missing.isEmpty {
                        ToolsNote("Not counted, because a price or exchange rate is missing: \(report.missing.joined(separator: ", ")).")
                    }
                    ToolsNote("These are measurements of your current mix at today's prices, not advice. Spreading money across holdings reduces concentration, not risk itself.")
                }
            } else {
                ToolsCard {
                    if store.isRefreshing { ProgressView("Loading prices") }
                    else { ToolsNote("No prices for your holdings yet. Check your connection and try again.") }
                }
            }
        }
        .navigationTitle("Diversification")
        .task { await store.refresh() }
        .task(id: summary.holdings.map(\.symbol)) {
            types = await ToolsMarketData.types(summary.holdings.map(\.symbol))
        }
    }

    private func overview(_ report: DiversificationReport) -> some View {
        ToolsCard("Concentration") {
            Text("\(PortfolioFormat.money(report.total, report.homeCurrency)) in \(report.counted) \(report.counted == 1 ? "holding" : "holdings")")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)], alignment: .leading, spacing: 10) {
                ToolsStat(label: "Largest holding", value: ToolsFormat.share(report.top1))
                ToolsStat(label: "Top three", value: ToolsFormat.share(report.top3))
                ToolsStat(label: "Herfindahl index", value: report.herfindahl.formatted(.number.precision(.fractionLength(2))))
                ToolsStat(label: "Effective holdings", value: report.effectiveHoldings.formatted(.number.precision(.fractionLength(1))))
            }
            ForEach(report.notes, id: \.self) { ToolsNote(text($0)) }
        }
    }

    @ViewBuilder private func category(_ title: String, _ weights: [DiversificationWeight]) -> some View {
        if !weights.isEmpty {
            ToolsCard(title) {
                ForEach(weights) { ToolsWeightBar(label: $0.key, weight: $0.weight) }
            }
        }
    }

    private func text(_ note: DiversificationNote) -> String {
        switch note {
        case .topHolding(let symbol, let weight):
            "\(symbol) is your largest holding at \(ToolsFormat.share(weight)) of the portfolio."
        case .topThree(let weight):
            "Your three largest holdings make up \(ToolsFormat.share(weight))."
        case .herfindahl(let index):
            "The Herfindahl index is \(index.formatted(.number.precision(.fractionLength(2)))): 1 means a single holding, values near 0 a very even mix."
        case .singleCurrency(let currency, let weight):
            "\(ToolsFormat.share(weight)) of the portfolio is priced in \(currency)."
        }
    }
}
