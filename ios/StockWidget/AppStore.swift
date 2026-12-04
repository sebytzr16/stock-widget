import Foundation
import Observation
import WidgetKit

@MainActor
@Observable
final class AppStore {
    static let shared = AppStore()
    static let defaultIndices = ["^GSPC", "^IXIC", "^DJI"]
    static let maxIndices = 8
    private static let indicesKey = "watchlist.indices"

    /// The market cards above the watchlist, in order. The user picks them; saved on the device.
    var indices: [String] = UserDefaults.standard.stringArray(forKey: AppStore.indicesKey) ?? AppStore.defaultIndices {
        didSet { UserDefaults.standard.set(indices, forKey: Self.indicesKey) }
    }

    /// Replaces the market cards and fetches the price of any new one right away.
    func setIndices(_ list: [String]) {
        var seen = Set<String>()
        indices = Array(list.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(Self.maxIndices))
        let missing = indices.filter { quotes[$0] == nil }
        guard !missing.isEmpty else { return }
        Task {
            for (_, quote) in await client.quotes(missing) { store(quote) }
        }
    }

    /// Checks that Yahoo knows a symbol, for adding a market card by hand.
    func lookUp(_ symbol: String) async -> Quote? {
        guard let quote = try? await client.quote(symbol), quote.price != nil else { return nil }
        store(quote)
        return quote
    }
    private static let alertsKey = "alerts.rules"
    private static let exchangeKey = "exchange.symbols"
    /// How often alert prices are fetched while the app is open.
    static let alertInterval: Duration = .seconds(10)

    var alerts: [AlertRule] {
        didSet {
            // Live ticks update the last seen price many times a second; save at most once a second.
            guard !saveScheduled else { return }
            saveScheduled = true
            Task {
                try? await Task.sleep(for: .seconds(1))
                saveAlerts()
            }
        }
    }

    private static let listsKey = "watchlists.lists"
    private static let activeKey = "watchlists.active"

    var watchlists: [Watchlist] {
        didSet { saveWatchlists() }
    }
    var activeListID: String {
        didSet { saveWatchlists() }
    }

    var activeList: Watchlist { watchlists.first { $0.id == activeListID } ?? watchlists[0] }

    /// The stocks of the list that is open.
    var symbols: [String] {
        get { activeList.symbols }
        set {
            guard let index = watchlists.firstIndex(where: { $0.id == activeList.id }) else { return }
            watchlists[index].symbols = newValue
        }
    }

    private func saveWatchlists() {
        if let data = try? JSONEncoder().encode(watchlists) { UserDefaults.standard.set(data, forKey: Self.listsKey) }
        UserDefaults.standard.set(activeListID, forKey: Self.activeKey)
        // The widgets read a copy from the app group.
        SharedDefaults.mirror(watchlists, activeID: activeListID)
        WidgetCenter.shared.reloadAllTimelines()
    }

    private static func loadWatchlists() -> [Watchlist] {
        if let data = UserDefaults.standard.data(forKey: listsKey),
           let lists = try? JSONDecoder().decode([Watchlist].self, from: data), !lists.isEmpty {
            return lists
        }
        return SharedDefaults.watchlists
    }

    func addList(named name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let list = Watchlist(id: UUID().uuidString, name: name, symbols: [])
        watchlists.append(list)
        activeListID = list.id
        selection = nil
    }

    func renameActiveList(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let index = watchlists.firstIndex(where: { $0.id == activeList.id }) else { return }
        watchlists[index].name = name
    }

    /// The last list can't be deleted.
    func deleteActiveList() {
        guard watchlists.count > 1 else { return }
        let id = activeList.id
        watchlists.removeAll { $0.id == id }
        activeListID = watchlists[0].id
        selection = nil
    }

    /// Reloads everything kept in preferences, after a backup was restored.
    func reloadFromDisk() {
        watchlists = Self.loadWatchlists()
        activeListID = UserDefaults.standard.string(forKey: Self.activeKey) ?? watchlists[0].id
        alerts = UserDefaults.standard.data(forKey: Self.alertsKey)
            .flatMap { try? JSONDecoder().decode([AlertRule].self, from: $0) } ?? []
        selection = nil
        LedgerStore.shared.reloadFromDisk()
        Task { await refresh() }
    }

