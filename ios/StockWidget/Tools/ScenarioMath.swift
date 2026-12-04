import Foundation

/// A hypothetical investment plan. Money is a Double because it only feeds a chart and is
/// rounded to cents before it is shown; it is not a ledger amount.
struct ScenarioInput: Hashable {
    var startBalance = 10_000.0
    var monthlyContribution = 200.0
    var years = 20
    var annualGrowthPercent = 5.0
    var dividendYieldPercent = 2.0
    var reinvestDividends = true
    var annualInflationPercent = 2.0
}

/// One month of a projection. Month 0 is the start; `contributed` is cumulative.
struct ScenarioPoint: Hashable {
    var month: Int
    var nominal: Double
    var real: Double
    var contributed: Double
}

struct ScenarioResult {
    var input: ScenarioInput
    var points: [ScenarioPoint]
    var finalNominal: Double
    var finalReal: Double
    /// The start balance plus every contribution.
    var totalContributions: Double
    /// Dividends over the whole period, whether paid out or reinvested.
    var totalDividends: Double
    /// Price growth only: what is left after contributions and dividends are taken out.
    var totalGrowth: Double
}

/// Projects a plan month by month. Annual rates become monthly ones as (1 + r)^(1/12) - 1, so
/// twelve months match the annual figure exactly. Contributions arrive at the end of each
/// month. Reinvested dividends grow with the price; otherwise they pile up as cash.
enum ScenarioProjection {
    static let maxYears = 60
    static let maxMonthly = 1_000_000_000.0
    static let maxBalance = 1_000_000_000_000.0
    static let maxPercent = 100.0
    static let minPercent = -50.0

    /// The plan with every value pulled into a sane range.
    static func normalize(_ input: ScenarioInput) -> ScenarioInput {
        ScenarioInput(
            startBalance: clamp(input.startBalance, 0, maxBalance),
            monthlyContribution: clamp(input.monthlyContribution, 0, maxMonthly),
            years: min(max(input.years, 0), maxYears),
            annualGrowthPercent: clamp(input.annualGrowthPercent, minPercent, maxPercent),
            dividendYieldPercent: clamp(input.dividendYieldPercent, 0, maxPercent),
            reinvestDividends: input.reinvestDividends,
            annualInflationPercent: clamp(input.annualInflationPercent, 0, maxPercent))
    }

    static func run(_ input: ScenarioInput) -> ScenarioResult {
        let plan = normalize(input)
        let monthlyGrowth = monthlyRate(plan.annualGrowthPercent / 100)
        let monthlyDividend = monthlyRate(plan.dividendYieldPercent / 100)
        let monthlyInflation = monthlyRate(plan.annualInflationPercent / 100)

        var balance = plan.startBalance, cash = 0.0, dividends = 0.0, contributed = plan.startBalance
        var points = [ScenarioPoint(month: 0, nominal: cents(balance), real: cents(balance), contributed: cents(contributed))]
        for month in stride(from: 1, through: plan.years * 12, by: 1) {
            let dividendNow = balance * monthlyDividend
            dividends += dividendNow
            if plan.reinvestDividends {
                balance = (balance + dividendNow) * (1 + monthlyGrowth)
            } else {
                balance *= 1 + monthlyGrowth
                cash += dividendNow
            }
            balance += plan.monthlyContribution
            contributed += plan.monthlyContribution
            let total = balance + cash
            points.append(ScenarioPoint(month: month, nominal: cents(total),
                                        real: cents(total / pow(1 + monthlyInflation, Double(month))),
                                        contributed: cents(contributed)))
        }
        let finalNominal = cents(balance + cash)
        return ScenarioResult(
            input: plan, points: points, finalNominal: finalNominal, finalReal: points[points.count - 1].real,
            totalContributions: cents(contributed), totalDividends: cents(dividends),
            // Dividends are already counted, so they must not be counted again as growth.
            totalGrowth: cents(finalNominal - contributed - dividends))
    }

    /// Rounded half-up to cents.
    static func cents(_ value: Double) -> Double {
        guard value.isFinite, let exact = Decimal(string: "\(value)") else { return 0 }
        return exact.ledgerRounded(2).ledgerDouble
    }

    private static func monthlyRate(_ annual: Double) -> Double {
        annual <= -1 ? 0 : pow(1 + annual, 1.0 / 12.0) - 1
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        value.isFinite ? min(max(value, low), high) : low
    }
}

// MARK: Price move

/// A holding's market value in the home currency.
struct ScenarioShockPosition: Hashable {
    var symbol: String
    var value: Decimal
}

struct ScenarioShockRow: Identifiable, Hashable {
    var symbol: String
    var before: Decimal
    var after: Decimal
    var id: String { symbol }
    var change: Decimal { after - before }
}

struct ScenarioShockResult: Hashable {
    var rows: [ScenarioShockRow]
    var before: Decimal
    var after: Decimal
    var change: Decimal { after - before }
    var changePercent: Decimal? { before > 0 ? change / before * 100 : nil }
}

/// What the holdings would be worth after a price move.
enum ScenarioShock {
    /// Moves the price of every position, or only of `symbol`, by `percent`. A price cannot
    /// fall by more than 100%.
    static func apply(_ positions: [ScenarioShockPosition], percent: Decimal, only symbol: String? = nil) -> ScenarioShockResult {
        let factor = 1 + max(percent, -100) / 100
        let rows = positions.map { position in
            let moved = symbol == nil || symbol == position.symbol
            return ScenarioShockRow(symbol: position.symbol, before: position.value,
                                    after: moved ? position.value * factor : position.value)
        }
        return ScenarioShockResult(rows: rows, before: rows.reduce(Decimal(0)) { $0 + $1.before },
                                   after: rows.reduce(Decimal(0)) { $0 + $1.after })
    }
}
