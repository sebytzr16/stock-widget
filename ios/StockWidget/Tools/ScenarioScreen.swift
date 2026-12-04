import SwiftUI
import Charts

/// Two what-ifs: a price move applied to today's holdings, and a long-term projection of a
/// savings plan under low, base and high growth.
struct ScenarioScreen: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case priceMove = "Price move", projection = "Projection"
        var id: String { rawValue }
    }

    @State private var mode = Mode.priceMove

    var body: some View {
        ToolsPage { wide in
            VStack(spacing: 16) {
                Picker("Scenario", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                switch mode {
                case .priceMove: ScenarioShockView(wide: wide)
                case .projection: ScenarioProjectionView(wide: wide)
                }
            }
        }
        .navigationTitle("Scenario simulator")
    }
}

// MARK: Price move

private struct ScenarioShockView: View {
    let wide: Bool
    @State private var store = LedgerStore.shared
    @State private var percent = -10.0
    /// The symbol the move applies to; empty for all holdings.
    @State private var target = ""

    var body: some View {
        let summary = store.summary
        let positions = summary.holdings.compactMap { holding in
            holding.marketValue.map { ScenarioShockPosition(symbol: holding.symbol, value: $0) }
        }
        Group {
            if summary.holdings.isEmpty {
                ToolsNoHoldings(detail: "Add a holding to see what a price move would do to your portfolio. The projection works without holdings.")
            } else if positions.isEmpty {
                ToolsCard {
                    if store.isRefreshing { ProgressView("Loading prices") }
                    else { ToolsNote("No prices for your holdings yet. Check your connection and try again.") }
                }
            } else {
                let only = positions.contains { $0.symbol == target } ? target : nil
                let result = ScenarioShock.apply(positions, percent: Decimal(Int(percent)), only: only)
                ToolsColumns(wide: wide) {
                    controls(positions)
                    outcome(result, summary)
                } right: {
                    rows(result, summary.currency)
                }
            }
        }
        .task { await store.refresh() }
    }

    private func controls(_ positions: [ScenarioShockPosition]) -> some View {
        ToolsCard("Price move") {
            Picker("Applies to", selection: $target) {
                Text("All holdings").tag("")
                ForEach(positions, id: \.symbol) { Text($0.symbol).tag($0.symbol) }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            ToolsSliderRow(title: "Price change", value: $percent, range: -90...100, step: 1,
                           display: Format.percent(percent))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([-50.0, -30, -20, -10, 10, 20, 30], id: \.self) { preset in
                        Button("\(preset > 0 ? "+" : "")\(Int(preset))%") { percent = preset }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private func outcome(_ result: ScenarioShockResult, _ summary: PortfolioSummary) -> some View {
        let currency = summary.currency
        return ToolsCard("Result") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) {
                ToolsStat(label: "Value now", value: PortfolioFormat.money(result.before, currency))
                ToolsStat(label: "Value after", value: PortfolioFormat.money(result.after, currency))
                ToolsStat(label: "Change",
                          value: "\(PortfolioFormat.money(result.change, currency, signed: true)) (\(PortfolioFormat.percent(result.changePercent)))",
                          color: .trend(result.change.ledgerDouble))
                if let gain = summary.unrealizedGain {
                    ToolsStat(label: "Unrealized gain after", value: PortfolioFormat.money(gain + result.change, currency, signed: true),
                              color: .trend((gain + result.change).ledgerDouble))
                }
            }
            if !summary.missingPrices.isEmpty {
                ToolsNote("No price for \(summary.missingPrices.joined(separator: ", ")), so it is left out.")
            }
            ToolsNote("A what-if on today's prices and exchange rates, not a forecast.")
        }
    }

    private func rows(_ result: ScenarioShockResult, _ currency: String) -> some View {
        ToolsCard("Holdings") {
            ForEach(result.rows) { row in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.symbol).font(.subheadline.weight(.semibold))
                        Text(PortfolioFormat.money(row.before, currency)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(PortfolioFormat.money(row.after, currency)).font(.subheadline.monospacedDigit())
                        Text(PortfolioFormat.money(row.change, currency, signed: true))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.trend(row.change.ledgerDouble))
                    }
                }
                .accessibilityElement(children: .combine)
                if row.id != result.rows.last?.id { Divider() }
            }
        }
    }
}

// MARK: Projection

