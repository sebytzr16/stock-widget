import Foundation

/// One open position, recomputed from the ledger. A tools feature reads these.
struct Holding: Identifiable, Hashable {
    var symbol: String
    var quantity: Decimal
    var averageCost: Decimal
    /// What the remaining shares cost, acquisition fees included.
    var costBasis: Decimal
    /// Currency of the cost, in major units (pence become pounds).
    var currency: String
    var containsEstimates: Bool
    var hasInconsistency: Bool
    var id: String { symbol }
}

struct LedgerPosition: Hashable {
    var quantity: Decimal = 0
    var averageCost: Decimal = 0
    /// Remaining cost basis, including acquisition fees.
    var investedAmount: Decimal = 0
    var realizedGain: Decimal = 0
    var fees: Decimal = 0
    /// Fees recorded as their own rows. Trade fees are already inside the cost basis and the
    /// realized gain, so only these are an extra expense.
    var standaloneFees: Decimal = 0
    var dividends: Decimal = 0
    var currency = ""
    var containsEstimates = false
    var hasInconsistency = false
    var isClosed = false
}

enum LedgerMath {
    /// Weighted-average accounting, for information only (not for tax reports). Money is in the
    /// symbol's transaction currency; rows in another known currency are flagged and left out.
    /// Rows with the same time are replayed in ledger order. Corrections cancel their target first.
    static func positions(_ transactions: [LedgerTransaction]) -> [String: LedgerPosition] {
        var seen = Set<String>()
        let ordered = transactions.filter {
            ($0.status == .confirmed || $0.status == .estimated) && seen.insert($0.id).inserted
        }
        let byId = Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let pendingById = Dictionary(transactions.filter { $0.status == .pending }.map { ($0.id, $0) },
                                     uniquingKeysWith: { a, _ in a })
        var targets: [String: String] = [:]
        for correction in ordered where correction.type == .correction {
            guard let reversedId = correction.reversedId, let target = byId[reversedId],
                  target.id != correction.id, target.symbol == correction.symbol else { continue }
            targets[correction.id] = target.id
        }
        var incoming: [String: Int] = [:]
        for target in targets.values { incoming[target, default: 0] += 1 }

        var positions: [String: LedgerPosition] = [:]
        func flag(_ trade: LedgerTransaction, invalid: Bool) {
            var position = positions[trade.symbol] ?? LedgerPosition()
            position.hasInconsistency = position.hasInconsistency || invalid || trade.hasInconsistency
            position.containsEstimates = position.containsEstimates || trade.isEstimate
            positions[trade.symbol] = position
        }

        // A correction can itself be corrected. Walk the chains from the outside in, so a
        // cancelled correction no longer cancels its own target.
        var ready = ordered.filter { incoming[$0.id] == nil }
        var reversed = Set<String>(), visited = Set<String>()
        var next = 0
        while next < ready.count {
            let trade = ready[next]
            next += 1
            visited.insert(trade.id)
            guard trade.type == .correction else { continue }
            let target = targets[trade.id]
            if !reversed.contains(trade.id) {
                let pending = trade.reversedId.flatMap { pendingById[$0] }
                let replacesPending = pending != nil && pending?.symbol == trade.symbol &&
                    trade.occurrenceId != nil && trade.occurrenceId == pending?.occurrenceId
                flag(trade, invalid: target == nil && !replacesPending)
                if let target { reversed.insert(target) }
            }
            if let target {
                let remaining = (incoming[target] ?? 1) - 1
                incoming[target] = remaining
                if remaining == 0, let row = byId[target] { ready.append(row) }
            }
        }
        // Corrections that were never reached point at each other in a circle: ignore and flag.
        for trade in ordered where !visited.contains(trade.id) { flag(trade, invalid: true) }

        let byTime = ordered.enumerated().sorted {
            $0.element.tradeTime == $1.element.tradeTime ? $0.offset < $1.offset : $0.element.tradeTime < $1.element.tradeTime
        }
        for (_, trade) in byTime where !reversed.contains(trade.id) && trade.type != .correction {
            positions[trade.symbol] = (positions[trade.symbol] ?? LedgerPosition()).applying(trade)
        }
        return positions.mapValues { position in
            var position = position
            position.averageCost = position.quantity == 0 ? 0 : position.investedAmount / position.quantity
            return position
        }
    }