    /// Where a stock's price comes from, shown under its ticker.
    func priceSource(_ symbol: String) -> String {
        if exchangeSymbols.contains(symbol) { return "Coinbase" }
        guard let exchange = quotes[symbol]?.exchange, !exchange.isEmpty else { return "Yahoo" }
        return "Yahoo · \(exchange)"
    }
    enum Tab: Hashable {
        case watchlist, portfolio, markets, news, more
    }

    var tab: Tab = .watchlist

    /// Shows a stock's detail page from anywhere in the app.
    func open(_ symbol: String) {
        selection = symbol
        tab = .watchlist
    }

    enum PushState: Equatable {
        case off, on, failed(String)
    }

    /// Whether the alert server has this device's alerts. While it does, it sends the notifications
    /// and the app doesn't evaluate alerts itself, so nothing arrives twice.
    var pushState: PushState = .off {
        didSet {
            guard oldValue == .on, pushState != .on else { return }
            // The app takes over again: start from the next price, not one from before.
            for index in alerts.indices { alerts[index].lastPrice = nil }
        }
    }
    @ObservationIgnored private var lastSynced: [String]?

    var quotes: [String: Quote] = [:]
    var selection: String?
    var isRefreshing = false
    var lastError: String?
    var lastUpdated: Date?

    private let client = YahooClient()
    /// When the live stream last delivered a price for each symbol.
    @ObservationIgnored private var lastTick: [String: Date] = [:]
    @ObservationIgnored private var lastExchangeTick: [String: Date] = [:]
    @ObservationIgnored private var saveScheduled = false
    /// Crypto pairs priced by the exchange feed. Their alerts only ever compare exchange prices:
    /// Yahoo quotes the same coin tens of dollars apart, which would look like a crossing.
    @ObservationIgnored private var exchangeSymbols = Set(UserDefaults.standard.stringArray(forKey: exchangeKey) ?? [])

    init() {
        watchlists = Self.loadWatchlists()
        activeListID = UserDefaults.standard.string(forKey: Self.activeKey) ?? Watchlist.defaultID
        NotificationCenter.default.addObserver(forName: Notification.Name("StockWidgetDataRestored"), object: nil, queue: .main) { _ in
            Task { @MainActor in AppStore.shared.reloadFromDisk() }
        }
        alerts = UserDefaults.standard.data(forKey: Self.alertsKey)
            .flatMap { try? JSONDecoder().decode([AlertRule].self, from: $0) } ?? []
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let wanted = symbols + indices
        let client = client
        var failure: String?
        await withTaskGroup(of: (String, Result<Quote, Error>).self) { group in
            for symbol in wanted {
                group.addTask {
                    do { return (symbol, .success(try await client.quote(symbol))) }
                    catch { return (symbol, .failure(error)) }
                }
            }
            for await (_, result) in group {
                switch result {
                case .success(let quote): store(quote)
                case .failure(let error):
                    if !(error is CancellationError) { failure = error.localizedDescription }
                }
            }
        }
        lastError = failure
        if failure == nil { lastUpdated = .now }
    }

    // MARK: Alerts

    func saveAlerts() {
        saveScheduled = false
        if let data = try? JSONEncoder().encode(alerts) { UserDefaults.standard.set(data, forKey: Self.alertsKey) }
        Task { await syncPush() }
    }

    /// Sends the alerts to the alert server, if one is set up. Skipped when nothing changed.
    func syncPush(force: Bool = false) async {
        guard PushServer.hasSettings else {
            pushState = .off
            return
        }
        // The server only handles price crossings; the once-a-day kinds stay on the device.
        let priceAlerts = alerts.filter { $0.kind == .price }
        let fingerprint = priceAlerts.map { "\($0.id)|\($0.symbol)|\($0.low)|\($0.high)|\($0.step)|\($0.repeats)|\($0.enabled)" }
        if !force, pushState == .on, fingerprint == lastSynced { return }
        do {
            let spent = Set(try await PushServer.sync(priceAlerts))
            lastSynced = fingerprint
            for index in alerts.indices where spent.contains(alerts[index].id) && alerts[index].enabled {
                alerts[index].enabled = false
            }
            pushState = .on
        } catch {
            pushState = .failed(error.localizedDescription)
        }
    }

