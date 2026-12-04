import Foundation

/// The part of a transaction the user fills in; shared by the editor and CSV import.
struct LedgerDraft: Hashable {
    var symbol: String
    var type: LedgerTransactionType
    var tradeTime: Date
    var quantity: Decimal?
    var unitPrice: Decimal?
    var currency = ""
    var fees: Decimal = 0
    var fxRate: Decimal?
    var note: String?

    enum Problem: Hashable {
        case symbolRequired, quantityRequired, quantityPositive, priceRequired, priceNegative
        case feesNegative, fxInvalid, currencyRequired, amountRequired
    }

    /// Everything wrong with the draft, in the order the editor shows it.
    var problems: [Problem] {
        var found: [Problem] = []
        if symbol.trimmingCharacters(in: .whitespaces).isEmpty { found.append(.symbolRequired) }
        if fees < 0 { found.append(.feesNegative) }
        if let fxRate, fxRate <= 0 { found.append(.fxInvalid) }
        let monetary = type != .split && type != .correction
        let needsCurrency = unitPrice != nil || type == .buy || type == .sell || type == .dividend
        if monetary, needsCurrency, currency.trimmingCharacters(in: .whitespaces).isEmpty {
            found.append(.currencyRequired)
        }
        func checkPrice() {
            if let unitPrice { if unitPrice < 0 { found.append(.priceNegative) } } else { found.append(.priceRequired) }
        }
        switch type {
        case .buy, .sell, .openingBalance:
            if let quantity { if quantity <= 0 { found.append(.quantityPositive) } } else { found.append(.quantityRequired) }
            checkPrice()
        case .dividend:
            if let quantity, quantity <= 0 { found.append(.quantityPositive) }
            checkPrice()
        case .fee:
            if unitPrice == nil, fees == 0 { found.append(.amountRequired) }
            if let unitPrice, unitPrice < 0 { found.append(.priceNegative) }
        case .split:
            if let quantity { if quantity <= 0 { found.append(.quantityPositive) } } else { found.append(.quantityRequired) }
        case .positionAdjustment:
            if let quantity { if quantity < 0 { found.append(.quantityPositive) } } else { found.append(.quantityRequired) }
            checkPrice()
        case .correction:
            break
        }
        return found
    }

    func transaction(id: String = UUID().uuidString, source: LedgerTransactionSource = .manual,
                     status: LedgerTransactionStatus = .confirmed, occurrenceId: String? = nil) -> LedgerTransaction {
        LedgerTransaction(id: id, symbol: symbol, type: type, tradeTime: tradeTime, quantity: quantity,
                          unitPrice: unitPrice, currency: currency, fees: fees, fxRate: fxRate, source: source,
                          status: status, occurrenceId: occurrenceId, note: note)
    }
}

enum LedgerEditResult {
    case changed(LedgerBook, transactionId: String)
    case notFound, alreadyReversed, invalid
}

/// Shares and average cost typed into the "edit position" sheet.
struct LedgerHoldingInput {
    var quantity: Decimal
    var averageCost: Decimal
    /// Currency as quoted, e.g. "GBp"; the cost is converted to the major unit.
    var quoteCurrency: String
}

enum LedgerAdjustError: Error {
    case currencyMismatch, invalid
}

extension LedgerBook {
    func isReversed(_ id: String) -> Bool {
        transactions.contains { $0.type == .correction && $0.reversedId == id }
    }

    /// The position after saving `draft`, or nil while the draft is invalid. `editingId` is the
    /// row being edited, which must not be counted twice.
    func previewPosition(_ draft: LedgerDraft, editingId: String? = nil) -> LedgerPosition? {
        guard draft.problems.isEmpty else { return nil }
        let history = transactions.filter { $0.symbol == draft.symbol && $0.id != editingId }
        return LedgerMath.positions(history + [draft.transaction(id: "preview")])[draft.symbol]
            ?? LedgerPosition(currency: draft.currency)
    }

    func adding(_ draft: LedgerDraft) -> LedgerEditResult {
        guard draft.problems.isEmpty, draft.type != .correction else { return .invalid }
        let row = draft.transaction()
        var book = self
        book.transactions.append(row)
        return .changed(book, transactionId: row.id)
    }

