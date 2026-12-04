import Foundation
import Observation

/// The portfolio ledger: every transaction and recurring plan, saved as JSON, with the holdings
/// recomputed from the transactions after each change.
@MainActor
@Observable
final class LedgerStore {
    static let shared = LedgerStore()
    private static let ledgerFile = "ledger.json"
    private static let plansFile = "plans.json"
    private static let homeKey = "portfolio.homeCurrency"

    private struct LedgerFile: Codable {
        var version = 1
        var transactions: [LedgerTransaction]
        var occurrences: [PlanOccurrenceState]
    }

    private(set) var book: LedgerBook {
        didSet { positions = LedgerMath.positions(book.transactions) }
    }
    /// Every symbol the ledger has seen, open or closed.
    private(set) var positions: [String: LedgerPosition]
    /// False when a saved file exists but could not be read. Nothing is written then, so the
    /// file is not replaced by an empty ledger.
    private(set) var isWritable = true
    /// Rates from a currency into the home currency.
    private(set) var fx: [String: Decimal] = [:]
    private(set) var isRefreshing = false

    /// The currency totals are shown in. A display preference, not ledger data.
    var homeCurrency: String {
        didSet {
            guard homeCurrency != oldValue else { return }
            UserDefaults.standard.set(homeCurrency, forKey: Self.homeKey)
            fx = [:]
            Task { await refreshRates() }
        }
    }

    /// Quotes for holdings that are not on the watchlist, which `AppStore` does not refresh.
    private var fetchedQuotes: [String: Quote] = [:]
    @ObservationIgnored private var isRunningPlans = false

    var transactions: [LedgerTransaction] { book.transactions }
    /// Plans as the user sees them; archived revisions of edited plans are left out.
    var plans: [LedgerPlan] { book.plans.filter { !$0.superseded } }
    var holdings: [Holding] { LedgerMath.holdings(positions) }

    /// Live watchlist quotes first, then the ones fetched for the portfolio.
    var quotes: [String: Quote] {
        fetchedQuotes.merging(AppStore.shared.quotes) { _, live in live }
    }

    var summary: PortfolioSummary {
        PortfolioAnalytics.summary(positions: positions, transactions: book.transactions, quotes: quotes,
                                   fx: fx, home: homeCurrency)
    }

    /// Purchases of "ask me" plans that wait for a decision.
    var inbox: [PlanReview] { book.planReviews(promptOnly: true) }

    private init() {
        let file = Storage.load(LedgerFile.self, from: Self.ledgerFile)
        let plans = Storage.load([LedgerPlan].self, from: Self.plansFile)
        let exists = { FileManager.default.fileExists(atPath: Storage.url($0).path) }
        isWritable = (file != nil || !exists(Self.ledgerFile)) && (plans != nil || !exists(Self.plansFile))
        let book = LedgerBook(transactions: file?.transactions ?? [], plans: plans ?? [], occurrences: file?.occurrences ?? [])
        self.book = book
        positions = LedgerMath.positions(book.transactions)
        let locale = Locale.current.currency?.identifier ?? "USD"
        homeCurrency = UserDefaults.standard.string(forKey: Self.homeKey)
            ?? (LedgerCurrency.homeChoices.contains(locale) ? locale : "USD")
    }

    /// Reads the ledger files again, after a backup was restored over them.
    func reloadFromDisk() {
        let file = Storage.load(LedgerFile.self, from: Self.ledgerFile)
        let plans = Storage.load([LedgerPlan].self, from: Self.plansFile)
        let exists = { FileManager.default.fileExists(atPath: Storage.url($0).path) }
        isWritable = (file != nil || !exists(Self.ledgerFile)) && (plans != nil || !exists(Self.plansFile))
        book = LedgerBook(transactions: file?.transactions ?? [], plans: plans ?? [], occurrences: file?.occurrences ?? [])
        positions = LedgerMath.positions(book.transactions)
        Task { await refreshQuotes() }
    }

    // MARK: Changes

