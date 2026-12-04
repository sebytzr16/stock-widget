import SwiftUI
import Charts

/// The fundamentals cards under a stock's chart. It loads its own data, shows a small progress
/// row while the first load runs, and takes no space when Yahoo has nothing for the symbol.
struct FundamentalsSection: View {
    let symbol: String
    @State private var snapshot: FundamentalsSnapshot?
    @State private var loading = false
    @State private var width: CGFloat = 0
    @State private var expanded: Set<FundamentalsCardKind> = [.keyStats, .crypto]

    init(symbol: String) {
        self.symbol = symbol
    }

    var body: some View {
        // The stack stays in place even when empty: `.task` needs a view to hang on.
        VStack(alignment: .leading, spacing: 12) {
            if let snapshot, snapshot.symbol == symbol {
                let cards = snapshot.cards
                if !cards.isEmpty {
                    if FundamentalsRules.isStale(snapshot) {
                        Text("Fundamentals from \(FundamentalsFormat.day(snapshot.fetchedAt)); may be out of date.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if width >= 620, cards.count > 1 {
                        HStack(alignment: .top, spacing: 12) {
                            column(cards.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element))
                            column(cards.enumerated().filter { !$0.offset.isMultiple(of: 2) }.map(\.element))
                        }
                    } else {
                        column(cards)
                    }
                }
            } else if loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading fundamentals…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: symbol) {
            let store = FundamentalsStore.shared
            // A cached snapshot shows at once, even a day-old one, while a refresh is tried.
            snapshot = store.cached(symbol)
            loading = snapshot == nil
            let loaded = await store.load(symbol)
            guard !Task.isCancelled else { return }
            snapshot = loaded
            loading = false
        }
    }

    private func column(_ cards: [FundamentalsCard]) -> some View {
        VStack(spacing: 12) {
            ForEach(cards) { card in
                FundamentalsCardView(card: card, expanded: Binding(
                    get: { expanded.contains(card.kind) },
                    set: { open in
                        if open { expanded.insert(card.kind) } else { expanded.remove(card.kind) }
                    }
                ))
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

private struct FundamentalsCardView: View {
    let card: FundamentalsCard
    @Binding var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.title).font(.headline)
                        if let subtitle = card.subtitle {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 52)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Hide details" : "Show details")

            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(card.blocks.enumerated()), id: \.offset) { _, block in
                        blockView(block)
                    }
                }
                .padding(.bottom, 14)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 16))
    }

    @ViewBuilder private func blockView(_ block: FundamentalsBlock) -> some View {
        switch block {
        case .metrics(let rows):
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider() }
                FundamentalsMetricRow(metric: row)
            }
        case .heading(let title):
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.top, 14)
                .padding(.bottom, 4)
        case .text(let text):
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(12)
        case .note(let text):
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        case .insiders(let transactions, let currency):
            ForEach(Array(transactions.enumerated()), id: \.offset) { _, transaction in
                Divider()
                FundamentalsInsiderRow(transaction: transaction, currency: currency)
            }
        case .chart(let periods, let caption, let currency):
            FundamentalsPeriodChart(periods: periods, caption: caption, currency: currency)
        }
    }
}

private struct FundamentalsMetricRow: View {
    let metric: FundamentalsMetric
    @State private var explaining = false

    var body: some View {
        HStack(spacing: 12) {
            if let explanation = metric.explanation {
                Button(metric.label) { explaining = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .accessibilityHint("Show explanation")
                    .alert(metric.label, isPresented: $explaining) {
                        Button("Done", role: .cancel) {}
                    } message: {
                        Text(explanation)
                    }
            } else {
                Text(metric.label).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let link = metric.link {
                Link(metric.value, destination: link).lineLimit(1)
            } else {
                Text(metric.value)
                    .monospacedDigit()
                    .foregroundStyle(metric.signal.map { $0 ? Color.green : Color.red } ?? Color.primary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            }
        }
        .font(.subheadline)
        .frame(minHeight: 40)
    }
}

private struct FundamentalsInsiderRow: View {
    let transaction: FundamentalsSnapshot.InsiderTransaction
    let currency: String

    private var detail: String {
        [
            transaction.relation,
            transaction.date.map { FundamentalsFormat.day($0, utc: true) },
            transaction.shares.map { "\(FundamentalsFormat.count($0)) shares" },
            transaction.value.map { FundamentalsFormat.compactMoney($0, currency) },
        ].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(transaction.name).font(.subheadline.weight(.medium))
            if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            if let text = transaction.text {
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// Revenue and net income per period: one pair of bars each, revenue in the accent color and
/// income in green for a profit or red for a loss.
private struct FundamentalsPeriodChart: View {
    let periods: [FundamentalsSnapshot.Period]
    let caption: String
    let currency: String

    /// Axis names for the periods; made unique so two periods never share a slot.
    private var names: [String] {
        let labels = periods.map { $0.label.isEmpty ? "–" : $0.label }
        guard Set(labels).count != labels.count else { return labels }
        return labels.enumerated().map { "\($0.element) (\($0.offset + 1))" }
    }

    /// VoiceOver gets the figures themselves; the bars are only their picture.
    private var summary: String {
        caption + ": " + periods.map { period in
            [
                period.label.isEmpty ? nil : period.label,
                period.revenue.map { "Revenue " + FundamentalsFormat.compactMoney($0, currency) },
                period.earnings.map { "Net income " + FundamentalsFormat.compactMoney($0, currency) },
            ].compactMap { $0 }.joined(separator: ", ")
        }.joined(separator: "; ")
    }

    var body: some View {
        let income = periods.compactMap(\.earnings)
        let names = names
        VStack(alignment: .leading, spacing: 6) {
            Text(caption).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                legend(.accentColor, "Revenue")
                // The legend has to match the bars: green for a profit, red for a loss.
                if income.contains(where: { $0 < 0 }) && income.contains(where: { $0 >= 0 }) {
                    legend(.green, "Net income (profit)")
                    legend(.red, "Net income (loss)")
                } else if !income.isEmpty && income.allSatisfy({ $0 < 0 }) {
                    legend(.red, "Net income")
                } else {
                    legend(.green, "Net income")
                }
            }
            Chart {
                ForEach(Array(periods.enumerated()), id: \.offset) { index, period in
                    if let revenue = period.revenue {
                        BarMark(x: .value("Period", names[index]), y: .value("Amount", revenue))
                            .position(by: .value("Figure", "Revenue"))
                            .foregroundStyle(Color.accentColor)
                            .cornerRadius(3)
                    }
                    if let earnings = period.earnings {
                        BarMark(x: .value("Period", names[index]), y: .value("Amount", earnings))
                            .position(by: .value("Figure", "Net income"))
                            .foregroundStyle(earnings >= 0 ? Color.green : Color.red)
                            .cornerRadius(3)
                    }
                }
                if income.contains(where: { $0 < 0 }) {
                    RuleMark(y: .value("Zero", 0))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 0.5))
                }
            }
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let amount = value.as(Double.self) { Text(Format.compact(amount)) }
                    }
                }
            }
            .frame(height: 140)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary)
        }
        .padding(.top, 14)
    }

    private func legend(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}
