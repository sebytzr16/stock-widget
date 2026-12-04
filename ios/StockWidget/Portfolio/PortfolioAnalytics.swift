import Foundation

/// One holding with every figure the portfolio screen shows. A figure is nil when it can't be
/// known (no price, no exchange rate); it never silently becomes zero.
struct PortfolioHolding: Identifiable, Hashable {
    var symbol: String
    var name: String
    /// Currency of the cost basis, in major units.
    var currency: String
    var quantity: Decimal
    var averageCost: Decimal
    /// Latest price in the quote's major unit (pence become pounds).
    var price: Decimal?
    var priceCurrency: String
    // The four below are in the home currency.
    var marketValue: Decimal?
    var costBasis: Decimal?
    var unrealized: Decimal?
    var dayChange: Decimal?
    var allocationPercent: Decimal?
    var containsEstimates: Bool
    var hasInconsistency: Bool
    var exchange: String
    var id: String { symbol }

    var unrealizedPercent: Decimal? {
        guard let unrealized, let costBasis, costBasis > 0 else { return nil }
        return unrealized / costBasis * 100
    }
}

/// Portfolio totals in the home currency. Partial sums are still shown, but flagged.
struct PortfolioSummary: Hashable {
    var currency: String
    var marketValue: Decimal?
    var dailyChange: Decimal?
    var invested: Decimal?
    var netContributions: Decimal
    var realizedGain: Decimal?
    var unrealizedGain: Decimal?
    var dividends: Decimal?
    var fees: Decimal?
    var holdings: [PortfolioHolding]
    var missingPrices: [String]
    var missingFx: [String]
    var containsEstimates: Bool
    var hasInconsistencies: Bool
    var dailyChangeComplete: Bool
    var contributionsComplete: Bool
    /// False when a realized gain, dividend or fee had no exchange rate.
    var flowsComplete: Bool

    var complete: Bool { missingPrices.isEmpty && missingFx.isEmpty && contributionsComplete && flowsComplete }

    /// Unrealized gain plus realized gain and dividends, minus standalone fees. Trade fees are
    /// already inside the cost basis and realized gain. While something is unknown this is the
    /// unrealized gain alone.
    var totalReturn: Decimal? {
        guard let unrealizedGain else { return nil }
        guard complete, let realizedGain, let dividends, let fees else { return unrealizedGain }
        return unrealizedGain + realizedGain + dividends - fees
    }

    var totalReturnPercent: Decimal? {
        guard let totalReturn, let invested, invested > 0 else { return nil }
        return totalReturn / invested * 100
    }

    /// Today's change relative to yesterday's value.
    var dailyChangePercent: Decimal? {
        guard let dailyChange, let marketValue, marketValue - dailyChange > 0 else { return nil }
        return dailyChange / (marketValue - dailyChange) * 100
    }
}

enum PortfolioAllocationDimension: String, CaseIterable, Identifiable {
    case asset = "Asset", currency = "Currency", exchange = "Exchange"
    var id: String { rawValue }
}

struct PortfolioAllocationSlice: Identifiable, Hashable {
    var key: String
    var value: Decimal
    var percent: Decimal
    var colorIndex: Int
    /// Symbols inside this slice.
    var symbols: [String]
    var id: String { key }
}

struct PortfolioAllocation: Hashable {
    var slices: [PortfolioAllocationSlice] = []
    /// Held, but without a price, so not in the chart.
    var missingSymbols: [String] = []
    var total: Decimal?
}

struct PortfolioHistoryPoint: Identifiable, Hashable {
    var day: PlanDay
    var marketValue: Decimal?
    var contributions: Decimal
    var id: Int { day.epochDay }
}

struct PortfolioHistory: Hashable {
    var points: [PortfolioHistoryPoint] = []
    /// True when a price or exchange rate was missing for at least one day.
    var partial = false
}

/// Portfolio maths. `fx` maps a major currency to its rate into the home currency.
enum PortfolioAnalytics {
    static let otherKey = "__other__"
    static let unknownKey = "__unknown__"
    static let colorCount = 12