    /// Open positions. A position with zero shares still shows while it carries a warning,
    /// until the user closes it.
    static func holdings(_ positions: [String: LedgerPosition]) -> [Holding] {
        positions.compactMap { symbol, position in
            if position.isClosed { return nil }
            if position.quantity <= 0, !position.containsEstimates, !position.hasInconsistency { return nil }
            return Holding(symbol: symbol, quantity: position.quantity, averageCost: position.averageCost,
                           costBasis: position.investedAmount, currency: position.currency,
                           containsEstimates: position.containsEstimates,
                           hasInconsistency: position.hasInconsistency)
        }
        .sorted { $0.symbol < $1.symbol }
    }

    /// Rows that count: confirmed or estimated, not corrections and not cancelled by one.
    static func active(_ transactions: [LedgerTransaction]) -> [LedgerTransaction] {
        var seen = Set<String>()
        let ordered = transactions.filter {
            ($0.status == .confirmed || $0.status == .estimated) && seen.insert($0.id).inserted
        }
        let byId = Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var reversed = Set<String>()
        for correction in ordered where correction.type == .correction {
            guard let reversedId = correction.reversedId, let target = byId[reversedId],
                  target.id != correction.id, target.symbol == correction.symbol else { continue }
            reversed.insert(target.id)
        }
        return ordered.filter { $0.type != .correction && !reversed.contains($0.id) }
    }
}

private extension LedgerPosition {
    func applying(_ trade: LedgerTransaction) -> LedgerPosition {
        let estimated = containsEstimates || trade.isEstimate
        let monetary = trade.type != .split || trade.fees != 0
        let unit = LedgerCurrency.unit(trade.currency)
        if !trade.hasRequiredValues || trade.fees < 0 ||
            (monetary && !currency.isEmpty && !unit.major.isEmpty && unit.major != currency) {
            var flagged = self
            flagged.containsEstimates = estimated
            flagged.hasInconsistency = true
            flagged.isClosed = false
            return flagged
        }

        let shares = trade.quantity ?? 1
        let price = (trade.unitPrice ?? 0) * unit.factor
        let tradeFees = trade.fees * unit.factor
        var updated = self
        updated.fees = fees + tradeFees
        if monetary, currency.isEmpty { updated.currency = unit.major }
        updated.containsEstimates = estimated
        updated.hasInconsistency = hasInconsistency || trade.hasInconsistency
        updated.isClosed = isClosed && !trade.isEstimate && !trade.hasInconsistency

        switch trade.type {
        case .buy, .openingBalance:
            updated.quantity = quantity + shares
            updated.investedAmount = investedAmount + shares * price + tradeFees
            updated.isClosed = false
        case .sell:
            let sold = min(shares, quantity)
            let released = sold == quantity ? investedAmount : investedAmount * sold / quantity
            // Only shares that were actually held count as sold, and the fee is counted once.
            updated.quantity = quantity - sold
            updated.investedAmount = investedAmount - released
            updated.realizedGain = realizedGain + sold * price - tradeFees - released
            updated.hasInconsistency = updated.hasInconsistency || shares > quantity
            updated.isClosed = updated.isClosed && shares <= quantity
        case .dividend:
            updated.dividends = dividends + shares * price
        case .fee:
            // Older rows keep the amount in the price field, others in the fees field.
            let amount = trade.fees == 0 ? price : tradeFees
            if amount != 0 {
                if trade.fees == 0 { updated.fees += amount }
                updated.standaloneFees += amount
            }
        case .split:
            updated.quantity = quantity * shares
        case .positionAdjustment:
            // Sets the remaining shares and cost without rewriting earlier trades.
            updated.quantity = shares
            updated.investedAmount = shares * price
            updated.isClosed = shares == 0 && trade.source == .manual && !trade.isEstimate
        case .correction:
            break
        }
        return updated
    }
}