    /// A one-shot alert fired on the server; switch it off here too.
    func markSpent(_ id: UUID) {
        if let index = alerts.firstIndex(where: { $0.id == id }) { alerts[index].enabled = false }
    }

    /// Runs for as long as the app is in the foreground: a slow poll that backs up the live stream.
    func monitorAlerts() async {
        while !Task.isCancelled {
            await checkAlerts()
            try? await Task.sleep(for: Self.alertInterval)
        }
    }

    /// Fetches the latest price of every stock with an active alert and notifies on crossings.
    /// Also what the background refresh runs while the app is closed.
    func checkAlerts() async {
        let wanted = Set(alerts.filter(\.enabled).map(\.symbol))
        guard !wanted.isEmpty else { return }
        await loadAlertData()
        // Yahoo supplies the day's figures for every stock; for exchange-priced crypto only the
        // exchange's own price is compared against alerts.
        for (_, quote) in await client.quotes(Array(wanted)) { store(quote) }
        for symbol in wanted.intersection(exchangeSymbols) {
            if let last = lastExchangeTick[symbol], Date.now.timeIntervalSince(last) < 30 { continue }
            if let price = await ExchangeStream.price(symbol) { tick(symbol, price, fromExchange: true) }
        }
    }

    /// Every symbol on screen or with an alert, as one stable string; the stream restarts when it changes.
    var streamKey: String {
        var wanted = Set(symbols + indices + alerts.filter(\.enabled).map(\.symbol))
        if let selection { wanted.insert(selection) }
        return wanted.sorted().joined(separator: ",")
    }

