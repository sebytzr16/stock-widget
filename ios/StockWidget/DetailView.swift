import SwiftUI
import Charts

struct DetailView: View {
    let symbol: String
    @Environment(AppStore.self) private var store
    @State private var range: ChartRange = .day
    @State private var quote: Quote?
    @State private var news: [NewsItem] = []
    @State private var error: String?
    @State private var width: CGFloat = 0
    @State private var addingAlert = false
    @State private var expanded = false
    @AppStorage("chart.candles") private var candles = false

    /// Wide enough to put the chart and the figures side by side (iPhone Duo open, iPad).
    private var isWide: Bool { width >= 620 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if isWide {
                    HStack(alignment: .top, spacing: 24) {
                        chartBlock.frame(maxWidth: .infinity)
                        stats(columns: 1).frame(width: 220)
                    }
                } else {
                    chartBlock
                    stats(columns: 2)
                }
                FundamentalsSection(symbol: symbol)
                newsBlock
            }
            .padding()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .navigationTitle(symbol)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add alert", systemImage: "bell.badge") { addingAlert = true }
            }
        }
        .sheet(isPresented: $addingAlert) { AlertEditor(symbol: symbol) }
        .task(id: range) { await load() }
        .task {
            news = (try? await store.news(symbol)) ?? []
        }
        .refreshable { await load() }
    }

    /// The chart with its last bar following the live price, the way a trading chart ticks.
    private func live(_ quote: Quote) -> Quote {
        guard let price = store.quotes[symbol]?.price, var last = quote.points.last else { return quote }
        var quote = quote
        last.close = price
        if let high = last.high { last.high = max(high, price) }
        if let low = last.low { last.low = min(low, price) }
        quote.points[quote.points.count - 1] = last
        return quote
    }

    private var shown: Quote? { quote ?? (range == .day ? store.quotes[symbol] : nil) }

    private var header: some View {
        let live = store.quotes[symbol] ?? quote
        return VStack(alignment: .leading, spacing: 4) {
            Text(live?.name ?? symbol)
                .font(.title3.weight(.semibold))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Format.price(live?.price))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold).monospacedDigit())
                Text(live?.currency ?? "")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text("\(Format.signed(live?.change)) (\(Format.percent(live?.changePercent))) today")
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(Color.trend(live?.change))
            Text("Price from \(store.priceSource(symbol))").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var chartBlock: some View {
        VStack(spacing: 12) {
            Group {
                if let shown, shown.points.count > 1 {
                    PriceChart(quote: live(shown), range: range, candles: candles)
                } else if let error {
                    ContentUnavailableView("Couldn't load chart", systemImage: "wifi.slash", description: Text(error))
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: isWide ? 300 : 240)
            HStack(spacing: 10) {
                Picker("Range", selection: $range) {
                    ForEach(ChartRange.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Button(candles ? "Show line chart" : "Show candlesticks",
                       systemImage: candles ? "chart.xyaxis.line" : "chart.bar.xaxis") {
                    candles.toggle()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                Button("Expand chart", systemImage: "arrow.up.left.and.arrow.down.right") { expanded = true }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
            }
            .fullScreenCover(isPresented: $expanded) { ExpandedChartView(symbol: symbol) }
        }
    }

    private func stats(columns: Int) -> some View {
        let q = store.quotes[symbol] ?? quote
        let items: [(String, String)] = [
            ("Open", Format.price(q?.open)),
            ("Prev close", Format.price(q?.previousClose)),
            ("Day high", Format.price(q?.dayHigh)),
            ("Day low", Format.price(q?.dayLow)),
            ("52w high", Format.price(q?.yearHigh)),
            ("52w low", Format.price(q?.yearLow)),
            ("Volume", Format.compact(q?.volume)),
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24), count: columns), spacing: 0) {
            ForEach(items, id: \.0) { item in
                VStack(spacing: 0) {
                    LabeledContent(item.0) {
                        Text(item.1).monospacedDigit().foregroundStyle(.primary)
                    }
                    .font(.subheadline)
                    .padding(.vertical, 9)
                    Divider()
                }
            }
        }
    }

    @ViewBuilder private var newsBlock: some View {
        if !news.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("News").font(.headline).padding(.bottom, 4)
                let columns = Array(repeating: GridItem(.flexible(), spacing: 24, alignment: .top), count: isWide ? 2 : 1)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                    ForEach(news) { item in
                        Link(destination: item.link) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Text("\(item.publisher) · \(item.time.formatted(.relative(presentation: .named)))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10)
                        }
                    }
                }
            }
        }
    }

    private func load() async {
        do {
            let loaded = try await store.detail(symbol, range: range)
            quote = loaded
            error = nil
        } catch is CancellationError {
        } catch {
            quote = nil
            self.error = error.localizedDescription
        }
    }
}

