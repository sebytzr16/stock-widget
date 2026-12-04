import Foundation

/// A cash dividend per share at its ex-dividend date, in the currency Yahoo quotes the stock in.
struct IncomeDividendEvent: Hashable {
    var time: Date
    var amountPerShare: Decimal
    var day: PlanDay { ToolsDay.utc(time) }
}

struct IncomeDividendHistory: Hashable {
    var symbol: String
    /// Yahoo's quote currency; "GBp" dividends are converted to pounds.
    var currency: String
    var dividends: [IncomeDividendEvent]
}

/// One holding's estimated income, in the home currency when the exchange rate is known.
struct IncomeLine: Identifiable, Hashable {
    var symbol: String
    var shares: Decimal
    var currency: String
    /// Dividends per share over the last twelve months, in the major currency.
    var perShareTrailing: Decimal
    var annual: Decimal?
    var monthly: Decimal?
    var samples: Int
    var id: String { symbol }
}

struct IncomeProjection: Hashable {
    var homeCurrency: String
    var lines: [IncomeLine] = []
    var annualTotal: Decimal?
    var monthlyTotal: Decimal?
    /// Currencies without an exchange rate; their income is not in the totals.
    var missingFx: [String] = []
    /// Holdings whose dividend history could not be loaded; their income is not in the totals.
    var missingHistory: [String] = []
    var complete: Bool { missingFx.isEmpty && missingHistory.isEmpty }
}

/// A projected dividend on the calendar; always an estimate.
struct IncomeUpcomingDividend: Hashable {
    var symbol: String
    var date: PlanDay
    var perShare: Decimal
    var shares: Decimal
    var amount: Decimal?
    var currency: String
}

/// Dates Yahoo reports for a holding, as opposed to dates estimated from past payments.
struct IncomeKnownDates: Hashable {
    var symbol: String
    var exDate: PlanDay?
    var payDate: PlanDay?
    var earningsDate: PlanDay?
}

struct IncomeCalendarEntry: Identifiable, Hashable {
    enum Kind: Int {
        /// Repeated from last year's payments.
        case estimatedDividend
        /// The ex-dividend date Yahoo reports.
        case exDividend
        case payment, earnings, plan
    }

    var kind: Kind
    var symbol: String
    var date: PlanDay
    var amount: Decimal?
    var currency: String
    var id: String { "\(kind.rawValue)-\(symbol)-\(date.iso)-\(amount?.ledgerText ?? "")" }
}

/// Estimated dividend income and calendar dates from the last twelve months of dividends.
/// The past pattern is repeated, not predicted, with today's share count and exchange rate.
enum IncomeCalendar {
    static func project(histories: [String: IncomeDividendHistory], shares: [String: Decimal], home: String,
                        fx: [String: Decimal], today: PlanDay) -> IncomeProjection {
        var projection = IncomeProjection(homeCurrency: home)
        var annualTotal: Decimal = 0
        let yearAgo = ToolsDay.addingYears(today, -1)
        for (symbol, held) in shares.sorted(by: { $0.key < $1.key }) where held > 0 {
            guard let history = histories[symbol] else {
                // A failed request must not silently shrink the total.
                projection.missingHistory.append(symbol)
                continue
            }
            let unit = LedgerCurrency.unit(history.currency)
            let trailing = history.dividends.filter { $0.day <= today && $0.day > yearAgo }
            if trailing.isEmpty { continue }
            let perShare = trailing.reduce(Decimal(0)) { $0 + $1.amountPerShare * unit.factor }.ledgerRounded(6)
            let annual = PortfolioAnalytics.rate(fx, from: unit.major, to: home).map { (perShare * held * $0).ledgerRounded(2) }
            if let annual {
                annualTotal += annual
            } else if !projection.missingFx.contains(unit.major) {
                projection.missingFx.append(unit.major)
            }
            projection.lines.append(IncomeLine(symbol: symbol, shares: held, currency: unit.major, perShareTrailing: perShare,
                                               annual: annual, monthly: annual.map { ($0 / 12).ledgerRounded(2) },
                                               samples: trailing.count))
        }
        projection.lines.sort { ($0.annual ?? 0, $1.symbol) > ($1.annual ?? 0, $0.symbol) }
        // With no known amount at all the total is unknown, not zero.
        if projection.lines.contains(where: { $0.annual != nil }) {
            projection.annualTotal = annualTotal.ledgerRounded(2)
            projection.monthlyTotal = (annualTotal / 12).ledgerRounded(2)
        }
        return projection
    }