private struct ScenarioProjectionView: View {
    let wide: Bool
    @State private var store = LedgerStore.shared
    @State private var start: Decimal = 10_000
    @State private var monthly: Decimal = 200
    @State private var years = 20.0
    @State private var lowGrowth = 2.5
    @State private var growth = 5.0
    @State private var highGrowth = 7.5
    @State private var dividend = 2.0
    @State private var inflation = 2.0
    @State private var reinvest = true

    private static let labels = ["Low", "Base", "High"]
    private static let colors: [Color] = [.orange, .blue, .green]

    var body: some View {
        let home = store.homeCurrency
        let results = [lowGrowth, growth, highGrowth].map { rate in
            ScenarioProjection.run(ScenarioInput(
                startBalance: start.ledgerDouble, monthlyContribution: monthly.ledgerDouble, years: Int(years),
                annualGrowthPercent: rate, dividendYieldPercent: dividend, reinvestDividends: reinvest,
                annualInflationPercent: inflation))
        }
        ToolsColumns(wide: wide) {
            chart(results)
            inputs
        } right: {
            ForEach(Array(results.enumerated()), id: \.offset) { index, result in
                resultCard(Self.labels[index], Self.colors[index], result, home)
            }
            ToolsNote("Hypothetical illustration, not a forecast or recommendation; no guaranteed return. Contributions are added at the end of each month and amounts are rounded.")
        }
    }

    private func chart(_ results: [ScenarioResult]) -> some View {
        ToolsCard("Projected value") {
            Chart {
                ForEach(Array(results.enumerated()), id: \.offset) { index, result in
                    // A point every few months is enough for a smooth line.
                    let step = max(1, (result.points.count - 1) / 120)
                    ForEach(result.points.filter { $0.month % step == 0 || $0.month == result.points.count - 1 }, id: \.month) { point in
                        LineMark(x: .value("Years", Double(point.month) / 12), y: .value("Value", point.nominal))
                    }
                    .foregroundStyle(by: .value("Scenario", Self.labels[index]))
                }
            }
            .chartForegroundStyleScale(domain: Self.labels, range: Self.colors)
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let amount = value.as(Double.self) { Text(Format.compact(amount)) }
                    }
                }
            }
            .chartXAxisLabel("Years")
            .frame(height: 220)
        }
    }

    private var inputs: some View {
        ToolsCard("Assumptions") {
            ToolsAmountField(title: "Starting balance", value: $start)
            if let value = store.summary.marketValue, value > 0 {
                Button("Use portfolio value") { start = value.ledgerRounded(2) }
                    .font(.footnote)
            }
            ToolsAmountField(title: "Monthly contribution", value: $monthly)
            ToolsSliderRow(title: "Horizon", value: $years, range: 1...40, step: 1, display: "\(Int(years)) years")
            ToolsSliderRow(title: "Annual growth, low", value: $lowGrowth, range: 0...15, step: 0.25, display: ToolsFormat.rate(lowGrowth))
            ToolsSliderRow(title: "Annual growth, base", value: $growth, range: 0...15, step: 0.25, display: ToolsFormat.rate(growth))
            ToolsSliderRow(title: "Annual growth, high", value: $highGrowth, range: 0...15, step: 0.25, display: ToolsFormat.rate(highGrowth))
            ToolsSliderRow(title: "Dividend yield", value: $dividend, range: 0...10, step: 0.25, display: ToolsFormat.rate(dividend))
            ToolsSliderRow(title: "Inflation", value: $inflation, range: 0...10, step: 0.25, display: ToolsFormat.rate(inflation))
            Toggle(isOn: $reinvest) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reinvest dividends").font(.subheadline)
                    Text("Dividends buy more shares; off means they are paid out as cash.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func resultCard(_ label: String, _ color: Color, _ result: ScenarioResult, _ home: String) -> some View {
        ToolsCard {
            Label {
                Text(label).font(.headline)
            } icon: {
                Image(systemName: "circle.fill").font(.caption2).foregroundStyle(color)
            }
            HStack(alignment: .top) {
                ToolsStat(label: "Nominal", value: ToolsFormat.money(result.finalNominal, home))
                ToolsStat(label: "In today's money", value: ToolsFormat.money(result.finalReal, home))
            }
            ToolsNote("Contributed \(ToolsFormat.money(result.totalContributions, home)) · dividends \(ToolsFormat.money(result.totalDividends, home)) · growth \(ToolsFormat.money(result.totalGrowth, home))")
            ToolsNote("\(ToolsFormat.rate(result.input.annualGrowthPercent)) growth and \(ToolsFormat.rate(result.input.annualInflationPercent)) inflation a year, compounded monthly")
        }
    }
}
