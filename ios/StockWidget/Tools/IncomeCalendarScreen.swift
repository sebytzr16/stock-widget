import SwiftUI

/// Dividend income of the holdings: an estimate per year and month from the last twelve months
/// of payments, and a month calendar with reported dates, estimated dates and plan dates.
struct IncomeCalendarScreen: View {
    @State private var store = LedgerStore.shared
    @State private var histories: [String: IncomeDividendHistory] = [:]
    @State private var known: [IncomeKnownDates] = []
    @State private var loading = true
    @State private var monthOffset = 0

    private var shares: [String: Decimal] {
        Dictionary(store.holdings.filter { $0.quantity > 0 }.map { ($0.symbol, $0.quantity) }) { first, _ in first }
    }

    var body: some View {
        let shares = shares, home = store.homeCurrency, fx = store.fx
        let symbols = Array(shares.keys.sorted().prefix(ToolsMarketData.maxDividendSymbols))
        let today = ToolsDay.today()
        let month = ToolsDay.addingMonths(PlanDay(year: today.year, month: today.month, day: 1), monthOffset)
        let monthEnd = PlanDay(year: month.year, month: month.month, day: month.lengthOfMonth)
        ToolsPage { wide in
            if shares.isEmpty {
                ToolsNoHoldings(detail: "Add holdings to see their dividend dates and estimated income.")
            } else {
                let projection = IncomeCalendar.project(histories: histories, shares: shares, home: home, fx: fx, today: today)
                let entries = entries(shares: shares, home: home, fx: fx, from: month, through: monthEnd)
                ToolsColumns(wide: wide) {
                    income(projection, home)
                } right: {
                    ToolsCard {
                        monthHeader(month)
                        IncomeMonthGrid(month: month, today: today, entries: entries)
                    }
                    dates(entries)
                    ToolsNote("Estimated dates and amounts repeat past payments; they are not announced events. Reported dates come from Yahoo Finance and can change. Plan dates are the planned schedule.")
                }
            }
        }
        .navigationTitle("Income calendar")
        .task { await store.refresh() }
        .task(id: symbols) {
            loading = !symbols.isEmpty
            async let loadedHistories = ToolsMarketData.dividendHistories(symbols)
            async let loadedDates = ToolsMarketData.knownDates(symbols)
            let (newHistories, newDates) = await (loadedHistories, loadedDates)
            guard !Task.isCancelled else { return }
            histories = newHistories
            known = newDates
            loading = false
        }
    }

    /// Everything on the calendar between two days, plan dates included.
    private func entries(shares: [String: Decimal], home: String, fx: [String: Decimal],
                         from: PlanDay, through: PlanDay) -> [IncomeCalendarEntry] {
        let estimates = IncomeCalendar.upcoming(histories: histories, shares: shares, home: home, fx: fx, from: from, months: 1)
        var entries = IncomeCalendar.entries(estimates: estimates, known: known, histories: histories, shares: shares,
                                             home: home, fx: fx, from: from, through: through)
        for plan in store.plans {
            for occurrence in PlanSchedule.occurrences(plan, from: from, through: through) {
                let day = PlanDay(occurrence.expectedAt, in: plan.zone)
                guard day >= from, day <= through else { continue }
                entries.append(IncomeCalendarEntry(kind: .plan, symbol: plan.symbol, date: day,
                                                   amount: plan.amountCash?.ledgerRounded(2), currency: plan.fundingCurrency))
            }
        }
        return entries.sorted { ($0.date, $0.kind.rawValue, $0.symbol) < ($1.date, $1.kind.rawValue, $1.symbol) }
    }

