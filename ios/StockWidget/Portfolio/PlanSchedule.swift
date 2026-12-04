import Foundation

/// One scheduled purchase of a plan.
struct PlanOccurrence: Hashable {
    var planId: String
    /// "planId@yyyy-MM-ddTHH:mm"
    var keyId: String
    var expectedAt: Date
    /// The trading day the purchase belongs to, from its start to the start of the next day,
    /// in the exchange's time zone.
    var sessionDay: PlanDay
    var sessionStart: Date
    var sessionEnd: Date
}

enum PlanSchedule {
    /// The purchases a plan schedules between two local dates (both included). Stocks trade
    /// Monday to Friday; exchange holidays are not known here. Crypto trades every day.
    static func occurrences(_ plan: LedgerPlan, from: PlanDay, through: PlanDay) -> [PlanOccurrence] {
        if plan.paused || from > through { return [] }
        let first = max(from, plan.startDate)
        let last = min(through, plan.endDate ?? through)
        if first > last { return [] }

        let exchangeZone = plan.market?.zone ?? plan.zone
        let alwaysOpen = plan.market?.isCrypto ?? false
        func expectedAt(_ day: PlanDay) -> Date { day.date(hour: plan.hour, minute: plan.minute, in: plan.zone) }
        func tradingDay(_ day: PlanDay) -> Bool {
            alwaysOpen || !PlanDay(expectedAt(day), in: exchangeZone).isWeekend
        }

        // A slot just outside the range can move into it. Look as far as the next trading day.
        var earliestSlot = first, latestSlot = last
        if plan.cadence != .daily, plan.holidayPolicy == .next {
            while earliestSlot > plan.startDate, !tradingDay(earliestSlot.adding(-1)) {
                earliestSlot = earliestSlot.adding(-1)
            }
        }
        if plan.cadence != .daily, plan.holidayPolicy == .previous {
            while plan.endDate.map({ latestSlot < $0 }) ?? true, !tradingDay(latestSlot.adding(1)) {
                latestSlot = latestSlot.adding(1)
            }
        }

        var found: [String: PlanOccurrence] = [:]
        var day = earliestSlot
        while day <= latestSlot {
            defer { day = day.adding(1) }
            guard isCadenceDay(plan, day) else { continue }
            var scheduled = day
            if !tradingDay(day), plan.cadence != .daily {
                let step = switch plan.holidayPolicy {
                case .next: 1
                case .previous: -1
                case .skip: 0
                }
                if step != 0 {
                    while scheduled >= earliestSlot, scheduled <= latestSlot, !tradingDay(scheduled) {
                        scheduled = scheduled.adding(step)
                    }
                }
            }
            guard scheduled >= first, scheduled <= last, tradingDay(scheduled) else { continue }
            let instant = expectedAt(scheduled)
            if let resumeAt = plan.resumeAt, instant < resumeAt { continue }
            if let cancelledAt = plan.cancelledAt, instant > cancelledAt { continue }
            let sessionDay = PlanDay(instant, in: exchangeZone)
            let keyId = String(format: "%@@%@T%02d:%02d", plan.id, scheduled.iso, plan.hour, plan.minute)
            if found[keyId] == nil {
                found[keyId] = PlanOccurrence(planId: plan.id, keyId: keyId, expectedAt: instant, sessionDay: sessionDay,
                                              sessionStart: sessionDay.date(in: exchangeZone),
                                              sessionEnd: sessionDay.adding(1).date(in: exchangeZone))
            }
        }
        return found.values.sorted { $0.expectedAt < $1.expectedAt }
    }

    /// Purchases whose time has come and that are not in the ledger yet.
    static func due(_ plan: LedgerPlan, now: Date, processed: Set<String>) -> [PlanOccurrence] {
        let today = PlanDay(now, in: plan.zone)
        let resumeDay = plan.resumeAt.map { PlanDay($0, in: plan.zone) }
        let lastDay = plan.cancelledAt.map { PlanDay($0, in: plan.zone) }
        return occurrences(plan, from: resumeDay ?? plan.startDate, through: min(today, lastDay ?? today))
            .filter { $0.expectedAt <= now && !processed.contains($0.keyId) }
    }

