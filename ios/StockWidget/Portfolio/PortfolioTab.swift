import SwiftUI
import Charts

enum PortfolioRoute: Hashable {
    case transactions(symbol: String?)
    case plans
}

/// What the transaction editor was opened for.
struct LedgerEditorRequest: Identifiable {
    let id = UUID()
    var editing: LedgerTransaction?
    var symbol: String?
}

/// The Portfolio tab: totals, holdings, allocation, performance and recent activity.
struct PortfolioTab: View {
    @State private var store = LedgerStore.shared
    @State private var path: [PortfolioRoute] = []
    @State private var width: CGFloat = 0
    @State private var editor: LedgerEditorRequest?
    @State private var showingInbox = false
    @State private var editingPosition: PortfolioHolding?
    @State private var closing: String?

    init() {}

    var body: some View {
        NavigationStack(path: $path) {
            let summary = store.summary
            ScrollView {
                Group {
                    if store.transactions.isEmpty {
                        empty
                    } else if width >= 620 {
                        // Wide screens: totals and charts on the left, the lists on the right.
                        HStack(alignment: .top, spacing: 16) {
                            VStack(spacing: 16) {
                                PortfolioSummaryCard(summary: summary)
                                PortfolioAllocationCard(summary: summary)
                                PortfolioPerformanceCard()
                            }
                            .frame(maxWidth: .infinity)
                            VStack(spacing: 16) {
                                notices
                                holdings(summary)
                                PortfolioActivityCard { path.append(.transactions(symbol: nil)) }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        VStack(spacing: 16) {
                            PortfolioSummaryCard(summary: summary)
                            notices
                            holdings(summary)
                            PortfolioAllocationCard(summary: summary)
                            PortfolioPerformanceCard()
                            PortfolioActivityCard { path.append(.transactions(symbol: nil)) }
                        }
                    }
                }
                .padding(16)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .navigationTitle("Portfolio")
            .refreshable { await store.refresh() }
            .toolbar { toolbar }
            .navigationDestination(for: PortfolioRoute.self) { route in
                switch route {
                case .transactions(let symbol): LedgerTransactionsView(symbol: symbol)
                case .plans: PlansView()
                }
            }
            .sheet(item: $editor) { LedgerTransactionEditor(request: $0) }
            .sheet(isPresented: $showingInbox) { PlanInboxView(promptOnly: true) }
            .sheet(item: $editingPosition) { PortfolioPositionSheet(holding: $0) }
            .confirmationDialog("Close \(closing ?? "") position?", isPresented: closingBinding, titleVisibility: .visible) {
                Button("Close position", role: .destructive) {
                    if let closing { try? store.adjustPosition(closing, to: nil) }
                }
            } message: {
                Text("The position is set to zero shares. Its transactions stay in the history.")
            }
            .task {
                // Holdings outside the watchlist have no live stream; poll them.
                while !Task.isCancelled {
                    await store.refresh()
                    try? await Task.sleep(for: .seconds(60))
                }
            }
        }
    }

    private var closingBinding: Binding<Bool> {
        Binding { closing != nil } set: { if !$0 { closing = nil } }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Add transaction", systemImage: "plus") { editor = LedgerEditorRequest() }
                .disabled(!store.isWritable)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Transactions", systemImage: "list.bullet") { path.append(.transactions(symbol: nil)) }
                Button("Recurring plans", systemImage: "repeat") { path.append(.plans) }
                Picker("Home currency", selection: $store.homeCurrency) {
                    ForEach(LedgerCurrency.homeChoices, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
            }
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No holdings yet", systemImage: "chart.pie")
        } description: {
            Text("Add your first buy, or import your transactions from a CSV file, to see your portfolio's value and return.")
        } actions: {
            Button("Add transaction") { editor = LedgerEditorRequest() }
                .buttonStyle(.borderedProminent)
                .disabled(!store.isWritable)
            Button("Import or set up plans") { path.append(.transactions(symbol: nil)) }
        }
        .frame(maxWidth: .infinity, minHeight: 360)
    }

    @ViewBuilder private var notices: some View {
        if !store.isWritable {
            Label("The saved ledger could not be read, so changes are turned off to protect it.",
                  systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        let waiting = store.inbox.count
        if waiting > 0 {
            Button { showingInbox = true } label: {
                HStack {
                    Label(waiting == 1 ? "1 recurring purchase to review" : "\(waiting) recurring purchases to review",
                          systemImage: "tray.full")
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                }
                .padding(12)
                .background(.tint.opacity(0.12), in: .rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
        HStack(spacing: 12) {
            Button { path.append(.transactions(symbol: nil)) } label: {
                Label("Transactions", systemImage: "list.bullet").frame(maxWidth: .infinity)
            }
            Button { path.append(.plans) } label: {
                Label("Recurring plans", systemImage: "repeat").frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.bordered)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func holdings(_ summary: PortfolioSummary) -> some View {
        // Positions with zero shares stay listed while they carry a warning.
        let flagged = store.holdings.filter { $0.quantity <= 0 }
        return PortfolioCard("Holdings") {
            if summary.holdings.isEmpty, flagged.isEmpty {
                Text("No open positions. Sold positions still count towards the realized gain.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(summary.holdings) { holding in
                if holding.id != summary.holdings.first?.id { Divider() }
                PortfolioHoldingRow(holding: holding, quote: store.quotes[holding.symbol], home: summary.currency) {
                    menu(holding.symbol) { editingPosition = holding }
                }
            }
            ForEach(flagged) { holding in
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(holding.symbol).font(.headline)
                        Text(holding.hasInconsistency ? "No shares left, but the history needs review"
                                                      : "No shares left; includes estimates")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    menu(holding.symbol, edit: nil)
                }
            }
        }
    }

    private func menu(_ symbol: String, edit: (() -> Void)?) -> some View {
        Menu {
            Button("Add transaction", systemImage: "plus") { editor = LedgerEditorRequest(symbol: symbol) }
            if let edit { Button("Edit position", systemImage: "pencil", action: edit) }
            Button("Transactions", systemImage: "list.bullet") { path.append(.transactions(symbol: symbol)) }
            Button("Close position", systemImage: "xmark.circle", role: .destructive) { closing = symbol }
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: 32, height: 32)
                .contentShape(.rect)
        }
        .disabled(!store.isWritable)
        .accessibilityLabel("Actions for \(symbol)")
    }
}

/// A titled block of the portfolio screen.
struct PortfolioCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.fill.tertiary, in: .rect(cornerRadius: 16))
    }
}

private struct PortfolioSummaryCard: View {
    let summary: PortfolioSummary

    var body: some View {
        let currency = summary.currency
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Total value").font(.subheadline).foregroundStyle(.secondary)
                Text(PortfolioFormat.money(summary.marketValue, currency))
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                Text("Today \(PortfolioFormat.money(summary.dailyChange, currency, signed: true)) (\(PortfolioFormat.percent(summary.dailyChangePercent)))")
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.trend(summary.dailyChange?.ledgerDouble))
            }
            .accessibilityElement(children: .combine)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) {
                metric("Total return", PortfolioFormat.money(summary.totalReturn, currency, signed: true),
                       detail: summary.totalReturnPercent.map(PortfolioFormat.percent), trend: summary.totalReturn)
                metric("Invested", PortfolioFormat.money(summary.invested, currency))
                metric("Unrealized", PortfolioFormat.money(summary.unrealizedGain, currency, signed: true), trend: summary.unrealizedGain)
                metric("Realized", PortfolioFormat.money(summary.realizedGain, currency, signed: true), trend: summary.realizedGain)
                metric("Dividends", PortfolioFormat.money(summary.dividends, currency))
                metric("Fees", PortfolioFormat.money(summary.fees, currency))
                metric("Net contributions", PortfolioFormat.money(summary.netContributions, currency))
            }
            ForEach(notes, id: \.self) { note in
                Label(note, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.fill.tertiary, in: .rect(cornerRadius: 16))
    }

    private var notes: [String] {
        var notes: [String] = []
        if !summary.missingPrices.isEmpty {
            notes.append("No price for \(summary.missingPrices.joined(separator: ", ")), so the totals leave it out.")
        }
        if !summary.missingFx.isEmpty {
            notes.append("No exchange rate into \(summary.currency) for \(summary.missingFx.joined(separator: ", ")).")
        }
        if summary.missingPrices.isEmpty, !summary.dailyChangeComplete, !summary.holdings.isEmpty {
            notes.append("Today's change is missing for some holdings.")
        }
        if summary.containsEstimates { notes.append("Includes estimated recurring purchases.") }
        if summary.hasInconsistencies { notes.append("Some transactions don't add up; check the positions marked for review.") }
        return notes
    }

    private func metric(_ title: String, _ value: String, detail: String? = nil, trend: Decimal?? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(trend.map { Color.trend($0?.ledgerDouble) } ?? .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let detail {
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PortfolioHoldingRow<Actions: View>: View {
    let holding: PortfolioHolding
    let quote: Quote?
    let home: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Button { AppStore.shared.open(holding.symbol) } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(holding.symbol).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                        Text("\(PortfolioFormat.quantity(holding.quantity)) × \(PortfolioFormat.price(holding.price, holding.priceCurrency))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("Avg \(PortfolioFormat.price(holding.averageCost, holding.currency))\(share)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                        if holding.hasInconsistency {
                            Text("Needs review").font(.caption2).foregroundStyle(.orange)
                        } else if holding.containsEstimates {
                            Text("Includes estimates").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    if let quote, quote.points.count > 1 {
                        Sparkline(points: quote.points, baseline: quote.previousClose, color: .trend(quote.change))
                            .frame(minWidth: 30, idealWidth: 56, maxWidth: 56, minHeight: 28, maxHeight: 28)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(PortfolioFormat.money(holding.marketValue, home))
                            .font(.body.weight(.medium).monospacedDigit())
                            .lineLimit(1)
                        Text("Today \(PortfolioFormat.money(holding.dayChange, home, signed: true))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.trend(holding.dayChange?.ledgerDouble))
                            .lineLimit(1)
                        Text("\(PortfolioFormat.money(holding.unrealized, home, signed: true)) (\(PortfolioFormat.percent(holding.unrealizedPercent)))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.trend(holding.unrealized?.ledgerDouble))
                            .lineLimit(1)
                    }
                    .minimumScaleFactor(0.8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the stock's page")
            actions
        }
    }

    private var share: String {
        guard let percent = holding.allocationPercent else { return "" }
        return " · \(percent.formatted(.number.precision(.fractionLength(1))))% of portfolio"
    }
}

private enum PortfolioPalette {
    static let colors: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo, .yellow, .red, .mint, .cyan, .brown]

    static func color(_ slice: PortfolioAllocationSlice) -> Color {
        switch slice.key {
        case PortfolioAnalytics.otherKey: .gray
        case PortfolioAnalytics.unknownKey: .gray.opacity(0.5)
        default: colors[slice.colorIndex % colors.count]
        }
    }

    static func label(_ slice: PortfolioAllocationSlice) -> String {
        switch slice.key {
        case PortfolioAnalytics.otherKey: "Other (\(slice.symbols.joined(separator: ", ")))"
        case PortfolioAnalytics.unknownKey: "Unknown (\(slice.symbols.joined(separator: ", ")))"
        default: slice.key
        }
    }
}

private struct PortfolioAllocationCard: View {
    let summary: PortfolioSummary
    @State private var dimension = PortfolioAllocationDimension.asset
    @State private var width: CGFloat = 0

    var body: some View {
        let allocation = PortfolioAnalytics.allocation(summary.holdings, by: dimension)
        PortfolioCard("Allocation") {
            Picker("Group by", selection: $dimension) {
                ForEach(PortfolioAllocationDimension.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if allocation.slices.isEmpty {
                Text("Nothing to show until a holding has a price.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                // Donut beside its legend when the card is wide enough, above it otherwise.
                let layout = width >= 360 ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 12))
                layout {
                    donut(allocation)
                    legend(allocation)
                }
            }
            if !allocation.missingSymbols.isEmpty {
                Text("Not in the chart (no price): \(allocation.missingSymbols.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func donut(_ allocation: PortfolioAllocation) -> some View {
        Chart(allocation.slices) { slice in
            SectorMark(angle: .value("Value", slice.value.ledgerDouble), innerRadius: .ratio(0.62), angularInset: 1.5)
                .cornerRadius(3)
                .foregroundStyle(PortfolioPalette.color(slice))
        }
        .chartLegend(.hidden)
        .chartBackground { _ in
            VStack(spacing: 0) {
                Text("Value").font(.caption2).foregroundStyle(.secondary)
                Text(PortfolioFormat.money(allocation.total, summary.currency))
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(maxWidth: 96)
        }
        .frame(width: 170, height: 170)
        .accessibilityLabel("Allocation by \(dimension.rawValue.lowercased())")
    }

    private func legend(_ allocation: PortfolioAllocation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(allocation.slices) { slice in
                HStack(spacing: 8) {
                    Circle().fill(PortfolioPalette.color(slice)).frame(width: 10, height: 10)
                    Text(PortfolioPalette.label(slice)).font(.subheadline).lineLimit(2)
                    Spacer(minLength: 4)
                    Text("\(slice.percent.formatted(.number.precision(.fractionLength(1))))%")
                        .font(.subheadline.monospacedDigit())
                    Text(PortfolioFormat.money(slice.value, summary.currency))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct PortfolioPerformanceCard: View {
    @State private var store = LedgerStore.shared
    @State private var range = ChartRange.month
    @State private var history: PortfolioHistory?
    private static let ranges: [ChartRange] = [.month, .halfYear, .year]

    var body: some View {
        PortfolioCard("Performance") {
            Picker("Range", selection: $range) {
                ForEach(Self.ranges) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if let history {
                let priced = history.points.filter { $0.marketValue != nil }
                if priced.count < 2 {
                    Text("Not enough price history to draw the chart.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    chart(history.points)
                    HStack(spacing: 14) {
                        key(.accentColor, "Value", priced.last?.marketValue)
                        key(.secondary, "Net contributions", history.points.last?.contributions)
                    }
                    if history.partial {
                        Text("Some days are missing a price or exchange rate and are left out.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
            Text("Value of the holdings on each day against the money put in. Past days use today's exchange rates.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .task(id: "\(range.rawValue)|\(store.transactions.count)|\(store.homeCurrency)|\(store.fx.count)") {
            history = await store.history(range)
        }
    }

    private func chart(_ points: [PortfolioHistoryPoint]) -> some View {
        Chart {
            ForEach(points) { point in
                LineMark(x: .value("Day", point.day.date(in: .gmt)), y: .value("Amount", point.contributions.ledgerDouble),
                         series: .value("Series", "Net contributions"))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            ForEach(points.filter { $0.marketValue != nil }) { point in
                LineMark(x: .value("Day", point.day.date(in: .gmt)), y: .value("Amount", point.marketValue?.ledgerDouble ?? 0),
                         series: .value("Series", "Value"))
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let amount = value.as(Double.self) { Text(Format.compact(amount)) }
                }
            }
        }
        .frame(height: 170)
    }

    private func key(_ color: Color, _ label: String, _ value: Decimal?) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text("\(label) \(PortfolioFormat.money(value, store.homeCurrency))")
                .font(.caption.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

private struct PortfolioActivityCard: View {
    @State private var store = LedgerStore.shared
    let showAll: () -> Void

    var body: some View {
        let recent = store.transactions.filter { $0.type != .correction }
            .sorted { $0.tradeTime > $1.tradeTime }
            .prefix(5)
        PortfolioCard("Recent activity") {
            ForEach(recent) { transaction in
                LedgerTransactionRow(transaction: transaction, reversed: store.isReversed(transaction.id))
            }
            Button("All transactions", action: showAll)
                .font(.subheadline)
        }
    }
}

/// Sets the shares and average cost of a position directly, as a position adjustment.
private struct PortfolioPositionSheet: View {
    let holding: PortfolioHolding
    @Environment(\.dismiss) private var dismiss
    @State private var shares = ""
    @State private var cost = ""
    @State private var error: String?

    var body: some View {
        let currency = holding.currency.isEmpty ? holding.priceCurrency : holding.currency
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Shares") {
                        TextField("0", text: $shares).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Average cost (\(currency))") {
                        TextField("0", text: $cost).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                } footer: {
                    Text("Use this when the position no longer matches your broker. It records an adjustment after the existing transactions; nothing earlier is changed.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Edit \(holding.symbol)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
            .onAppear {
                shares = PortfolioFormat.field(holding.quantity)
                cost = PortfolioFormat.field(holding.averageCost)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard let quantity = PortfolioFormat.parse(shares), quantity > 0,
              let average = PortfolioFormat.parse(cost), average >= 0 else {
            error = "Enter the shares you hold (more than zero) and their average cost."
            return
        }
        do {
            let currency = holding.currency.isEmpty ? holding.priceCurrency : holding.currency
            try LedgerStore.shared.adjustPosition(holding.symbol, to: LedgerHoldingInput(quantity: quantity, averageCost: average, quoteCurrency: currency))
            dismiss()
        } catch LedgerAdjustError.currencyMismatch {
            error = "This position is recorded in another currency."
        } catch {
            self.error = "The position could not be saved."
        }
    }
}