    /// An estimated or pending row is replaced in place. A confirmed row is never rewritten:
    /// a correction cancels it and the new version is added next to it.
    func editing(_ id: String, _ draft: LedgerDraft, now: Date) -> LedgerEditResult {
        guard draft.problems.isEmpty else { return .invalid }
        guard let target = transactions.first(where: { $0.id == id }) else { return .notFound }
        if target.type == .correction { return .invalid }
        if isReversed(target.id) { return .alreadyReversed }
        // A skipped row no longer counts; a correction pointing at it would only raise a warning.
        if target.status == .skipped { return .invalid }
        var book = self
        if target.status == .estimated || target.status == .pending {
            var changed = draft
            changed.symbol = target.symbol
            let replacement = changed.transaction(id: target.id, source: target.source, status: target.status,
                                                  occurrenceId: target.occurrenceId)
            book.transactions = transactions.map { $0.id == id ? replacement : $0 }
            return .changed(book, transactionId: target.id)
        }
        // Keep the link to the recurring purchase on the new row, so the plan still finds it.
        let replacement = draft.transaction(occurrenceId: target.occurrenceId)
        book.transactions += [LedgerBook.correction(for: target, now: now), replacement]
        if let occurrenceId = target.occurrenceId {
            book.occurrences = occurrences.map { state in
                guard state.transactionId == target.id, state.keyId == occurrenceId else { return state }
                var state = state
                state.transactionId = replacement.id
                return state
            }
        }
        return .changed(book, transactionId: replacement.id)
    }

    /// A confirmed row is never deleted: a correction cancels it and stays in the history.
    /// Estimated and pending rows are simply marked skipped.
    func reversing(_ id: String, now: Date) -> LedgerEditResult {
        guard let target = transactions.first(where: { $0.id == id }) else { return .notFound }
        if target.type == .correction { return .invalid }
        if isReversed(target.id) || target.status == .skipped { return .alreadyReversed }
        var book = self
        if target.status == .estimated || target.status == .pending {
            book.transactions = transactions.map { row in
                guard row.id == id else { return row }
                var row = row
                row.status = .skipped
                return row
            }
        } else {
            book.transactions.append(LedgerBook.correction(for: target, now: now))
        }
        return .changed(book, transactionId: target.id)
    }

    /// Adds validated rows and cancels the estimates the user chose to replace with them.
    func importing(_ rows: [LedgerTransaction], reconcileIds: Set<String>, now: Date) -> LedgerBook {
        if rows.isEmpty, reconcileIds.isEmpty { return self }
        let targets = transactions.filter {
            reconcileIds.contains($0.id) &&
                ($0.isOpenEstimate || ($0.occurrenceId != nil && $0.status == .confirmed))
        }
        let alreadyReversed = Set(transactions.filter { $0.type == .correction }.compactMap(\.reversedId))
        let corrections = targets.filter { !alreadyReversed.contains($0.id) }
            .map { LedgerBook.correction(for: $0, now: now) }
        // The plan's record of the purchase follows the imported row that replaced the estimate.
        let replacedIds = Set(targets.map(\.id))
        var replacements: [String: LedgerTransaction] = [:]
        for row in rows { if let occurrenceId = row.occurrenceId { replacements[occurrenceId] = row } }
        var book = self
        book.occurrences = occurrences.map { state in
            guard let replacement = replacements[state.keyId], let transactionId = state.transactionId,
                  replacedIds.contains(transactionId) else { return state }
            var state = state
            state.status = replacement.status
            state.transactionId = replacement.id
            return state
        }
        book.transactions += corrections + rows
        return book
    }

    /// Sets the remaining shares and cost of a position after its existing history.
    /// With no input the position is closed (zero shares).
    func adjustingPosition(_ symbol: String, to input: LedgerHoldingInput?, now: Date) throws -> LedgerBook {
        let history = transactions.filter { $0.symbol == symbol }
        let position = LedgerMath.positions(history)[symbol] ?? LedgerPosition()
        let unit = LedgerCurrency.unit(input?.quoteCurrency ?? "")
        let quantity = input?.quantity ?? 0
        let enteredCost = input?.averageCost ?? 0
        guard !symbol.isEmpty, quantity >= 0, enteredCost >= 0, input == nil || quantity > 0 else {
            throw LedgerAdjustError.invalid
        }
        if !unit.major.isEmpty, !position.currency.isEmpty, unit.major != position.currency {
            throw LedgerAdjustError.currencyMismatch
        }
        let cost = enteredCost * unit.factor
        let currentCost = position.currency.isEmpty ? position.averageCost * unit.factor : position.averageCost
        let dismissWarning = input == nil && !position.isClosed &&
            (position.containsEstimates || position.hasInconsistency)
        if !dismissWarning, position.quantity == quantity, input == nil || currentCost == cost { return self }
        var book = self
        book.transactions.append(LedgerTransaction(
            id: UUID().uuidString, symbol: symbol, type: .positionAdjustment,
            tradeTime: max(now, history.map(\.tradeTime).max() ?? now),
            quantity: quantity, unitPrice: cost,
            currency: unit.major.isEmpty ? position.currency : unit.major))
        return book
    }

    static func correction(for target: LedgerTransaction, now: Date) -> LedgerTransaction {
        LedgerTransaction(id: UUID().uuidString, symbol: target.symbol, type: .correction,
                          tradeTime: max(now, target.tradeTime), currency: target.currency,
                          note: "Correction of \(target.id)", reversedId: target.id)
    }
}
