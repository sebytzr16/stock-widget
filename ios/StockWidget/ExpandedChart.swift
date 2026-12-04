import SwiftUI
import Charts

/// The candle size of the full-screen chart.
enum CandleInterval: String, CaseIterable, Identifiable {
    case m1 = "1m", m5 = "5m", m15 = "15m", m30 = "30m", h1 = "1H", h4 = "4H", h8 = "8H", day = "D", week = "W", month = "M"
    var id: String { rawValue }

    /// What to ask Yahoo for, and how many of its bars make one candle.
    /// Yahoo has no 4- or 8-hour bars, so those are built from hourly ones.
    var request: (range: String, interval: String, group: Int) {
        switch self {
        case .m1: ("1d", "1m", 1)
        case .m5: ("5d", "5m", 1)
        case .m15: ("1mo", "15m", 1)
        case .m30: ("1mo", "30m", 1)
        case .h1: ("3mo", "1h", 1)
        case .h4: ("6mo", "1h", 4)
        case .h8: ("1y", "1h", 8)
        case .day: ("2y", "1d", 1)
        case .week: ("10y", "1wk", 1)
        case .month: ("max", "1mo", 1)
        }
    }

    var isIntraday: Bool { self != .day && self != .week && self != .month }

    var labelFormat: Date.FormatStyle {
        switch self {
        case .m1: .dateTime.hour().minute()
        // These span several days, so the label says which day.
        case .m5, .m15, .m30: .dateTime.weekday(.abbreviated).hour().minute()
        case .h1, .h4, .h8: .dateTime.month(.abbreviated).day().hour()
        case .day, .week: .dateTime.month(.abbreviated).day()
        case .month: .dateTime.month(.abbreviated).year(.twoDigits)
        }
    }

    var detailFormat: Date.FormatStyle {
        isIntraday ? .dateTime.month(.abbreviated).day().hour().minute() : .dateTime.year().month(.abbreviated).day()
    }
}

enum Candles {
    static let limit = 600

    /// A simple moving average of the closes; nil until `period` candles exist.
    static func movingAverage(_ bars: [PricePoint], period: Int) -> [Double?] {
        guard period > 0, bars.count >= period else { return Array(repeating: nil, count: bars.count) }
        var result: [Double?] = Array(repeating: nil, count: bars.count)
        var sum = 0.0
        for (index, bar) in bars.enumerated() {
            sum += bar.close
            if index >= period { sum -= bars[index - period].close }
            if index >= period - 1 { result[index] = sum / Double(period) }
        }
        return result
    }

    /// Merges every `size` consecutive bars of the same day into one candle.
    static func grouped(_ bars: [PricePoint], by size: Int, calendar: Calendar = .current) -> [PricePoint] {
        guard size > 1 else { return bars }
        var result: [PricePoint] = []
        var count = 0
        var day: Date?
        for bar in bars {
            let barDay = calendar.startOfDay(for: bar.time)
            if count == 0 || count == size || barDay != day {
                result.append(PricePoint(time: bar.time, close: bar.close, open: bar.open ?? bar.close,
                                         high: bar.high ?? bar.close, low: bar.low ?? bar.close, volume: bar.volume))
                count = 1
                day = barDay
            } else {
                var candle = result[result.count - 1]
                candle.close = bar.close
                candle.high = max(candle.high ?? bar.close, bar.high ?? bar.close)
                candle.low = min(candle.low ?? bar.close, bar.low ?? bar.close)
                if let volume = bar.volume { candle.volume = (candle.volume ?? 0) + volume }
                result[result.count - 1] = candle
                count += 1
            }
        }
        return result
    }
}

extension YahooClient {
    /// Candles for the full-screen chart, oldest first, at most `Candles.limit` of them.
    func candles(_ symbol: String, _ interval: CandleInterval) async throws -> [PricePoint] {
        let request = interval.request
        let json = try await get("v8/finance/chart/\(enc(symbol))?range=\(request.range)&interval=\(request.interval)&includePrePost=false")
        let bars = try Self.parseChart(json, range: .year).points
        return Array(Candles.grouped(bars, by: request.group).suffix(Candles.limit))
    }
}