    static func rate(_ fx: [String: Decimal], from: String, to home: String) -> Decimal? {
        if from == home { return 1 }
        guard !from.isEmpty, !home.isEmpty, let rate = fx[from], rate > 0 else { return nil }
        return rate
    }

    static func summary(positions: [String: LedgerPosition], transactions: [LedgerTransaction],
                        quotes: [String: Quote], fx: [String: Decimal], home: String) -> PortfolioSummary {
        var missingPrices: [String] = [], missingFx: [String] = []
        var marketValue: Decimal?, dailyChange: Decimal?, invested: Decimal?
        var unrealized: Decimal = 0, unrealizedComplete = true, dailyChangeComplete = true
        var realized: Decimal = 0, dividends: Decimal = 0, fees: Decimal = 0, flowsComplete = true
        var containsEstimates = false, hasInconsistencies = false
        var rows: [PortfolioHolding] = []

        for (symbol, position) in positions.sorted(by: { $0.key < $1.key }) {
            containsEstimates = containsEstimates || position.containsEstimates
            hasInconsistencies = hasInconsistencies || position.hasInconsistency
            // Realized gains, dividends and fees count for closed positions too.
            if position.realizedGain != 0 || position.dividends != 0 || position.standaloneFees != 0 {
                if let rate = rate(fx, from: position.currency, to: home) {
                    realized += position.realizedGain * rate
                    dividends += position.dividends * rate
                    fees += position.standaloneFees * rate
                } else {
                    flowsComplete = false
                    let label = position.currency.isEmpty ? "?" : position.currency
                    if !missingFx.contains(label) { missingFx.append(label) }
                }
            }
            guard position.quantity > 0 else { continue }

            let quote = quotes[symbol]
            let quoteUnit = LedgerCurrency.unit(quote?.currency ?? "")
            let costCurrency = position.currency.isEmpty ? quoteUnit.major : position.currency
            // The price and today's change are in the quote's currency; only the cost uses the
            // currency recorded on the transactions (the two may differ).
            let quoteCurrency = quoteUnit.major.isEmpty ? costCurrency : quoteUnit.major
            let price = Decimal(ledgerPrice: quote?.price).map { $0 * quoteUnit.factor }
            let quoteFx = rate(fx, from: quoteCurrency, to: home)
            let costFx = rate(fx, from: costCurrency, to: home)
            if price == nil { missingPrices.append(symbol) }
            if (price != nil && quoteFx == nil) || (position.investedAmount != 0 && costFx == nil) {
                if !missingFx.contains(symbol) { missingFx.append(symbol) }
            }

            var value: Decimal?
            if let price, let quoteFx { value = price * position.quantity * quoteFx }
            let cost: Decimal? = position.investedAmount == 0 ? 0 : costFx.map { position.investedAmount * $0 }
            var change: Decimal?
            if let delta = Decimal(ledgerPrice: quote?.change), let quoteFx {
                change = delta * quoteUnit.factor * position.quantity * quoteFx
            }
            if change == nil { dailyChangeComplete = false }

            if let value { marketValue = (marketValue ?? 0) + value }
            if let change { dailyChange = (dailyChange ?? 0) + change }
            if let cost { invested = (invested ?? 0) + cost }
            var gain: Decimal?
            if let value, let cost { gain = value - cost }
            if let gain { unrealized += gain } else { unrealizedComplete = false }

            rows.append(PortfolioHolding(
                symbol: symbol, name: quote?.name ?? "", currency: costCurrency, quantity: position.quantity,
                averageCost: position.averageCost, price: price, priceCurrency: quoteCurrency, marketValue: value,
                costBasis: cost, unrealized: gain, dayChange: change, allocationPercent: nil,
                containsEstimates: position.containsEstimates, hasInconsistency: position.hasInconsistency,
                exchange: quote?.exchange ?? ""))
        }
        rows.sort { ($0.marketValue ?? -1, $1.symbol) > ($1.marketValue ?? -1, $0.symbol) }
        if let marketValue, marketValue > 0 {
            for index in rows.indices {
                rows[index].allocationPercent = rows[index].marketValue.map { $0 * 100 / marketValue }
            }
        }
        let storedCurrency = positions.mapValues(\.currency)
        let contributions = netContributions(LedgerMath.active(transactions), storedCurrency: storedCurrency, fx: fx, home: home)
        return PortfolioSummary(
            currency: home, marketValue: marketValue, dailyChange: dailyChange, invested: invested,
            netContributions: contributions.total,
            realizedGain: flowsComplete ? realized : nil,
            // Never subtract the full cost from a value that leaves out unpriced holdings.
            unrealizedGain: unrealizedComplete && !rows.isEmpty ? unrealized : nil,
            dividends: flowsComplete ? dividends : nil, fees: flowsComplete ? fees : nil,
            holdings: rows, missingPrices: missingPrices, missingFx: missingFx,
            containsEstimates: containsEstimates, hasInconsistencies: hasInconsistencies,
            dailyChangeComplete: dailyChangeComplete, contributionsComplete: contributions.complete,
            flowsComplete: flowsComplete)
    }