    /// Repeats each symbol's dividend months over the next `months` months: the average amount
    /// per share of the same month a year earlier, on the latest day of the month it paid on.
    /// A month without a dividend in the year before `from` gets none.
    static func upcoming(histories: [String: IncomeDividendHistory], shares: [String: Decimal], home: String,
                         fx: [String: Decimal], from: PlanDay, months: Int = 12) -> [IncomeUpcomingDividend] {
        let windowEnd = ToolsDay.addingMonths(from, months).adding(-1)
        let yearAgo = ToolsDay.addingYears(from, -1)
        var out: [IncomeUpcomingDividend] = []
        for (symbol, held) in shares where held > 0 {
            guard let history = histories[symbol] else { continue }
            let unit = LedgerCurrency.unit(history.currency)
            let rate = PortfolioAnalytics.rate(fx, from: unit.major, to: home)
            let trailing = history.dividends.filter { $0.day <= from && $0.day > yearAgo }
            for (month, events) in Dictionary(grouping: trailing, by: \.day.month) {
                let sum = events.reduce(Decimal(0)) { $0 + $1.amountPerShare * unit.factor }
                let average = (sum / Decimal(events.count)).ledgerRounded(6)
                let day = events.map(\.day.day).max() ?? 1
                var date = ToolsDay.clamped(year: from.year, month: month, day: day)
                while date < from { date = ToolsDay.clamped(year: date.year + 1, month: month, day: day) }
                if date > windowEnd { continue }
                out.append(IncomeUpcomingDividend(symbol: symbol, date: date, perShare: average, shares: held,
                                                  amount: rate.map { (average * held * $0).ledgerRounded(2) }, currency: home))
            }
        }
        return out.sorted { ($0.date, $0.symbol) < ($1.date, $1.symbol) }
    }

    /// The dividend dates of a window: Yahoo's reported ex-dividend, payment and earnings dates,
    /// plus the estimates. A reported ex-dividend date replaces the same symbol's estimate in
    /// that month and takes its amount, or the latest dividend paid when there was no estimate.
    static func entries(estimates: [IncomeUpcomingDividend], known: [IncomeKnownDates],
                        histories: [String: IncomeDividendHistory], shares: [String: Decimal], home: String,
                        fx: [String: Decimal], from: PlanDay, through: PlanDay) -> [IncomeCalendarEntry] {
        func inWindow(_ day: PlanDay?) -> PlanDay? { day.flatMap { $0 >= from && $0 <= through ? $0 : nil } }
        var remaining = estimates.filter { $0.date >= from && $0.date <= through }
        var out: [IncomeCalendarEntry] = []
        for dates in known {
            if let exDate = inWindow(dates.exDate) {
                let sameMonth = { (e: IncomeUpcomingDividend) in
                    e.symbol == dates.symbol && e.date.year == exDate.year && e.date.month == exDate.month
                }
                var amount = remaining.first(where: sameMonth)?.amount
                remaining.removeAll(where: sameMonth)
                if amount == nil, let history = histories[dates.symbol], let held = shares[dates.symbol], held > 0,
                   let latest = history.dividends.max(by: { $0.time < $1.time }) {
                    let unit = LedgerCurrency.unit(history.currency)
                    amount = PortfolioAnalytics.rate(fx, from: unit.major, to: home)
                        .map { (latest.amountPerShare * unit.factor * held * $0).ledgerRounded(2) }
                }
                out.append(IncomeCalendarEntry(kind: .exDividend, symbol: dates.symbol, date: exDate, amount: amount, currency: home))
            }
            if let payDate = inWindow(dates.payDate) {
                out.append(IncomeCalendarEntry(kind: .payment, symbol: dates.symbol, date: payDate, amount: nil, currency: home))
            }
            if let earnings = inWindow(dates.earningsDate) {
                out.append(IncomeCalendarEntry(kind: .earnings, symbol: dates.symbol, date: earnings, amount: nil, currency: home))
            }
        }
        out += remaining.map {
            IncomeCalendarEntry(kind: .estimatedDividend, symbol: $0.symbol, date: $0.date, amount: $0.amount, currency: $0.currency)
        }
        return out.sorted { ($0.date, $0.kind.rawValue, $0.symbol) < ($1.date, $1.kind.rawValue, $1.symbol) }
    }

    /// The days of a month as whole weeks; nil cells fall outside the month.
    /// `firstWeekday` is 1 for Sunday, 2 for Monday, as in `Calendar`.
    static func monthGrid(year: Int, month: Int, firstWeekday: Int = 1) -> [PlanDay?] {
        let first = PlanDay(year: year, month: month, day: 1)
        let leading = (ToolsDay.weekday(first) - (firstWeekday - 1) + 7) % 7
        var cells: [PlanDay?] = Array(repeating: nil, count: leading)
        cells += (1...first.lengthOfMonth).map { PlanDay(year: year, month: month, day: $0) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return cells
    }

    /// Reads the dividends out of a Yahoo chart response requested with `events=div`.
    static func history(symbol: String, chart json: [String: Any]) -> IncomeDividendHistory? {
        guard let result = ((json["chart"] as? [String: Any])?["result"] as? [[String: Any]])?.first else { return nil }
        let meta = result["meta"] as? [String: Any] ?? [:]
        let block = (result["events"] as? [String: Any])?["dividends"] as? [String: Any] ?? [:]
        let dividends = block.compactMap { key, value -> IncomeDividendEvent? in
            guard let event = value as? [String: Any],
                  let amount = Decimal(ledgerPrice: (event["amount"] as? NSNumber)?.doubleValue), amount > 0,
                  let seconds = (event["date"] as? NSNumber)?.doubleValue ?? Double(key) else { return nil }
            return IncomeDividendEvent(time: Date(timeIntervalSince1970: seconds), amountPerShare: amount)
        }
        return IncomeDividendHistory(symbol: symbol, currency: meta["currency"] as? String ?? "",
                                     dividends: dividends.sorted { $0.time < $1.time })
    }
}