    /// The next purchase after `now`, for the plan list.
    static func next(_ plan: LedgerPlan, after now: Date) -> PlanOccurrence? {
        if plan.cancelledAt != nil { return nil }
        let today = PlanDay(now, in: plan.zone)
        // Far enough ahead for a monthly plan that has to step over a weekend.
        let horizon: Int = if case .custom(let days) = plan.cadence { days + 7 } else { 40 }
        return occurrences(plan, from: today, through: today.adding(horizon)).first { $0.expectedAt > now }
    }

    private static func isCadenceDay(_ plan: LedgerPlan, _ day: PlanDay) -> Bool {
        let days = day.epochDay - plan.startDate.epochDay
        switch plan.cadence {
        case .daily: return true
        case .weekly: return days % 7 == 0
        case .biweekly: return days % 14 == 0
        // A plan started on the 31st buys on the last day of shorter months.
        case .monthly: return day.day == min(plan.startDate.day, day.lengthOfMonth)
        case .custom(let interval): return interval > 0 && days % interval == 0
        }
    }
}

// MARK: Estimating a purchase

struct PlanEstimateHistory {
    /// Quote currency of the bars, e.g. "USD" or "GBp".
    var currency: String
    var intraday: [PricePoint] = []
    var daily: [PricePoint] = []
}

enum PlanEstimator {
    static let dailyCloseNote = "Estimated using the regular-session daily close."

    struct Price {
        var value: Decimal
        var time: Date
        var usesDailyClose = false
    }

    /// The first traded price at or after the scheduled time on that trading day. If there is
    /// none and the plan allows it, the day's close once the day is over.
    static func price(_ plan: LedgerPlan, _ due: PlanOccurrence, _ history: PlanEstimateHistory, now: Date) -> Price? {
        let factor = LedgerCurrency.unit(history.currency).factor
        func valid(_ point: PricePoint) -> Decimal? {
            point.close.isFinite && point.close > 0 ? Decimal(ledgerPrice: point.close) : nil
        }
        let bar = history.intraday
            .filter { valid($0) != nil && $0.time >= due.sessionStart && $0.time < due.sessionEnd
                && $0.time >= due.expectedAt && $0.time <= now }
            .min { $0.time < $1.time }
        if let bar, let value = valid(bar) { return Price(value: value * factor, time: bar.time) }
        guard plan.allowCloseFallback, now >= due.sessionEnd else { return nil }
        let zone = plan.market?.zone ?? plan.zone
        guard let close = history.daily.last(where: { valid($0) != nil && PlanDay($0.time, in: zone) == due.sessionDay }),
              let value = valid(close) else { return nil }
        // The close happened before the day ended; never date the trade in the future.
        return Price(value: value * factor, time: min(due.sessionEnd, now), usesDailyClose: true)
    }

    /// The plan's cash and fees are in its funding currency; the ledger row is in the stock's
    /// trading currency. `fundingFx` converts trading currency to funding currency. Without a
    /// price (or a needed rate) the row is recorded as pending, for the user to fill in.
    static func transaction(_ plan: LedgerPlan, _ due: PlanOccurrence, _ history: PlanEstimateHistory, now: Date,
                            fundingFx: Decimal? = nil, homeFx: Decimal? = nil) -> LedgerTransaction {
        let price = price(plan, due, history, now: now)
        let currency = LedgerCurrency.unit(history.currency).major
        let fx: Decimal? = !currency.isEmpty && currency == plan.fundingCurrency ? 1 : fundingFx.flatMap { $0 > 0 ? $0 : nil }
        var shares = plan.shares
        if shares == nil, let price, let fx, let cash = plan.amountCash, price.value * fx > 0 {
            let bought = ((cash - plan.estimatedFees) / (price.value * fx)).ledgerRounded(plan.fractionalScale, .down)
            shares = bought > 0 ? bought : nil
        }
        let fees: Decimal? = plan.estimatedFees == 0 ? 0 : fx.map { plan.estimatedFees / $0 }
        let estimated = price != nil && !currency.isEmpty && shares != nil && fees != nil
        return LedgerTransaction(
            id: "recurring:\(due.keyId)", symbol: plan.symbol, type: .buy, tradeTime: price?.time ?? due.expectedAt,
            quantity: shares, unitPrice: price?.value, currency: currency, fees: fees ?? 0,
            fxRate: homeFx.flatMap { $0 > 0 ? $0 : nil }, source: .estimated,
            status: estimated ? .estimated : .pending, occurrenceId: due.keyId,
            note: price?.usesDailyClose == true ? dailyCloseNote : nil)
    }
}

// MARK: Plans in the ledger