    /// Keeps the live price streams open, reconnecting if they drop. Runs while the app is in the
    /// foreground. Crypto that Coinbase trades comes from its trade feed; everything else from Yahoo.
    func streamPrices(_ key: String) async {
        let wanted = key.split(separator: ",").map(String.init)
        guard !wanted.isEmpty else { return }
        let crypto = await ExchangeStream.supported(wanted)
        if !crypto.isEmpty, !exchangeSymbols.isSuperset(of: crypto) {
            exchangeSymbols.formUnion(crypto)
            UserDefaults.standard.set(Array(exchangeSymbols), forKey: Self.exchangeKey)
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await Self.keepOpen { try await PriceStream.run(symbols: wanted) { symbol, price in
                    AppStore.shared.tick(symbol, price, fromExchange: false)
                } }
            }
            if !crypto.isEmpty {
                group.addTask {
                    await Self.keepOpen { try await ExchangeStream.run(symbols: crypto) { symbol, price in
                        AppStore.shared.tick(symbol, price, fromExchange: true)
                    } }
                }
            }
        }
    }

    private nonisolated static func keepOpen(_ connect: @escaping () async throws -> Void) async {
        while !Task.isCancelled {
            try? await connect()
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func tick(_ symbol: String, _ price: Double, fromExchange: Bool) {
        let now = Date.now
        if fromExchange {
            lastExchangeTick[symbol] = now
        } else if let last = lastExchangeTick[symbol], now.timeIntervalSince(last) < 30 {
            // Two feeds quote slightly different prices; mixing them would fake crossings.
            return
        }
        lastTick[symbol] = now
        if quotes[symbol]?.price != price { quotes[symbol]?.price = price }
        if fromExchange || !exchangeSymbols.contains(symbol) { evaluate(symbol, price) }
    }

    /// Saves a polled quote. While the stream is live for that stock its price wins, because a
    /// polled price can be a few seconds older and would look like a crossing in the wrong direction.
    private func store(_ quote: Quote) {
        var quote = quote
        if let last = lastTick[quote.symbol], Date.now.timeIntervalSince(last) < 30,
           let live = quotes[quote.symbol]?.price {
            quote.price = live
        }
        quotes[quote.symbol] = quote
        if let price = quote.price, !exchangeSymbols.contains(quote.symbol) { evaluate(quote.symbol, price) }
    }

    private func evaluate(_ symbol: String, _ price: Double) {
        for index in alerts.indices where alerts[index].symbol == symbol {
            var rule = alerts[index]
            let hit: AlertRule.Hit?
            if rule.kind == .price {
                // While the alert server has the price alerts, it sends those notifications.
                guard pushState != .on else { continue }
                hit = rule.check(price: price)
            } else {
                hit = rule.checkDaily(price: price, context: context(for: rule, price: price))
            }
            if let hit { Notifier.shared.post(hit) }
            if rule != alerts[index] { alerts[index] = rule }
        }
    }

    private func context(for rule: AlertRule, price: Double) -> AlertRule.Context {
        let quote = quotes[rule.symbol]
        var context = AlertRule.Context(changePercent: quote?.changePercent, yearHigh: quote?.yearHigh, yearLow: quote?.yearLow)
        if rule.kind == .periodMove, rule.days > 0, let closes = dailyCloses[rule.symbol]?.points {
            // The last close at least `days` ago, but not much older: a halted stock must not
            // be measured over a far longer stretch than asked for.
            let cutoff = Date.now.addingTimeInterval(-Double(rule.days) * 86_400)
            if let base = closes.last(where: { $0.time <= cutoff }),
               cutoff.timeIntervalSince(base.time) <= 7 * 86_400, base.close > 0 {
                context.periodPercent = (price - base.close) / base.close * 100
            }
        }
        if let events = eventDates[rule.symbol] {
            context.earningsDate = events.earnings
            context.dividendDate = events.dividend
        }
        return context
    }

    /// Supplies upcoming earnings and ex-dividend dates for reminder alerts.
    @ObservationIgnored var eventDatesProvider: ((String) async -> (earnings: Date?, dividend: Date?))?
    @ObservationIgnored private var dailyCloses: [String: (points: [PricePoint], fetched: Date)] = [:]
    @ObservationIgnored private var eventDates: [String: (earnings: Date?, dividend: Date?, fetched: Date)] = [:]

    /// Daily history and event dates for the alerts that need them, refreshed every few hours.
    private func loadAlertData() async {
        let fresh: (Date) -> Bool = { Date.now.timeIntervalSince($0) < 6 * 3600 }
        for rule in alerts where rule.enabled {
            switch rule.kind {
            case .periodMove:
                if let cached = dailyCloses[rule.symbol], fresh(cached.fetched) { continue }
                if let history = try? await client.quote(rule.symbol, range: .year) {
                    dailyCloses[rule.symbol] = (history.points, .now)
                }
            case .earnings, .dividend:
                if let cached = eventDates[rule.symbol], fresh(cached.fetched) { continue }
                if let dates = await eventDatesProvider?(rule.symbol) {
                    eventDates[rule.symbol] = (dates.earnings, dates.dividend, .now)
                }
            default:
                continue
            }
        }
    }

    func addAlert(_ rule: AlertRule) {
        var rule = rule
        rule.lastPrice = quotes[rule.symbol]?.price
        alerts.append(rule)
    }

    /// Replaces the alert with the same id. It starts fresh: on, and comparing against the price now.
    func updateAlert(_ rule: AlertRule) {
        var rule = rule
        rule.lastPrice = quotes[rule.symbol]?.price
        if let index = alerts.firstIndex(where: { $0.id == rule.id }) {
            alerts[index] = rule
        } else {
            alerts.append(rule)
        }
    }

    func removeAlert(_ id: UUID) {
        alerts.removeAll { $0.id == id }
    }

    func setAlert(_ id: UUID, enabled: Bool) {
        guard let index = alerts.firstIndex(where: { $0.id == id }) else { return }
        alerts[index].enabled = enabled
        if enabled { alerts[index].lastPrice = quotes[alerts[index].symbol]?.price }
    }

    func add(_ result: SearchResult) {
        guard !symbols.contains(result.symbol) else { return }
        symbols.append(result.symbol)
        Task {
            if let quote = try? await client.quote(result.symbol) { store(quote) }
        }
    }

    func remove(at offsets: IndexSet) {
        let removed = offsets.map { symbols[$0] }
        symbols.remove(atOffsets: offsets)
        if let selection, removed.contains(selection) { self.selection = nil }
    }

    func move(from source: IndexSet, to destination: Int) {
        symbols.move(fromOffsets: source, toOffset: destination)
    }

    func detail(_ symbol: String, range: ChartRange) async throws -> Quote {
        try await client.quote(symbol, range: range)
    }

    func search(_ query: String) async throws -> [SearchResult] { try await client.search(query) }
    func news(_ symbol: String) async throws -> [NewsItem] { try await client.news(symbol) }
}