    private func commit(_ next: LedgerBook) {
        guard isWritable, next != book else { return }
        let symbolsBefore = Set(positions.keys)
        book = next
        Storage.save(LedgerFile(transactions: next.transactions, occurrences: next.occurrences), to: Self.ledgerFile)
        Storage.save(next.plans, to: Self.plansFile)
        if Set(positions.keys) != symbolsBefore { Task { await refreshQuotes() } }
    }

    private func apply(_ result: LedgerEditResult) -> Bool {
        guard isWritable, case .changed(let next, _) = result else { return false }
        commit(next)
        return true
    }

    @discardableResult func add(_ draft: LedgerDraft) -> Bool { apply(book.adding(draft)) }
    @discardableResult func edit(_ id: String, _ draft: LedgerDraft) -> Bool { apply(book.editing(id, draft, now: .now)) }
    @discardableResult func reverse(_ id: String) -> Bool { apply(book.reversing(id, now: .now)) }
    @discardableResult func deleteRecurring(_ id: String) -> Bool { apply(book.deletingRecurring(id)) }

    /// Sets the shares and average cost of a position, or closes it when `input` is nil.
    func adjustPosition(_ symbol: String, to input: LedgerHoldingInput?) throws {
        guard isWritable else { throw LedgerAdjustError.invalid }
        commit(try book.adjustingPosition(symbol, to: input, now: .now))
    }

    /// Writes the importable rows of a CSV preview. Rows that became duplicates since the
    /// preview was built are left out. Returns how many rows were written.
    func commitImport(_ plan: CsvImportPlan, reconcileLines: Set<Int>) -> Int {
        guard isWritable else { return 0 }
        let selection = plan.selection(reconcileLines: reconcileLines)
        let repeated = Set(CsvImport.duplicates(in: book, of: selection.transactions, ignoreIds: selection.reconcileIds).map(\.id))
        let rows = selection.transactions.filter { !repeated.contains($0.id) }
        // Only cancel an estimate whose replacement is really being written.
        let kept = Set(rows.compactMap(\.occurrenceId))
        let reconcile = selection.reconcileIds.filter { id in
            book.transactions.first { $0.id == id }?.occurrenceId.map(kept.contains) ?? false
        }
        commit(book.importing(rows, reconcileIds: reconcile, now: .now))
        return rows.count
    }

    func savePlan(_ plan: LedgerPlan, previous: LedgerPlan?) -> Bool {
        guard isWritable, let next = book.savingPlan(plan, previous: previous, now: .now) else { return false }
        commit(next)
        Task { await runPlans() }
        return true
    }

    func confirmOccurrence(_ keyId: String) { commit(book.confirmingOccurrence(keyId)) }
    func skipOccurrence(_ keyId: String) { commit(book.skippingOccurrence(keyId)) }

    func correctOccurrence(_ keyId: String, actual: LedgerTransaction) -> Bool {
        let next = book.correctingOccurrence(keyId, actual: actual)
        guard isWritable, next != book else { return false }
        commit(next)
        return true
    }

    func isReversed(_ id: String) -> Bool { book.isReversed(id) }

    // MARK: Prices, rates and recurring purchases