/// An estimated or pending purchase waiting for the user's decision.
struct PlanReview: Identifiable, Hashable {
    var state: PlanOccurrenceState
    var transaction: LedgerTransaction
    var id: String { state.keyId }
}

extension LedgerBook {
    var processedOccurrenceIds: Set<String> {
        Set(occurrences.map(\.keyId)).union(transactions.compactMap(\.occurrenceId))
    }

    /// Saves a new or edited plan. `previous` is the plan as the editor loaded it; if the stored
    /// plan changed meanwhile nothing is written. A change of schedule applies from now on: the
    /// old revision is archived so purchases that were already due are still recorded under the
    /// old terms, and the new terms start as a new revision.
    func savingPlan(_ plan: LedgerPlan, previous: LedgerPlan?, now: Date) -> LedgerBook? {
        guard plan.isValid else { return nil }
        if plan == previous { return self }
        let existing = plans.first { $0.id == plan.id }
        guard existing == previous, existing?.cancelledAt == nil else { return nil }
        var book = self
        guard let existing else {
            book.plans.append(plan)
            return book
        }
        var sameTerms = existing
        sameTerms.paused = plan.paused
        sameTerms.resumeAt = plan.resumeAt
        sameTerms.cancelledAt = plan.cancelledAt
        sameTerms.mode = plan.mode
        sameTerms.estimatedFees = plan.estimatedFees
        sameTerms.allowCloseFallback = plan.allowCloseFallback
        sameTerms.fractionalScale = plan.fractionalScale
        sameTerms.fundingCurrency = plan.fundingCurrency
        sameTerms.market = plan.market
        let sameSchedule = sameTerms == plan
        let startsPause = !existing.paused && plan.paused
        if sameSchedule, !startsPause {
            var updated = plan
            // Resuming does not buy what was missed during the pause.
            if existing.paused, !plan.paused { updated.resumeAt = max(now, plan.resumeAt ?? now) }
            book.plans = plans.map { $0 == existing ? updated : $0 }
            return book
        }
        var archived = existing
        archived.cancelledAt = now.addingTimeInterval(-0.001)
        archived.superseded = true
        var next = plan
        next.id = UUID().uuidString
        let today = PlanDay(now, in: existing.zone)
        let alreadyDueToday = !sameSchedule &&
            PlanSchedule.occurrences(existing, from: today, through: today).contains { $0.expectedAt < now }
        // Today's purchase belongs to the old terms; the new ones start tomorrow.
        next.resumeAt = alreadyDueToday
            ? max(today.adding(1).date(in: existing.zone), PlanDay(now, in: plan.zone).adding(1).date(in: plan.zone))
            : now
        book.plans = plans.flatMap { $0 == existing ? [archived, next] : [$0] }
        return book.pruningArchivedPlans(now: now)
    }

    /// Drops archived revisions once they have nothing left to record or review.
    func pruningArchivedPlans(now: Date) -> LedgerBook {
        guard plans.contains(where: \.superseded) else { return self }
        let processed = processedOccurrenceIds
        let underReview = Set(occurrences.filter { $0.status == .estimated || $0.status == .pending }.map(\.planId))
        var book = self
        book.plans = plans.filter { plan in
            !(plan.superseded && !underReview.contains(plan.id) &&
                PlanSchedule.due(plan, now: now, processed: processed).isEmpty)
        }
        return book
    }

    /// Writes the estimates of one run. Returns nil when the plan was paused, resumed, cancelled
    /// or removed while the prices were being fetched; the run is then simply dropped.
    func recordingRun(_ plan: LedgerPlan, _ rows: [(PlanOccurrence, LedgerTransaction)], now: Date) -> LedgerBook? {
        guard let stored = plans.first(where: { $0.id == plan.id }), stored.paused == plan.paused,
              stored.resumeAt == plan.resumeAt, stored.cancelledAt == plan.cancelledAt else { return nil }
        var processed = processedOccurrenceIds
        var ids = Set(transactions.map(\.id))
        var book = self
        for (due, row) in rows {
            guard row.occurrenceId == due.keyId, !processed.contains(due.keyId), ids.insert(row.id).inserted else { continue }
            processed.insert(due.keyId)
            book.transactions.append(row)
            book.occurrences.append(PlanOccurrenceState(planId: due.planId, keyId: due.keyId, status: row.status,
                                                        transactionId: row.id, requiresConfirmation: stored.mode == .confirm))
        }
        return book.pruningArchivedPlans(now: now)
    }

