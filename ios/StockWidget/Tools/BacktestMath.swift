import Foundation

enum BacktestCadence: String, CaseIterable, Identifiable {
    case weekly = "Weekly", monthly = "Monthly"
    var id: String { rawValue }
}

struct BacktestInput {
    var amount: Decimal
    var cadence: BacktestCadence
    var startDate: PlanDay
    /// Historical closes, in any order.
    var series: [PricePoint]
    /// True when the closes already include dividends.
    var dividendAdjusted = false
}

/// One scheduled contribution, filled at the next available close on or after its date.
struct BacktestPurchase: Hashable {
    var scheduled: PlanDay
    var traded: PlanDay
    var price: Decimal
    var shares: Decimal
}

struct BacktestResult {
    var purchases: [BacktestPurchase] = []
    var invested: Decimal = 0
    var shares: Decimal = 0
    var lastDate: PlanDay?
    var lastPrice: Decimal?
    var value: Decimal?
    var gain: Decimal?
    var returnPercent: Double?
    var dividendAdjusted = false

    /// True when the series has no close for the first scheduled purchase.
    var isEmpty: Bool { purchases.isEmpty }
}

/// What buying a fixed amount every week or month would have done. A purchase on a day without
/// a close is filled at the next close. Money is rounded to cents; the return is
/// (value - invested) / invested and leaves dividends out unless the series is adjusted.
enum BacktestDca {
    private static let maxPurchases = 2_000

    static func run(_ input: BacktestInput) -> BacktestResult {
        let amount = max(input.amount, 0).ledgerRounded(2)
        let closes: [(day: PlanDay, price: Decimal)] = input.series
            .filter { $0.close.isFinite && $0.close > 0 }
            .sorted { $0.time < $1.time }
            .compactMap { point in Decimal(ledgerPrice: point.close).map { (ToolsDay.utc(point.time), $0) } }
        var result = BacktestResult(dividendAdjusted: input.dividendAdjusted)
        guard let last = closes.last, amount > 0 else { return result }
        result.lastDate = last.day
        result.lastPrice = last.price

        var index = 0
        while result.purchases.count < maxPurchases {
            let scheduled = scheduleAt(input.startDate, input.cadence, index)
            if scheduled > last.day { break }
            index += 1
            guard let fill = closes.first(where: { $0.day >= scheduled }) else { break }
            result.purchases.append(BacktestPurchase(scheduled: scheduled, traded: fill.day, price: fill.price,
                                                     shares: amount / fill.price))
        }
        // A series that ends before the first purchase is no data, not a zero result.
        guard !result.purchases.isEmpty else { return result }

        result.invested = (amount * Decimal(result.purchases.count)).ledgerRounded(2)
        result.shares = result.purchases.reduce(Decimal(0)) { $0 + $1.shares }
        let value = (result.shares * last.price).ledgerRounded(2)
        result.value = value
        result.gain = value - result.invested
        if result.invested > 0 {
            result.returnPercent = (value - result.invested).ledgerDouble / result.invested.ledgerDouble * 100
        }
        return result
    }

    /// The symbols priced in the home currency. The amount is divided by the quoted price, so
    /// another currency (or pence instead of pounds) would give wrong shares and a wrong value.
    static func sameCurrencySymbols(_ symbols: [String], currencyOf: [String: String], home: String) -> [String] {
        var seen = Set<String>()
        return symbols.filter { symbol in
            guard seen.insert(symbol).inserted, let currency = currencyOf[symbol], !currency.isEmpty else { return false }
            let unit = LedgerCurrency.unit(currency)
            return unit.factor == 1 && unit.major == home.uppercased()
        }
    }

    static func scheduleAt(_ start: PlanDay, _ cadence: BacktestCadence, _ index: Int) -> PlanDay {
        switch cadence {
        case .weekly: start.adding(index * 7)
        case .monthly: ToolsDay.addingMonths(start, index)
        }
    }
}