    /// Groups market values. Slices under 3% are merged into one "Other" slice; holdings
    /// without a known currency or exchange get their own "Unknown" slice.
    static func allocation(_ holdings: [PortfolioHolding], by dimension: PortfolioAllocationDimension,
                           threshold: Decimal = 3) -> PortfolioAllocation {
        let priced = holdings.filter { ($0.marketValue ?? 0) > 0 }
        let missing = holdings.filter { $0.marketValue == nil }.map(\.symbol)
        let total = priced.reduce(Decimal(0)) { $0 + ($1.marketValue ?? 0) }
        guard total > 0 else { return PortfolioAllocation(missingSymbols: missing) }
        var order: [String] = []
        var grouped: [String: (value: Decimal, symbols: [String])] = [:]
        for holding in priced {
            let raw = switch dimension {
            case .asset: holding.symbol
            case .currency: holding.priceCurrency
            case .exchange: holding.exchange
            }
            let key = raw.isEmpty ? unknownKey : raw
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: (0, [])].value += holding.marketValue ?? 0
            grouped[key]?.symbols.append(holding.symbol)
        }
        func slice(_ key: String, _ value: Decimal, _ symbols: [String]) -> PortfolioAllocationSlice {
            PortfolioAllocationSlice(key: key, value: value, percent: value * 100 / total, colorIndex: 0, symbols: symbols)
        }
        let raw = order.compactMap { key in grouped[key].map { slice(key, $0.value, $0.symbols) } }
            .sorted { $0.value > $1.value }
        let known = raw.filter { $0.key != unknownKey }
        let small = known.filter { $0.percent < threshold }
        var ordered = known.filter { $0.percent >= threshold }
        // One small slice is clearer under its own name than as "Other".
        if small.count == 1 {
            ordered += small
        } else if !small.isEmpty {
            ordered.append(slice(otherKey, small.reduce(Decimal(0)) { $0 + $1.value }, small.flatMap(\.symbols)))
        }
        ordered += raw.filter { $0.key == unknownKey }
        let colors = stableColorIndices(ordered.map(\.key))
        for index in ordered.indices { ordered[index].colorIndex = colors[ordered[index].key] ?? 0 }
        return PortfolioAllocation(slices: ordered, missingSymbols: missing, total: total)
    }

    /// Rebuilds a daily value series from the ledger and daily closing prices. A holding keeps its
    /// last known close on days without a bar. A day on which any holding has no price or rate
    /// is left empty, so the chart breaks instead of showing a dip that never happened.
    /// `closes` are in each quote's own currency (`currencies`, e.g. "GBp").
    static func history(transactions: [LedgerTransaction], closes: [String: [PricePoint]],
                        currencies: [String: String], fx: [String: Decimal], home: String,
                        from: PlanDay, to: PlanDay, maxPoints: Int = 120) -> PortfolioHistory {
        if from > to { return PortfolioHistory() }
        let zone = TimeZone.gmt
        let active = LedgerMath.active(transactions)
            .map { (day: PlanDay($0.tradeTime, in: zone), row: $0) }
        let byDay: [String: [(day: PlanDay, price: Decimal)]] = closes.reduce(into: [:]) { result, entry in
            let factor = LedgerCurrency.unit(currencies[entry.key] ?? "").factor
            result[entry.key] = entry.value
                .compactMap { point -> (day: PlanDay, price: Decimal)? in
                    guard point.close > 0, let price = Decimal(ledgerPrice: point.close) else { return nil }
                    return (PlanDay(point.time, in: zone), price * factor)
                }
                .sorted { $0.day < $1.day }
        }
        let storedCurrency = LedgerMath.positions(active.map(\.row)).mapValues(\.currency)
        var history = PortfolioHistory()
        var all: [PortfolioHistoryPoint] = []
        // Only replay the ledger on days it changed.
        var positions: [String: LedgerPosition] = [:]
        var contributions = (total: Decimal(0), complete: true)
        var counted = -1
        var day = from
        while day <= to {
            let upTo = active.filter { $0.day <= day }.map(\.row)
            if upTo.count != counted {
                counted = upTo.count
                positions = LedgerMath.positions(upTo)
                contributions = netContributions(upTo, storedCurrency: storedCurrency, fx: fx, home: home)
            }
            var value: Decimal? = 0
            for (symbol, position) in positions where position.quantity > 0 {
                let raw = currencies[symbol] ?? ""
                let major = LedgerCurrency.unit(raw).major
                let currency = major.isEmpty ? position.currency : major
                let price = byDay[symbol]?.last { $0.day <= day }?.price
                guard let price, !raw.isEmpty, let rate = rate(fx, from: currency, to: home) else {
                    value = nil
                    break
                }
                value = (value ?? 0) + position.quantity * price * rate
            }
            if value == nil || !contributions.complete { history.partial = true }
            all.append(PortfolioHistoryPoint(day: day, marketValue: value, contributions: contributions.total))
            day = day.adding(1)
        }
        if all.count > maxPoints, maxPoints >= 3 {
            let step = Double(all.count - 1) / Double(maxPoints - 1)
            history.points = (0..<maxPoints).map { all[min(Int(Double($0) * step), all.count - 1)] }
        } else {
            history.points = all
        }
        return history
    }

    /// Cash put in minus cash taken out: buys and opening balances count up, sells count down.
    /// A trade's own recorded exchange rate wins over today's rate.
    static func netContributions(_ active: [LedgerTransaction], storedCurrency: [String: String],
                                 fx: [String: Decimal], home: String) -> (total: Decimal, complete: Bool) {
        var total: Decimal = 0, complete = true
        for trade in active {
            let sign: Decimal
            switch trade.type {
            case .buy, .openingBalance: sign = 1
            case .sell: sign = -1
            default: continue
            }
            guard let quantity = trade.quantity, let price = trade.unitPrice else { continue }
            let unit = LedgerCurrency.unit(trade.currency)
            let currency = unit.major.isEmpty ? storedCurrency[trade.symbol] ?? "" : unit.major
            guard let rate = trade.fxRate.flatMap({ $0 > 0 ? $0 : nil }) ?? rate(fx, from: currency, to: home) else {
                complete = false
                continue
            }
            total += quantity * price * unit.factor * rate * sign
        }
        return (total, complete)
    }

    /// Palette slots that stay the same between launches and don't collide on screen.
    static func stableColorIndices(_ keys: [String]) -> [String: Int] {
        var used = Set<Int>()
        var result: [String: Int] = [:]
        for key in keys.sorted() {
            var index = Int(key.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value } % UInt32(colorCount))
            while used.contains(index), used.count < colorCount { index = (index + 1) % colorCount }
            used.insert(index)
            result[key] = index
        }
        return result
    }
}
