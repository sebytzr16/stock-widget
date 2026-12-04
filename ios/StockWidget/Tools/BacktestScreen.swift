import SwiftUI

/// What buying a fixed amount every week or month would have done, over Yahoo's five-year
/// weekly closes. History only; nothing here is a forecast.
struct BacktestScreen: View {
    @State private var store = LedgerStore.shared
    @State private var app = AppStore.shared
    @State private var symbol = ""
    @State private var amount: Decimal = 100
    @State private var cadence = BacktestCadence.monthly
    @State private var startYears = 3.0
    @State private var series: [PricePoint] = []
    @State private var loading = false
    @State private var failed = false
    /// Quotes of watchlist symbols the app has not loaded yet; only their currency is needed.
    @State private var fetched: [String: Quote] = [:]

    private var sourceSymbols: [String] {
        var seen = Set<String>()
        return (app.symbols + store.holdings.map(\.symbol)).filter { seen.insert($0).inserted }
    }

    var body: some View {
        let home = store.homeCurrency
        let quotes = fetched.merging(store.quotes) { _, live in live }
        let candidates = BacktestDca.sameCurrencySymbols(sourceSymbols, currencyOf: quotes.mapValues(\.currency), home: home)
        ToolsPage { wide in
            ToolsColumns(wide: wide) {
                setup(candidates, home)
            } right: {
                ToolsCard("Result") { result(home) }
                ToolsNote("Prices: Yahoo Finance five-year history (weekly closes). Dividends are excluded because the series is not dividend-adjusted. Past performance does not predict future returns.")
            }
        }
        .navigationTitle("Recurring investment history")
        .task {
            let missing = sourceSymbols.filter { quotes[$0] == nil }
            if !missing.isEmpty { fetched = await YahooClient().quotes(missing) }
        }
        .onChange(of: candidates, initial: true) {
            if !candidates.contains(symbol) { symbol = candidates.first ?? "" }
        }
        .task(id: symbol) { await load() }
    }

    private func load() async {
        series = []
        failed = false
        guard !symbol.isEmpty else { return }
        loading = true
        defer { loading = false }
        do {
            let quote = try await YahooClient().quote(symbol, range: .fiveYears)
            if !Task.isCancelled { series = quote.points }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func setup(_ candidates: [String], _ home: String) -> some View {
        ToolsCard("Set up") {
            if candidates.isEmpty {
                ToolsNote(sourceSymbols.isEmpty
                    ? "Add a stock to your watchlist or portfolio first."
                    : "No watchlist or portfolio instrument is quoted in \(home).")
            } else {
                Picker("Instrument", selection: $symbol) {
                    ForEach(candidates, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                ToolsNote("Only instruments quoted in \(home) are shown, so the amount and the result use one currency.")
            }
            ToolsAmountField(title: "Amount per purchase", value: $amount)
            Picker("Cadence", selection: $cadence) {
                ForEach(BacktestCadence.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            ToolsSliderRow(title: "Started", value: $startYears, range: 1...5, step: 1,
                           display: Int(startYears) == 1 ? "1 year ago" : "\(Int(startYears)) years ago")
        }
    }

    @ViewBuilder private func result(_ home: String) -> some View {
        let start = ToolsDay.addingYears(ToolsDay.today(), -Int(startYears))
        let result = BacktestDca.run(BacktestInput(amount: amount, cadence: cadence, startDate: start, series: series))
        if loading {
            ProgressView("Loading")
        } else if failed {
            ToolsNote("Could not load market data. Check your connection and try again.")
        } else if symbol.isEmpty {
            ToolsNote("Pick an instrument to see the result.")
        } else if series.isEmpty || amount <= 0 {
            ToolsNote(amount <= 0 ? "Enter an amount per purchase." : "No price history for this instrument and period.")
        } else if result.isEmpty {
            ToolsNote("The price history ends before the first purchase date, so there is nothing to simulate.")
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) {
                ToolsStat(label: "Invested", value: PortfolioFormat.money(result.invested, home))
                ToolsStat(label: "Value now", value: PortfolioFormat.money(result.value, home))
                ToolsStat(label: "Gain", value: "\(PortfolioFormat.money(result.gain, home, signed: true)) (\(Format.percent(result.returnPercent)))",
                          color: .trend(result.gain?.ledgerDouble))
                ToolsStat(label: "Shares", value: PortfolioFormat.quantity(result.shares.ledgerRounded(8)))
            }
            if let first = result.purchases.first, let last = result.lastDate {
                ToolsNote("\(result.purchases.count) purchases from \(ToolsFormat.day(first.traded)) to \(ToolsFormat.day(last))")
            }
        }
    }
}