private struct PriceChart: View {
    let quote: Quote
    let range: ChartRange
    let candles: Bool
    @State private var selected: Double?

    private var points: [PricePoint] { quote.points }
    private var style: ChartStyle { ChartSettings.shared.style }

    private var color: Color {
        guard let first = quote.previousClose ?? points.first?.close, let last = points.last?.close else { return .secondary }
        return style.bodyColor(last >= first)
    }

    private var picked: (index: Int, point: PricePoint)? {
        guard let selected, !points.isEmpty else { return nil }
        let index = min(max(Int(selected.rounded()), 0), points.count - 1)
        return (index, points[index])
    }

    private var timeFormat: Date.FormatStyle {
        switch range {
        case .day: .dateTime.hour().minute()
        case .week: .dateTime.weekday(.abbreviated).hour()
        case .month, .halfYear: .dateTime.month(.abbreviated).day()
        case .year, .fiveYears: .dateTime.month(.abbreviated).year(.twoDigits)
        }
    }

    var body: some View {
        let baseline = range == .day ? quote.previousClose : nil
        let lows = points.map { candles ? ($0.low ?? $0.close) : $0.close }
        let highs = points.map { candles ? ($0.high ?? $0.close) : $0.close }
        let low = min(lows.min() ?? 0, baseline ?? .infinity)
        let high = max(highs.max() ?? 1, baseline ?? -.infinity)
        let pad = max((high - low) * 0.06, high * 0.0005)
        // Bars are placed by position, not time, so nights and weekends leave no gaps.
        Chart {
            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                let x = Double(index)
                if candles {
                    let open = point.open ?? point.close
                    let up = point.close >= open
                    if style.wick {
                        RuleMark(x: .value("Bar", x), yStart: .value("Low", point.low ?? point.close),
                                 yEnd: .value("High", point.high ?? point.close))
                            .foregroundStyle(style.wickColor(up))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                    }
                    RectangleMark(xStart: .value("Start", x - 0.35), xEnd: .value("End", x + 0.35),
                                  yStart: .value("Open", open), yEnd: .value("Close", point.close))
                        .foregroundStyle(style.body ? style.bodyColor(up) : (style.borders ? style.borderColor(up) : .clear))
                } else {
                    LineMark(x: .value("Bar", x), y: .value("Price", point.close))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
                    AreaMark(x: .value("Bar", x), yStart: .value("Low", low - pad), yEnd: .value("Price", point.close))
                        .foregroundStyle(.linearGradient(colors: [color.opacity(0.25), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                }
            }
            if let baseline {
                RuleMark(y: .value("Previous close", baseline))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if let last = points.last {
                RuleMark(y: .value("Last", last.close))
                    .foregroundStyle(color.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 0.5))
                    .annotation(position: .trailing, spacing: 2) {
                        Text(Format.price(last.close))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3)
                            .background(color, in: .rect(cornerRadius: 3))
                    }
            }
            if let picked {
                RuleMark(x: .value("Bar", Double(picked.index)))
                    .foregroundStyle(.secondary)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        VStack(spacing: 0) {
                            if candles, let o = picked.point.open, let h = picked.point.high, let l = picked.point.low {
                                Text("O \(Format.price(o))  H \(Format.price(h))  L \(Format.price(l))  C \(Format.price(picked.point.close))")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                            } else {
                                Text(Format.price(picked.point.close)).font(.caption.weight(.semibold).monospacedDigit())
                            }
                            Text(picked.point.time.formatted(range == .day || range == .week
                                                             ? .dateTime.month(.abbreviated).day().hour().minute()
                                                             : .dateTime.year().month(.abbreviated).day()))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.background.secondary, in: .rect(cornerRadius: 6))
                    }
            }
        }
        .chartYScale(domain: (low - pad)...(high + pad))
        .chartXScale(domain: -0.5...(Double(max(points.count, 2)) - 0.5))
        .chartXSelection(value: $selected)
        .chartYAxis {
            AxisMarks { _ in
                if style.grid.showsHorizontal { AxisGridLine().foregroundStyle(style.gridColor.color) }
                AxisTick()
                AxisValueLabel()
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: Double(max(points.count / 4, 1)))) { value in
                if style.grid.showsVertical { AxisGridLine().foregroundStyle(style.gridColor.color) }
                AxisValueLabel {
                    if let x = value.as(Double.self), x >= 0, Int(x) < points.count {
                        Text(points[Int(x)].time.formatted(timeFormat))
                    }
                }
            }
        }
        .accessibilityLabel("\(quote.symbol) \(candles ? "candlestick" : "price") chart, \(range.rawValue)")
    }
}