/// A full-screen trading chart laid out the way charting apps do it: symbol and price on top,
/// a row of candle sizes, an O/H/L/C legend over the chart, the price scale on the right with the
/// last price tagged, volume along the bottom, and a crosshair when a candle is pressed.
/// Drag to scroll back, pinch to zoom.
struct ExpandedChartView: View {
    let symbol: String
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("chart.interval") private var intervalName = CandleInterval.m15.rawValue
    @AppStorage("chart.volume") private var showVolume = true
    @AppStorage("chart.ma20") private var showMA20 = false
    @AppStorage("chart.ma50") private var showMA50 = false
    @AppStorage("chart.ma200") private var showMA200 = false
    @State private var bars: [PricePoint] = []
    @State private var error: String?
    @State private var loading = true
    @State private var scrollX: Double = 0
    @State private var visible: Double = 70
    @State private var pinchStart: Double?
    @State private var selected: Double?
    /// The price scale: 1 and 0 mean automatic (fit the candles on screen). Dragging the scale
    /// stretches or squeezes it; dragging the chart up or down then moves it.
    @State private var priceZoom = 1.0
    @State private var priceShift = 0.0
    /// Where a drag on one of the scales started; while set, the chart itself is not being moved.
    @State private var dragStart: (zoom: Double, shift: Double, visible: Double, scrollX: Double)?
    @State private var panStart: Double?
    @State private var chartHeight: CGFloat = 300
    @State private var chartWidth: CGFloat = 300
    @State private var showingSettings = false
    /// The alert being created from the chart, with the price it starts at.
    @State private var newAlert: NewAlert?
    /// The alert whose tag was tapped, waiting for a choice: edit or remove.
    @State private var alertToRemove: AlertRule?
    @State private var alertToEdit: AlertRule?

    private struct NewAlert: Identifiable {
        let id = UUID()
        let price: Double?
    }

    /// One alert level drawn across the chart. Single alerts can be dragged; ladder levels can't.
    private struct AlertLine: Identifiable {
        let id: String
        let rule: AlertRule
        let price: Double
        var movable: Bool { !rule.isLadder }
    }

    private var style: ChartStyle { ChartSettings.shared.style }

    private var manualPrice: Bool { priceZoom != 1 || priceShift != 0 }

    private static let defaultVisible = 70.0

    private func autoVisible(_ count: Int) -> Double { min(Self.defaultVisible, Double(max(count, 15))) }

    private func manualTime(_ count: Int) -> Bool { abs(visible - autoVisible(count)) > 0.5 }

    /// Back to automatic: the price scale fits the candles on screen, the time scale shows the
    /// usual number of candles, and the chart sits on the latest one.
    private func resetScales(_ count: Int) {
        priceZoom = 1
        priceShift = 0
        resetTimeScale(count)
    }

    private func resetTimeScale(_ count: Int) {
        visible = autoVisible(count)
        let latest = max(Double(count) + 2 - visible, 0)
        // The chart ignores a new scroll position that arrives together with a new zoom,
        // so the position follows once the zoom has been applied.
        DispatchQueue.main.async { scrollX = latest }
    }

    /// The enabled price alerts for this symbol at the levels inside the price scale.
    /// A ladder draws its levels that are on screen, up to a limit.
    private func alertLines(floor: Double, ceiling: Double) -> [AlertLine] {
        guard style.showAlerts else { return [] }
        var lines: [AlertLine] = []
        for rule in store.alerts where rule.symbol == symbol && rule.kind == .price && rule.enabled {
            if rule.isLadder {
                var k = max(((floor - rule.low) / rule.step).rounded(.up), 0)
                while lines.count < 80 {
                    let level = rule.low + k * rule.step
                    guard level <= min(ceiling, rule.high + rule.step * 1e-9) else { break }
                    lines.append(AlertLine(id: "\(rule.id)-\(Int(k))", rule: rule, price: level))
                    k += 1
                }
            } else if rule.low >= floor, rule.low <= ceiling {
                lines.append(AlertLine(id: rule.id.uuidString, rule: rule, price: rule.low))
            }
        }
        return lines
    }

    /// A price picked off the chart, rounded the way prices are shown.
    private func tidy(_ price: Double) -> Double {
        let factor = pow(10, Double(price < 1 ? 4 : 2))
        return (price * factor).rounded() / factor
    }