    /// Brings prices and exchange rates up to date and records recurring purchases that are due.
    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await refreshQuotes()
        await refreshRates()
        await runPlans()
        await refreshQuotes()
    }

    private func refreshQuotes() async {
        let watchlist = Set(AppStore.shared.symbols)
        let wanted = positions.filter { $0.value.quantity > 0 && !watchlist.contains($0.key) }.map(\.key)
        guard !wanted.isEmpty else { return }
        let found = await YahooClient().quotes(wanted)
        fetchedQuotes.merge(found) { _, new in new }
    }

    private func refreshRates() async {
        let home = homeCurrency
        var needed = Set(positions.values.map(\.currency))
        for (symbol, position) in positions where position.quantity > 0 {
            if let currency = quotes[symbol]?.currency { needed.insert(LedgerCurrency.unit(currency).major) }
        }
        needed.subtract(["", home])
        guard !needed.isEmpty else { return }
        let pairs = Dictionary(uniqueKeysWithValues: needed.map { ("\($0)\(home)=X", $0) })
        let found = await YahooClient().quotes(Array(pairs.keys))
        guard home == homeCurrency else { return }
        for (pair, currency) in pairs {
            if let rate = Decimal(ledgerPrice: found[pair]?.price), rate > 0 { fx[currency] = rate }
        }
    }

    private func rate(from: String, to: String) async -> Decimal? {
        if from.isEmpty || to.isEmpty { return nil }
        if from == to { return 1 }
        if to == homeCurrency, let known = fx[from] { return known }
        let pair = "\(from)\(to)=X"
        guard let rate = Decimal(ledgerPrice: await YahooClient().quotes([pair])[pair]?.price), rate > 0 else { return nil }
        return rate
    }

    /// Records every recurring purchase whose time has come as an estimate, priced at the first
    /// trade after its scheduled time. A plan whose prices can't be fetched is tried again on
    /// the next refresh.
    func runPlans() async {
        guard isWritable, !isRunningPlans else { return }
        isRunningPlans = true
        defer { isRunningPlans = false }
        let now = Date.now
        for plan in book.plans where !plan.paused && plan.market != nil {
            let due = PlanSchedule.due(plan, now: now, processed: book.processedOccurrenceIds)
            guard !due.isEmpty, let history = await PlanMarketData.history(for: plan, due: due, now: now) else { continue }
            let currency = LedgerCurrency.unit(history.currency).major
            let needsFunding = plan.amountCash != nil || plan.estimatedFees > 0
            let fundingFx = needsFunding ? await rate(from: currency, to: plan.fundingCurrency) : nil
            let homeFx = await rate(from: currency, to: homeCurrency)
            var rows: [(PlanOccurrence, LedgerTransaction)] = []
            for occurrence in due {
                // Today's rate is only stamped on recent purchases; older ones keep none.
                let recent = now.timeIntervalSince(occurrence.expectedAt) < 3 * 86_400
                let row = PlanEstimator.transaction(plan, occurrence, history, now: now, fundingFx: fundingFx,
                                                    homeFx: recent ? homeFx : nil)
                // Without a price the purchase waits until its trading day is over.
                if row.status != .pending || occurrence.sessionEnd <= now { rows.append((occurrence, row)) }
            }
            if !rows.isEmpty, let next = book.recordingRun(plan, rows, now: now) { commit(next) }
        }
        commit(book.pruningArchivedPlans(now: now))
    }

    /// Value and net contributions day by day over a chart range.
    func history(_ range: ChartRange) async -> PortfolioHistory {
        let days = switch range {
        case .month: 30
        case .halfYear: 182
        default: 365
        }
        let transactions = book.transactions, fx = fx, home = homeCurrency
        let symbols = Array(Set(LedgerMath.active(transactions).map(\.symbol)))
        guard !symbols.isEmpty else { return PortfolioHistory() }
        let client = YahooClient()
        let series = await withTaskGroup(of: (String, Quote?).self) { group in
            for symbol in symbols { group.addTask { (symbol, try? await client.quote(symbol, range: range)) } }
            var found: [String: Quote] = [:]
            for await (symbol, quote) in group { found[symbol] = quote }
            return found
        }
        let today = PlanDay(.now, in: .gmt)
        // Start where every series has a bar, so the first days are not empty.
        let firstBars = series.values.compactMap { $0.points.first.map { PlanDay($0.time, in: .gmt) } }
        let from = max(today.adding(-days), firstBars.max() ?? today.adding(-days))
        return await Task.detached {
            PortfolioAnalytics.history(transactions: transactions, closes: series.mapValues(\.points),
                                       currencies: series.mapValues(\.currency), fx: fx, home: home,
                                       from: min(from, today), to: today)
        }.value
    }
}