    private func income(_ projection: IncomeProjection, _ home: String) -> some View {
        ToolsCard("Estimated income") {
            HStack(alignment: .top) {
                ToolsStat(label: "Per year", value: PortfolioFormat.money(projection.annualTotal, home))
                ToolsStat(label: "Per month", value: PortfolioFormat.money(projection.monthlyTotal, home))
            }
            ToolsNote("Estimate, based on dividends paid in the last 12 months, in \(home) at today's exchange rate.")
            if loading {
                ProgressView("Loading dividends")
            } else {
                if !projection.missingFx.isEmpty {
                    ToolsNote("No exchange rate for \(projection.missingFx.joined(separator: ", ")), so those holdings are not in the total.")
                }
                if !projection.missingHistory.isEmpty {
                    ToolsNote("Dividend data could not be loaded for \(projection.missingHistory.joined(separator: ", ")), so those holdings are not in the total.")
                }
                if projection.lines.isEmpty, projection.missingHistory.isEmpty {
                    ToolsNote("None of your holdings paid a dividend in the last 12 months.")
                }
            }
            ForEach(projection.lines) { line in
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(line.symbol).font(.subheadline.weight(.semibold))
                        Text("\(line.samples) \(line.samples == 1 ? "payment" : "payments") · \(PortfolioFormat.quantity(line.shares)) shares · \(PortfolioFormat.price(line.perShareTrailing, line.currency)) a share")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(PortfolioFormat.money(line.annual, home)).font(.subheadline.monospacedDigit())
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func monthHeader(_ month: PlanDay) -> some View {
        HStack {
            Button("Previous month", systemImage: "chevron.left") { monthOffset -= 1 }
            Spacer()
            Text(month.date(hour: 12, in: .current).formatted(.dateTime.month(.wide).year()))
                .font(.headline)
            Spacer()
            Button("Next month", systemImage: "chevron.right") { monthOffset += 1 }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }

    private func dates(_ entries: [IncomeCalendarEntry]) -> some View {
        ToolsCard("Dates") {
            if entries.isEmpty {
                ToolsNote(loading ? "Loading dates" : "No dividend, earnings or plan dates this month.")
            }
            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                if index > 0 { Divider() }
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 7))
                        .foregroundStyle(entry.kind.incomeColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(entry.symbol) · \(ToolsFormat.day(entry.date))").font(.subheadline.weight(.semibold))
                        Text(entry.kind.incomeLabel).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if entry.amount != nil {
                        Text(PortfolioFormat.money(entry.amount, entry.currency)).font(.subheadline.monospacedDigit())
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private extension IncomeCalendarEntry.Kind {
    var incomeLabel: String {
        switch self {
        case .estimatedDividend: "Estimated dividend, repeated from last year"
        case .exDividend: "Ex-dividend date; the amount is an estimate"
        case .payment: "Dividend payment date"
        case .earnings: "Earnings report"
        case .plan: "Recurring plan, provisional"
        }
    }

    /// 0 dividend, 1 earnings, 2 plan.
    var incomeDot: Int {
        switch self {
        case .estimatedDividend, .exDividend, .payment: 0
        case .earnings: 1
        case .plan: 2
        }
    }

    var incomeColor: Color {
        switch self {
        case .estimatedDividend: .green.opacity(0.5)
        case .exDividend, .payment: .green
        case .earnings: .orange
        case .plan: .purple
        }
    }
}

/// The days of one month in weeks, with a dot for each kind of date on a day.
private struct IncomeMonthGrid: View {
    let month: PlanDay
    let today: PlanDay
    let entries: [IncomeCalendarEntry]

    var body: some View {
        let calendar = Calendar.current
        let cells = IncomeCalendar.monthGrid(year: month.year, month: month.month, firstWeekday: calendar.firstWeekday)
        let names = calendar.veryShortStandaloneWeekdaySymbols
        // One dot per kind of date on a day: dividend, earnings, plan.
        let dots = Dictionary(grouping: entries, by: \.date.day).mapValues { dayEntries in
            Set(dayEntries.map(\.kind.incomeDot)).sorted().map { [Color.green, .orange, .purple][$0] }
        }
        VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(0..<7, id: \.self) { index in
                    Text(names[(index + calendar.firstWeekday - 1) % 7])
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    cell(day, dots[day?.day ?? 0] ?? [])
                }
            }
            HStack(spacing: 12) {
                legend("Dividend", .green)
                legend("Earnings", .orange)
                legend("Plan", .purple)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func cell(_ day: PlanDay?, _ dots: [Color]) -> some View {
        if let day {
            VStack(spacing: 3) {
                Text("\(day.day)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(day == today ? Color.accentColor : .primary)
                HStack(spacing: 2) {
                    ForEach(Array(dots.enumerated()), id: \.offset) { _, color in
                        Circle().fill(color).frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(day == today ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.fill.quaternary), in: .rect(cornerRadius: 8))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ToolsFormat.day(day) + (dots.isEmpty ? "" : ", has dates"))
        } else {
            Color.clear.frame(minHeight: 36)
        }
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title)
        }
    }
}
