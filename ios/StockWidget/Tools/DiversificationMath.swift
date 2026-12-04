import Foundation

/// One holding as the diversification check sees it. `value` is in the home currency and nil
/// when the price or the exchange rate is missing.
struct DiversificationHolding {
    var symbol: String
    var value: Decimal?
    var currency: String
    var type: String
    var exchange: String
}

/// A share of the portfolio, 0...1.
struct DiversificationWeight: Identifiable, Hashable {
    var key: String
    var weight: Double
    var id: String { key }
}

enum DiversificationNote: Hashable {
    case topHolding(symbol: String, weight: Double)
    case topThree(weight: Double)
    case herfindahl(Double)
    /// One currency is almost the whole portfolio.
    case singleCurrency(currency: String, weight: Double)
}

/// Measurements of the mix; never a recommendation.
struct DiversificationReport {
    var homeCurrency: String
    /// Sum of the valued holdings, in the home currency.
    var total: Decimal
    var weights: [DiversificationWeight]
    var top1: Double
    var top3: Double
    /// Herfindahl-Hirschman index: the sum of the squared weights. 1 for a single holding,
    /// near 0 for a very even mix.
    var herfindahl: Double
    /// 1 / Herfindahl: how many equally sized holdings would be this concentrated.
    var effectiveHoldings: Double
    var byCurrency: [DiversificationWeight]
    var byType: [DiversificationWeight]
    var byExchange: [DiversificationWeight]
    var counted: Int
    /// Symbols left out because a price or exchange rate was missing.
    var missing: [String]
    var notes: [DiversificationNote]
}

/// Concentration and mix by value. A holding without a value is left out and listed as
/// missing, not counted as zero.
enum Diversification {
    static let unknown = "Unknown"
    private static let singleCurrencyThreshold = 0.9

    static func analyze(_ holdings: [DiversificationHolding], home: String) -> DiversificationReport? {
        let valued = holdings.compactMap { holding in holding.value.flatMap { $0 > 0 ? (holding, $0) : nil } }
        let missing = holdings.filter { $0.value == nil }.map(\.symbol).sorted()
        let total = valued.reduce(Decimal(0)) { $0 + $1.1 }
        guard !valued.isEmpty, total > 0 else { return nil }

        var byCurrency: [String: Double] = [:], byType: [String: Double] = [:], byExchange: [String: Double] = [:]
        var weights: [DiversificationWeight] = []
        for (holding, value) in valued {
            let weight = (value / total).ledgerDouble
            weights.append(DiversificationWeight(key: holding.symbol, weight: weight))
            let currency = LedgerCurrency.unit(holding.currency).major
            byCurrency[currency.isEmpty ? unknown : currency, default: 0] += weight
            byType[holding.type.isEmpty ? unknown : holding.type, default: 0] += weight
            byExchange[holding.exchange.isEmpty ? unknown : holding.exchange, default: 0] += weight
        }
        weights = sorted(weights)
        let top1 = weights[0].weight
        let top3 = weights.prefix(3).reduce(0) { $0 + $1.weight }
        let index = weights.reduce(0) { $0 + $1.weight * $1.weight }
        let currencies = sorted(byCurrency.map { DiversificationWeight(key: $0.key, weight: $0.value) })

        var notes: [DiversificationNote] = [
            .topHolding(symbol: weights[0].key, weight: top1), .topThree(weight: top3), .herfindahl(index),
        ]
        if let dominant = currencies.first, dominant.weight >= singleCurrencyThreshold {
            notes.append(.singleCurrency(currency: dominant.key, weight: dominant.weight))
        }
        return DiversificationReport(
            homeCurrency: home, total: total, weights: weights, top1: top1, top3: top3, herfindahl: index,
            effectiveHoldings: index > 0 ? 1 / index : 0, byCurrency: currencies,
            byType: sorted(byType.map { DiversificationWeight(key: $0.key, weight: $0.value) }),
            byExchange: sorted(byExchange.map { DiversificationWeight(key: $0.key, weight: $0.value) }),
            counted: valued.count, missing: missing, notes: notes)
    }

    /// Herfindahl index for raw weights that need not add up to 1.
    static func herfindahl(_ weights: [Double]) -> Double? {
        let usable = weights.filter { $0.isFinite && $0 > 0 }
        let total = usable.reduce(0, +)
        guard total > 0 else { return nil }
        return usable.reduce(0) { $0 + ($1 / total) * ($1 / total) }
    }

    private static func sorted(_ weights: [DiversificationWeight]) -> [DiversificationWeight] {
        weights.sorted { ($0.weight, $1.key) > ($1.weight, $0.key) }
    }
}