    /// Moves a single alert to `price`.
    private func move(_ rule: AlertRule, to price: Double) {
        guard price > 0, let index = store.alerts.firstIndex(where: { $0.id == rule.id }) else { return }
        let rounded = tidy(price)
        store.alerts[index].low = rounded
        store.alerts[index].high = rounded
        // Moving the line is not a crossing: the next tick compares against the price now.
        store.alerts[index].lastPrice = store.quotes[symbol]?.price
    }

    private static let averages: [(period: Int, color: Color)] = [(20, .orange), (50, .blue), (200, .purple)]

    private var interval: CandleInterval { CandleInterval(rawValue: intervalName) ?? .m15 }

    private var shownAverages: [(period: Int, color: Color)] {
        Self.averages.filter { average in
            switch average.period {
            case 20: showMA20
            case 50: showMA50
            default: showMA200
            }
        }
    }

    /// The loaded candles with the last one tracking the live price.
    private var candles: [PricePoint] {
        guard var last = bars.last, let price = store.quotes[symbol]?.price else { return bars }
        last.close = price
        last.high = max(last.high ?? price, price)
        last.low = min(last.low ?? price, price)
        return bars.dropLast() + [last]
    }

    private var atLatest: Bool { scrollX + visible >= Double(bars.count) - 1 }

