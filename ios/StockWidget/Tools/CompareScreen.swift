import SwiftUI
import Charts

/// Up to four instruments side by side: percent change over a range on one chart, and a card
/// of quote figures each. A missing figure shows a dash, never zero.
struct CompareScreen: View {
    @State private var store = LedgerStore.shared
    @State private var app = AppStore.shared
    @State private var selected: [String] = []
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var searching = false
    @State private var range = CompareRange.year
    @State private var performance: [String: CompareNormalizedSeries] = [:]
    @State private var loading = false
    /// Quotes of picked symbols that are on neither the watchlist nor in the portfolio.
    @State private var fetched: [String: Quote] = [:]

    private static let colors: [Color] = [.blue, .orange, .purple, .teal]

    /// Symbols offered as chips: the watchlist, the holdings and anything picked by search.
    private var offered: [String] {
        var seen = Set<String>()
        return (app.symbols + store.holdings.map(\.symbol) + selected).filter { seen.insert($0).inserted }
    }

    var body: some View {
        let quotes = fetched.merging(store.quotes) { _, live in live }
        ToolsPage { wide in
            ToolsColumns(wide: wide) {
                picker
                if selected.isEmpty {
                    ToolsNote("Pick up to four instruments above.")
                } else {
                    chart
                }
            } right: {
                if !selected.isEmpty {
                    ForEach(selected, id: \.self) { quoteCard($0, quotes[$0]) }
                    ToolsNote("Prices from Yahoo Finance may be delayed. For information only, not investment advice.")
                }
            }
        }
        .navigationTitle("Compare")
        .task(id: selected + [range.rawValue]) { await load(known: quotes) }
    }

    private func toggle(_ symbol: String) {
        selected = CompareSeries.toggling(symbol, in: selected)
    }

    private func load(known: [String: Quote]) async {
        let symbols = selected, range = range
        guard !symbols.isEmpty else {
            performance = [:]
            return
        }
        loading = true
        async let missingQuotes = YahooClient().quotes(symbols.filter { known[$0] == nil })
        let series = await withTaskGroup(of: (String, CompareNormalizedSeries?).self) { group in
            for symbol in symbols {
                group.addTask { (symbol, CompareSeries.normalize(await ToolsMarketData.closes(symbol, range: range))) }
            }
            var found: [String: CompareNormalizedSeries] = [:]
            for await (symbol, normalized) in group { found[symbol] = normalized }
            return found
        }
        let newQuotes = await missingQuotes
        guard !Task.isCancelled else { return }
        performance = series
        fetched.merge(newQuotes) { _, new in new }
        loading = false
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        searching = true
        results = (try? await YahooClient().search(text)) ?? []
        searching = false
    }

    private var picker: some View {
        ToolsCard("Instruments") {
            if !offered.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(offered, id: \.self) { symbol in
                            let isOn = selected.contains(symbol)
                            Button(symbol) { toggle(symbol) }
                                .buttonStyle(.bordered)
                                .tint(isOn ? .accentColor : .secondary)
                                .controlSize(.small)
                                .disabled(!isOn && selected.count >= CompareSeries.maxSymbols)
                                .accessibilityAddTraits(isOn ? .isSelected : [])
                        }
                    }
                }
            }
            HStack {
                TextField("Search a symbol", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { Task { await search() } }
                Button("Search") { Task { await search() } }
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if searching { ProgressView() }
            ForEach(results.prefix(5)) { result in
                Button {
                    toggle(result.symbol)
                    query = ""
                    results = []
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.symbol).font(.subheadline.weight(.semibold))
                            Text(result.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(result.exchange).font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(selected.count >= CompareSeries.maxSymbols && !selected.contains(result.symbol.uppercased()))
            }
            ToolsNote("\(selected.count) of \(CompareSeries.maxSymbols) selected")
        }
    }

    private var chart: some View {
        let missing = selected.filter { performance[$0] == nil }
        return ToolsCard("Performance") {
            Picker("Range", selection: $range) {
                ForEach(CompareRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if performance.isEmpty {
                if loading { ProgressView("Loading").frame(maxWidth: .infinity, minHeight: 120) }
                else { ToolsNote("Could not load market data. Check your connection and try again.") }
            } else {
                Chart {
                    ForEach(selected, id: \.self) { symbol in
                        if let series = performance[symbol] {
                            ForEach(Array(series.times.enumerated()), id: \.offset) { index, time in
                                LineMark(x: .value("Date", time), y: .value("Change", series.percent[index]))
                            }
                            .foregroundStyle(by: .value("Symbol", symbol))
                        }
                    }
                    RuleMark(y: .value("Start", 0))
                        .foregroundStyle(.secondary.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                }
                .chartForegroundStyleScale(domain: selected, range: selected.indices.map { Self.colors[$0 % Self.colors.count] })
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let percent = value.as(Double.self) { Text("\(Int(percent))%") }
                        }
                    }
                }
                .frame(height: 240)
                .opacity(loading ? 0.5 : 1)
                if !missing.isEmpty, !loading {
                    ToolsNote("No price history for \(missing.joined(separator: ", ")) in this range.")
                }
                ToolsNote("Change since the start of the range, in percent, aligned by trading date.")
            }
        }
    }

    private func quoteCard(_ symbol: String, _ quote: Quote?) -> some View {
        let index = selected.firstIndex(of: symbol) ?? 0
        return ToolsCard {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(Self.colors[index % Self.colors.count])
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(symbol).font(.headline)
                    Text(quote?.name ?? "–").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Format.price(quote?.price)).font(.headline.monospacedDigit())
                    Text(Format.percent(quote?.changePercent))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.trend(quote?.change))
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)], alignment: .leading, spacing: 10) {
                ToolsStat(label: "Day range", value: span(quote?.dayLow, quote?.dayHigh))
                ToolsStat(label: "52-week", value: span(quote?.yearLow, quote?.yearHigh))
                ToolsStat(label: "Volume", value: Format.compact(quote?.volume))
                ToolsStat(label: "Currency", value: quote.flatMap { $0.currency.isEmpty ? nil : $0.currency } ?? "–")
                ToolsStat(label: "Exchange", value: quote.flatMap { $0.exchange.isEmpty ? nil : $0.exchange } ?? "–")
            }
            if quote == nil {
                ToolsNote(loading ? "Loading quote" : "No quote available for this symbol.")
            }
            HStack {
                Button("Open details") { app.open(symbol) }
                Spacer()
                Button("Remove", role: .destructive) { toggle(symbol) }
            }
            .font(.footnote)
            .buttonStyle(.borderless)
        }
    }

    private func span(_ low: Double?, _ high: Double?) -> String {
        guard let low, let high else { return "–" }
        return "\(Format.price(low)) – \(Format.price(high))"
    }
}