/// Yahoo lookups the recurring plans need beyond a plain quote.
enum PlanMarketData {
    /// Where and in which currency a symbol trades, or nil when Yahoo doesn't know it.
    static func market(for symbol: String) async -> PlanMarket? {
        let client = YahooClient()
        guard let json = try? await client.get("v8/finance/chart/\(client.enc(symbol))?range=1d&interval=1d"),
              let result = ((json["chart"] as? [String: Any])?["result"] as? [[String: Any]])?.first,
              let meta = result["meta"] as? [String: Any],
              let currency = meta["currency"] as? String, !currency.isEmpty,
              let zoneId = meta["exchangeTimezoneName"] as? String, TimeZone(identifier: zoneId) != nil
        else { return nil }
        return PlanMarket(exchange: meta["exchangeName"] as? String ?? "", currency: currency, zoneId: zoneId,
                          isCrypto: meta["instrumentType"] as? String == "CRYPTOCURRENCY")
    }

    /// Regular-session bars covering the purchases that are due. Nil when the request failed.
    static func history(for plan: LedgerPlan, due: [PlanOccurrence], now: Date) async -> PlanEstimateHistory? {
        guard let first = due.map(\.sessionStart).min() else { return nil }
        let client = YahooClient()
        func bars(_ interval: String, from: Date) async throws -> Quote {
            let path = "v8/finance/chart/\(client.enc(plan.symbol))?period1=\(Int(from.timeIntervalSince1970))" +
                "&period2=\(Int(now.timeIntervalSince1970) + 60)&interval=\(interval)&includePrePost=false"
            return try YahooClient.parseChart(try await client.get(path), range: .month)
        }
        do {
            // Yahoo keeps 5-minute bars for about 60 days and hourly bars for about two years.
            let fineStart = now.addingTimeInterval(-55 * 86_400), coarseStart = now.addingTimeInterval(-700 * 86_400)
            let fine = try await bars("5m", from: max(first, fineStart))
            var intraday = fine.points
            if first < fineStart {
                let coarse = try await bars("60m", from: max(first, coarseStart))
                intraday = coarse.points.filter { $0.time < fineStart } + intraday
            }
            let daily = plan.allowCloseFallback ? try await bars("1d", from: first.addingTimeInterval(-86_400)).points : []
            let currency = fine.currency.isEmpty ? plan.market?.currency ?? "" : fine.currency
            return PlanEstimateHistory(currency: currency, intraday: intraday, daily: daily)
        } catch {
            return nil
        }
    }
}

/// Money and amounts as the portfolio screens show and read them.
enum PortfolioFormat {
    static func money(_ value: Decimal?, _ currency: String, signed: Bool = false) -> String {
        guard let value else { return "–" }
        if currency.isEmpty {
            return value.formatted(.number.precision(.fractionLength(2)).sign(strategy: signed ? .always() : .automatic))
        }
        return value.formatted(.currency(code: currency).sign(strategy: signed ? .always() : .automatic))
    }

    /// A per-share price: more decimals than a total, since crypto and averages need them.
    static func price(_ value: Decimal?, _ currency: String) -> String {
        guard let value else { return "–" }
        let digits = abs(value) < 1 ? 2...6 : 2...4
        if currency.isEmpty { return value.formatted(.number.precision(.fractionLength(digits))) }
        return value.formatted(.currency(code: currency).precision(.fractionLength(digits)))
    }

    static func quantity(_ value: Decimal?) -> String {
        guard let value else { return "–" }
        return value.formatted(.number.precision(.fractionLength(0...8)))
    }

    static func percent(_ value: Decimal?) -> String { Format.percent(value?.ledgerDouble) }

    /// What a text field should show for a stored amount: the user's decimal separator, no grouping.
    static func field(_ value: Decimal?) -> String {
        guard let value else { return "" }
        return value.formatted(.number.precision(.fractionLength(0...18)).grouping(.never))
    }

    /// Reads an amount the user typed, with the decimal separator of their region or a dot.
    static func parse(_ text: String) -> Decimal? {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { return nil }
        let style: CsvDecimalStyle = Locale.current.decimalSeparator == "," ? .comma : .dot
        return CsvNumbers.parse(value, style: style) ?? Decimal(ledgerText: value)
    }
}