    /// Purchases waiting for a decision. With `promptOnly`, just those of plans that ask.
    func planReviews(promptOnly: Bool) -> [PlanReview] {
        let byId = Dictionary(transactions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let confirmPlans = Set(plans.filter { $0.mode == .confirm }.map(\.id))
        return occurrences.compactMap { state -> PlanReview? in
            guard let transactionId = state.transactionId, let row = byId[transactionId], state.status == row.status,
                  row.occurrenceId == state.keyId, row.isOpenEstimate else { return nil }
            let prompts = state.requiresConfirmation ?? confirmPlans.contains(state.planId)
            if promptOnly, !prompts { return nil }
            return PlanReview(state: state, transaction: row)
        }
        .sorted { $0.transaction.tradeTime < $1.transaction.tradeTime }
    }

    /// The estimate was right: it becomes a confirmed trade.
    func confirmingOccurrence(_ keyId: String) -> LedgerBook {
        reviewing(keyId, status: .confirmed) { row in
            guard row.status == .estimated else { return nil }
            var row = row
            row.status = .confirmed
            row.source = .manual
            return [row]
        }
    }

    /// The purchase did not happen.
    func skippingOccurrence(_ keyId: String) -> LedgerBook {
        reviewing(keyId, status: .skipped) { row in
            var row = row
            row.status = .skipped
            return [row]
        }
    }

    /// Replaces the estimate with what was actually bought.
    func correctingOccurrence(_ keyId: String, actual: LedgerTransaction) -> LedgerBook {
        reviewing(keyId, status: .confirmed) { row in
            let reversalId = "recurring:correction:\(keyId)"
            guard !actual.id.isEmpty, actual.id != row.id, actual.id != reversalId, actual.symbol == row.symbol,
                  actual.type == .buy, actual.source == .manual || actual.source == .imported,
                  actual.status == .confirmed, actual.hasRequiredValues, !actual.currency.isEmpty, actual.fees >= 0,
                  (actual.fxRate ?? 1) > 0, actual.occurrenceId == nil || actual.occurrenceId == keyId,
                  !transactions.contains(where: { $0.id == actual.id || $0.id == reversalId || $0.reversedId == actual.id })
            else { return nil }
            var replacement = actual
            replacement.occurrenceId = keyId
            return [LedgerTransaction(id: reversalId, symbol: row.symbol, type: .correction, tradeTime: actual.tradeTime,
                                      currency: actual.currency, occurrenceId: keyId, reversedId: row.id),
                    replacement]
        }
    }

    /// Removes the rows of one recurring purchase and forgets it, so the plan treats that
    /// purchase as not yet made and estimates it again. Other history is untouched.
    func deletingRecurring(_ id: String) -> LedgerEditResult {
        guard let target = transactions.first(where: { $0.id == id }) else { return .notFound }
        if target.type == .correction { return .invalid }
        guard let state = occurrences.first(where: { $0.transactionId == id })
            ?? occurrences.first(where: { $0.keyId == target.occurrenceId }) else { return .invalid }
        if let occurrenceId = target.occurrenceId, occurrenceId != state.keyId { return .invalid }
        let linked = Set(transactions.filter {
            $0.occurrenceId == state.keyId || $0.id == state.transactionId || $0.id == target.id
        }.map(\.id))
        var book = self
        book.transactions = transactions.filter { row in
            !linked.contains(row.id) && !(row.reversedId.map(linked.contains) ?? false)
        }
        book.occurrences = occurrences.filter { $0.keyId != state.keyId }
        return .changed(book, transactionId: target.id)
    }

    private func reviewing(_ keyId: String, status: LedgerTransactionStatus,
                           update: (LedgerTransaction) -> [LedgerTransaction]?) -> LedgerBook {
        guard let state = occurrences.first(where: { $0.keyId == keyId }),
              let row = transactions.first(where: {
                  $0.id == state.transactionId && $0.occurrenceId == keyId && $0.status == state.status && $0.isOpenEstimate
              }),
              let changed = update(row), let last = changed.last else { return self }
        let byId = Dictionary(changed.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oldIds = Set(transactions.map(\.id))
        var book = self
        book.transactions = transactions.map { byId[$0.id] ?? $0 } + changed.filter { !oldIds.contains($0.id) }
        book.occurrences = occurrences.map { existing in
            guard existing == state else { return existing }
            var existing = existing
            existing.status = status
            existing.transactionId = last.id
            return existing
        }
        return book
    }
}