    var body: some View {
        // A navigation stack only so Close and Auto can sit in the toolbar, which the iPhone Duo
        // shows on its side rail on both screens.
        NavigationStack {
            content
                .toolbar(.visible, for: .navigationBar)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                    }
                    ToolbarItem(placement: .topBarTrailing) { autoButton }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add alert", systemImage: "alarm") {
                            newAlert = NewAlert(price: store.quotes[symbol]?.price)
                        }
                        .labelStyle(.iconOnly)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Chart settings", systemImage: "gearshape") { showingSettings = true }
                            .labelStyle(.iconOnly)
                    }
                }
                .background(style.background?.color ?? Color(.systemBackground))
                .sheet(isPresented: $showingSettings) {
                    ChartSettingsView()
                        .presentationDetents([.medium, .large])
                }
                .sheet(item: $newAlert) { draft in
                    AlertEditor(symbol: symbol, target: draft.price)
                }
                .sheet(item: $alertToEdit) { rule in AlertEditor(editing: rule) }
                .confirmationDialog(removeTitle, isPresented: Binding {
                    alertToRemove != nil
                } set: { if !$0 { alertToRemove = nil } }, titleVisibility: .visible) {
                    Button("Edit alert") {
                        alertToEdit = alertToRemove
                        alertToRemove = nil
                    }
                    Button("Remove alert", role: .destructive) {
                        if let rule = alertToRemove { store.removeAlert(rule.id) }
                        alertToRemove = nil
                    }
                }
        }
        // A background colour of their own picks light or dark text to go with it.
        .environment(\.colorScheme, style.background.map { $0.isLight ? .light : .dark } ?? colorScheme)
    }

    @Environment(\.colorScheme) private var colorScheme

    private var removeTitle: String {
        guard let rule = alertToRemove else { return "" }
        return rule.isLadder
            ? "Alert every \(Format.level(rule.step)) from \(Format.level(rule.low)) to \(Format.level(rule.high))"
            : "Alert at \(Format.price(rule.low))"
    }

    /// Lit while both scales fit themselves; tapping it puts them back that way.
    @ViewBuilder private var autoButton: some View {
        let count = bars.count
        let auto = !manualPrice && !manualTime(count)
        // An icon, because the rail only takes icon buttons; filled while automatic is on.
        Button("Auto", systemImage: auto ? "a.circle.fill" : "a.circle") { resetScales(count) }
            .labelStyle(.iconOnly)
            .tint(auto ? .accentColor : .secondary)
        .disabled(count < 2)
        .accessibilityLabel(auto ? "Automatic scales, on" : "Return to automatic scales")
    }

    private var content: some View {
        let candles = candles
        return VStack(spacing: 8) {
            topBar
            intervalBar
            ZStack(alignment: .topLeading) {
                if candles.count > 1 {
                    chart(candles)
                    legend(candles)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("No candles", systemImage: "chart.bar.xaxis",
                                           description: Text(error ?? "Yahoo has no \(interval.rawValue) data for \(symbol)."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 8) {
                    if candles.count > 1, !atLatest {
                        Button("Go to latest", systemImage: "chevron.right.2") {
                            withAnimation { scrollX = max(Double(bars.count) + 2 - visible, 0) }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.circle)
                    }
                }
                .padding(.trailing, 64)
                .padding(.bottom, 30)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .task(id: intervalName) {
            loading = true
            bars = []
            selected = nil
            priceZoom = 1
            priceShift = 0
            await load(resetScroll: true)
            // New candles keep arriving on short intervals.
            while interval.isIntraday, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                await load(resetScroll: false)
            }
        }
    }

    // MARK: Bars above the chart

    private var topBar: some View {
        let quote = store.quotes[symbol]
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(symbol).font(.headline)
                Text(quote?.name ?? " ").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 0) {
                Text(Format.price(quote?.price)).font(.headline.monospacedDigit())
                Text("\(Format.signed(quote?.change))  \(Format.percent(quote?.changePercent))")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(tone(quote?.change))
            }
        }
    }

    private var intervalBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(CandleInterval.allCases) { item in
                        Button(item.rawValue) { intervalName = item.rawValue }
                            .font(.subheadline.weight(item == interval ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(item == interval ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
                            .foregroundStyle(item == interval ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            .accessibilityAddTraits(item == interval ? .isSelected : [])
                    }
                }
            }
            .buttonStyle(.plain)
            Menu {
                Toggle("Volume", isOn: $showVolume)
                Toggle("Moving average 20", isOn: $showMA20)
                Toggle("Moving average 50", isOn: $showMA50)
                Toggle("Moving average 200", isOn: $showMA200)
            } label: {
                Label("Indicators", systemImage: "waveform.path.ecg")
                    .font(.subheadline)
            }
            .menuActionDismissBehavior(.disabled)
        }
    }

    /// The readout over the chart: the pressed candle, or the latest one.
    private func legend(_ candles: [PricePoint]) -> some View {
        let index = picked(candles)?.index ?? candles.count - 1
        let candle = candles[index]
        let previous = index > 0 ? candles[index - 1].close : candle.open ?? candle.close
        let change = candle.close - previous
        let color = tone(candle.close - (candle.open ?? candle.close))
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                ForEach([("O", candle.open), ("H", candle.high), ("L", candle.low), ("C", Optional(candle.close))], id: \.0) { item in
                    HStack(spacing: 2) {
                        Text(item.0).foregroundStyle(.secondary)
                        Text(Format.price(item.1)).foregroundStyle(color)
                    }
                }
                Text("\(change.formatted(.number.precision(.fractionLength(abs(candle.close) < 1 ? 4 : 2)).sign(strategy: .always()))) (\(Format.percent(previous == 0 ? nil : change / previous * 100)))")
                    .foregroundStyle(tone(change))
            }
            HStack(spacing: 8) {
                Text(candle.time.formatted(interval.detailFormat)).foregroundStyle(.secondary)
                if showVolume, let volume = candle.volume, volume > 0 {
                    Text("Vol \(Format.compact(volume))").foregroundStyle(.secondary)
                }
                ForEach(shownAverages, id: \.period) { average in
                    if let value = Candles.movingAverage(candles, period: average.period)[index] {
                        Text("MA\(average.period) \(Format.price(value))").foregroundStyle(average.color)
                    }
                }
            }
        }
        .font(.caption2.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.trailing, 60)
    }

    private func tone(_ change: Double?) -> Color {
        guard let change, change != 0 else { return .secondary }
        return style.bodyColor(change > 0)
    }

    // MARK: Chart

    private func picked(_ candles: [PricePoint]) -> (index: Int, point: PricePoint)? {
        guard let selected, !candles.isEmpty else { return nil }
        let index = min(max(Int(selected.rounded()), 0), candles.count - 1)
        return (index, candles[index])
    }

    /// The candles on screen, so the price scale and volume rescale as the chart scrolls.
    private func window(_ candles: [PricePoint]) -> ArraySlice<PricePoint> {
        let first = min(max(Int(scrollX.rounded(.down)), 0), candles.count - 1)
        let last = min(max(Int((scrollX + visible).rounded(.up)), first), candles.count - 1)
        return candles[first...last]
    }

    private func chart(_ candles: [PricePoint]) -> some View {
        let window = window(candles)
        let low = window.map { $0.low ?? $0.close }.min() ?? 0
        let high = window.map { $0.high ?? $0.close }.max() ?? 1
        let span = max(high - low, high * 0.001)
        let volumeTop = window.compactMap(\.volume).max() ?? 0
        let hasVolume = showVolume && volumeTop > 0
        // Automatic fit: room under the candles for the volume bars, and a little above for the legend.
        let autoFloor = low - span * (hasVolume ? 0.30 : 0.06)
        let autoCeiling = high + span * 0.14
        // The user's own stretch and shift of the price scale are applied on top of the fit.
        let middle = (autoFloor + autoCeiling) / 2 + priceShift
        let half = (autoCeiling - autoFloor) / 2 * priceZoom
        let floor = middle - half
        let ceiling = middle + half
        let range = ceiling - floor
        // Volume always occupies the bottom strip of the chart, whatever the price scale shows.
        let volumeHeight = range * 0.17
        let thinnest = range * 0.0015
        let stride = max((visible / 5).rounded(), 1)
        let averages = shownAverages.map { (period: $0.period, color: $0.color, values: Candles.movingAverage(candles, period: $0.period)) }
        let picked = picked(candles)
        // One point, in each axis's units, for the candle borders.
        let insetX = visible / Double(max(chartWidth - 60, 1))
        let insetY = range / Double(max(chartHeight - 30, 1))
        let alerts = alertLines(floor: floor, ceiling: ceiling)
        let canvas = style.background?.color ?? Color(.systemBackground)

        return Chart {
            ForEach(alerts) { line in
                RuleMark(y: .value("Alert", line.price))
                    .foregroundStyle(style.alertColor.color.opacity(line.movable ? 0.9 : 0.55))
                    .lineStyle(StrokeStyle(lineWidth: line.movable ? 1 : 0.7, dash: [6, 4]))
            }
            ForEach(Array(candles.enumerated()), id: \.offset) { index, point in
                let x = Double(index)
                let open = point.open ?? point.close
                let up = point.close >= open
                if hasVolume, let volume = point.volume, volume > 0 {
                    RectangleMark(xStart: .value("Start", x - 0.35), xEnd: .value("End", x + 0.35),
                                  yStart: .value("Base", floor),
                                  yEnd: .value("Volume", floor + volume / volumeTop * volumeHeight))
                        .foregroundStyle(style.bodyColor(up).opacity(0.35))
                }
                if style.wick {
                    RuleMark(x: .value("Candle", x), yStart: .value("Low", point.low ?? point.close),
                             yEnd: .value("High", point.high ?? point.close))
                        .foregroundStyle(style.wickColor(up))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
                // A candle that opened and closed at the same price still gets a visible body.
                let bottom = min(open, point.close)
                let top = max(max(open, point.close), bottom + thinnest)
                if style.borders {
                    RectangleMark(xStart: .value("Start", x - 0.35), xEnd: .value("End", x + 0.35),
                                  yStart: .value("Open", bottom), yEnd: .value("Close", top))
                        .foregroundStyle(style.borderColor(up))
                    // The inside, one point in from the border: the body colour, or the
                    // background for a hollow candle.
                    if top - bottom > insetY * 2, insetX < 0.3 {
                        RectangleMark(xStart: .value("Start", x - 0.35 + insetX), xEnd: .value("End", x + 0.35 - insetX),
                                      yStart: .value("Open", bottom + insetY), yEnd: .value("Close", top - insetY))
                            .foregroundStyle(style.body ? style.bodyColor(up) : canvas)
                    }
                } else if style.body {
                    RectangleMark(xStart: .value("Start", x - 0.35), xEnd: .value("End", x + 0.35),
                                  yStart: .value("Open", bottom), yEnd: .value("Close", top))
                        .foregroundStyle(style.bodyColor(up))
                }
            }
            ForEach(averages, id: \.period) { average in
                ForEach(Array(average.values.enumerated()), id: \.offset) { index, value in
                    if let value {
                        LineMark(x: .value("Candle", Double(index)), y: .value("Average", value),
                                 series: .value("Average", "MA\(average.period)"))
                            .foregroundStyle(average.color)
                            .lineStyle(StrokeStyle(lineWidth: 1.2))
                    }
                }
            }
            if style.lastPriceLine, let last = candles.last {
                let color = style.bodyColor(last.close >= (last.open ?? last.close))
                RuleMark(y: .value("Last", last.close))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 0.7, dash: [2, 3]))
            }
            if let picked {
                RuleMark(x: .value("Candle", Double(picked.index)))
                    .foregroundStyle(style.crosshairColor.color)
                    .lineStyle(StrokeStyle(lineWidth: 0.7, dash: [4, 3]))
                    .annotation(position: .bottom, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Text(picked.point.time.formatted(interval.detailFormat))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.background)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.primary, in: .rect(cornerRadius: 3))
                    }
                RuleMark(y: .value("Price", picked.point.close))
                    .foregroundStyle(style.crosshairColor.color)
                    .lineStyle(StrokeStyle(lineWidth: 0.7, dash: [4, 3]))
            }
        }
        .chartXScale(domain: -0.5...(Double(candles.count) + 2.5))
        .chartYScale(domain: floor...ceiling)
        .chartScrollableAxes(.horizontal)
        .chartXVisibleDomain(length: visible)
        .chartScrollPosition(x: $scrollX)
        .chartXSelection(value: $selected)
        .chartXAxis {
            AxisMarks(values: .stride(by: stride)) { value in
                if style.grid.showsVertical {
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.4)).foregroundStyle(style.gridColor.color)
                }
                AxisValueLabel {
                    if let x = value.as(Double.self), x >= 0, Int(x) < candles.count {
                        Text(candles[Int(x)].time.formatted(interval.labelFormat))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 7)) { value in
                // No price labels down in the volume area.
                if let price = value.as(Double.self), !hasVolume || price >= floor + range * 0.19 {
                    if style.grid.showsHorizontal {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.4)).foregroundStyle(style.gridColor.color)
                    }
                    AxisValueLabel { Text(Format.price(price)).monospacedDigit() }
                }
            }
        }
        // Price tags sit on the price scale at the right edge. They are drawn over the chart
        // because a mark's own annotation would scroll away with the candles.
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let frame = proxy.plotFrame.map({ geometry[$0] }) {
                    ForEach(alerts) { line in
                        if let y = proxy.position(forY: line.price), y >= 0, y <= frame.height {
                            alertTag(line)
                                .position(x: frame.maxX + 30, y: frame.minY + y)
                                .gesture(
                                    DragGesture(minimumDistance: 2, coordinateSpace: .named("chartOverlay"))
                                        .onChanged { value in
                                            guard line.movable,
                                                  let price: Double = proxy.value(atY: value.location.y - frame.minY) else { return }
                                            move(line.rule, to: price)
                                        },
                                    isEnabled: line.movable
                                )
                                .onTapGesture { alertToRemove = line.rule }
                                .zIndex(1)
                        }
                    }
                    if style.priceLabels, let last = candles.last, let y = proxy.position(forY: last.close), y >= 0, y <= frame.height {
                        priceTag(last.close, style.bodyColor(last.close >= (last.open ?? last.close)))
                            .position(x: frame.maxX + 26, y: frame.minY + y)
                    }
                    if let picked, let y = proxy.position(forY: picked.point.close), y >= 0, y <= frame.height {
                        priceTag(picked.point.close, .primary, text: .background)
                            .position(x: frame.maxX + 26, y: frame.minY + y)
                    }
                    // The price scale: drag up or down to stretch or squeeze it, double-tap for automatic.
                    Color.clear
                        .contentShape(.rect)
                        .frame(width: max(geometry.size.width - frame.maxX, 44), height: frame.height)
                        .position(x: frame.maxX + max(geometry.size.width - frame.maxX, 44) / 2, y: frame.midY)
                        .gesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    let start = dragStart ?? (priceZoom, priceShift, visible, scrollX)
                                    dragStart = start
                                    priceZoom = min(max(start.zoom * exp(value.translation.height / 160), 0.05), 20)
                                }
                                .onEnded { _ in dragStart = nil }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation {
                                priceZoom = 1
                                priceShift = 0
                            }
                        }
                        // Press and hold the scale to add an alert at that price.
                        .simultaneousGesture(
                            LongPressGesture(minimumDuration: 0.45)
                                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("chartOverlay")))
                                .onEnded { value in
                                    guard case .second(true, let drag?) = value,
                                          let price: Double = proxy.value(atY: drag.location.y - frame.minY) else { return }
                                    newAlert = NewAlert(price: tidy(price))
                                }
                        )
                        .accessibilityLabel("Price scale")
                        .accessibilityHint("Drag up or down to stretch or squeeze. Double-tap to fit automatically. Press and hold to add an alert.")
                    // The time scale: drag left or right to show more or fewer candles, double-tap to reset.
                    Color.clear
                        .contentShape(.rect)
                        .frame(width: frame.width, height: max(geometry.size.height - frame.maxY, 28))
                        .position(x: frame.midX, y: frame.maxY + max(geometry.size.height - frame.maxY, 28) / 2)
                        .gesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    let start = dragStart ?? (priceZoom, priceShift, visible, scrollX)
                                    dragStart = start
                                    // The newest candle on screen stays where it is.
                                    let right = start.scrollX + start.visible
                                    visible = min(max(start.visible * exp(-value.translation.width / 180), 15), Double(max(candles.count, 15)))
                                    scrollX = max(right - visible, 0)
                                }
                                .onEnded { _ in dragStart = nil }
                        )
                        .onTapGesture(count: 2) { resetTimeScale(candles.count) }
                        .accessibilityLabel("Time scale")
                        .accessibilityHint("Drag left or right to show more or fewer candles. Double-tap to reset.")
                }
            }
            .coordinateSpace(.named("chartOverlay"))
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: {
            chartHeight = $0.height
            chartWidth = $0.width
        }
        // Once the price scale is no longer automatic, dragging the chart up or down moves it.
        .simultaneousGesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    guard manualPrice, dragStart == nil,
                          panStart != nil || abs(value.translation.height) > abs(value.translation.width) else { return }
                    let start = panStart ?? priceShift
                    panStart = start
                    priceShift = start + value.translation.height / max(chartHeight, 1) * range
                }
                .onEnded { _ in panStart = nil }
        )
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    let start = pinchStart ?? visible
                    pinchStart = start
                    let center = scrollX + visible / 2
                    visible = min(max(start / value.magnification, 15), Double(max(candles.count, 15)))
                    scrollX = max(center - visible / 2, 0)
                }
                .onEnded { _ in pinchStart = nil }
        )
        .accessibilityLabel("\(symbol) candlestick chart, \(interval.rawValue) candles")
    }

    /// An alert's tag on the price scale, like a charting app's alarm-clock label.
    private func alertTag(_ line: AlertLine) -> some View {
        HStack(spacing: 2) {
            Image(systemName: "alarm.fill").font(.system(size: 8, weight: .bold))
            Text(Format.price(line.price)).font(.caption2.weight(.semibold).monospacedDigit())
        }
        .foregroundStyle(style.alertColor.isLight ? Color.black : Color.white)
        .padding(.horizontal, 3)
        .padding(.vertical, 1)
        .background(style.alertColor.color.opacity(line.movable ? 1 : 0.7), in: .rect(cornerRadius: 3))
        .contentShape(.rect.inset(by: -6))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Alert at \(Format.price(line.price))")
        .accessibilityHint(line.movable ? "Drag to move. Tap to edit or remove." : "Part of a ladder. Tap to edit or remove the ladder.")
    }

    private func priceTag(_ price: Double, _ color: some ShapeStyle, text: some ShapeStyle = Color.white) -> some View {
        Text(Format.price(price))
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(text)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(color, in: .rect(cornerRadius: 3))
            .allowsHitTesting(false)
    }

    private func load(resetScroll: Bool) async {
        do {
            let loaded = try await YahooClient().candles(symbol, interval)
            guard !Task.isCancelled else { return }
            let grew = loaded.count - bars.count
            let wasAtLatest = atLatest
            bars = loaded
            error = nil
            if resetScroll {
                visible = min(visible, Double(max(loaded.count, 15)))
                scrollX = max(Double(loaded.count) + 2 - visible, 0)
            } else if grew > 0, wasAtLatest {
                scrollX += Double(grew)
            }
        } catch is CancellationError {
        } catch {
            if bars.isEmpty { self.error = error.localizedDescription }
        }
        loading = false
    }
}
