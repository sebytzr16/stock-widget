import Foundation

/// Yahoo requests the tools need beyond a plain quote.
@MainActor
enum ToolsMarketData {
    /// How many holdings one calendar visit asks dividend data for, so a rate limit can't stall it.
    static let maxDividendSymbols = 12
    private static let lifetime: TimeInterval = 24 * 3600
    private static var dividendCache: [String: (fetched: Date, history: IncomeDividendHistory)] = [:]

    /// Two years of dividends, enough for a year of payments with margin. Kept for a day.
    static func dividendHistory(_ symbol: String) async -> IncomeDividendHistory? {
        if let cached = dividendCache[symbol], Date.now.timeIntervalSince(cached.fetched) < lifetime { return cached.history }
        let client = YahooClient()
        guard let json = try? await client.get("v8/finance/chart/\(client.enc(symbol))?range=2y&interval=1d&events=div"),
              let history = IncomeCalendar.history(symbol: symbol, chart: json) else { return dividendCache[symbol]?.history }
        dividendCache[symbol] = (.now, history)
        return history
    }

    static func dividendHistories(_ symbols: [String]) async -> [String: IncomeDividendHistory] {
        await withTaskGroup(of: (String, IncomeDividendHistory?).self) { group in
            for symbol in symbols { group.addTask { (symbol, await dividendHistory(symbol)) } }
            var found: [String: IncomeDividendHistory] = [:]
            for await (symbol, history) in group { found[symbol] = history }
            return found
        }
    }

    /// Reported dividend and earnings dates of each symbol, from the fundamentals cache.
    static func knownDates(_ symbols: [String]) async -> [IncomeKnownDates] {
        await withTaskGroup(of: IncomeKnownDates?.self) { group in
            for symbol in symbols {
                group.addTask {
                    guard let snapshot = await FundamentalsStore.shared.load(symbol) else { return nil }
                    return IncomeKnownDates(symbol: symbol, exDate: snapshot.dividends?.exDate.map(ToolsDay.utc),
                                            payDate: snapshot.dividends?.payDate.map(ToolsDay.utc),
                                            earningsDate: snapshot.financials?.nextEarningsDate.map(ToolsDay.utc))
                }
            }
            var found: [IncomeKnownDates] = []
            for await dates in group { if let dates { found.append(dates) } }
            return found.sorted { $0.symbol < $1.symbol }
        }
    }

    /// Closes over one of the compare ranges; empty when the request fails.
    static func closes(_ symbol: String, range: CompareRange) async -> [PricePoint] {
        let client = YahooClient(), query = range.query
        let path = "v8/finance/chart/\(client.enc(symbol))?range=\(query.range)&interval=\(query.interval)&includePrePost=false"
        guard let json = try? await client.get(path) else { return [] }
        return (try? YahooClient.parseChart(json, range: .year))?.points ?? []
    }

    /// Yahoo's instrument type of each symbol in plain words, for the ones it knows.
    static func types(_ symbols: [String]) async -> [String: String] {
        var found: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for symbol in symbols {
                group.addTask { (symbol, await FundamentalsStore.shared.load(symbol)?.type) }
            }
            for await (symbol, type) in group {
                if let type, !type.isEmpty { found[symbol] = typeName(type) }
            }
        }
        return found
    }

    static func typeName(_ type: String) -> String {
        switch type.uppercased() {
        case "EQUITY": "Stock"
        case "ETF": "ETF"
        case "MUTUALFUND": "Fund"
        case "CRYPTOCURRENCY": "Crypto"
        case "CURRENCY": "Currency"
        case "INDEX": "Index"
        case "FUTURE": "Future"
        default: type.capitalized
        }
    }
}

/// Numbers and dates as the tool screens show them.
enum ToolsFormat {
    /// A weight of 0...1 as "12.3%".
    static func share(_ weight: Double?) -> String {
        guard let weight else { return "–" }
        return (weight * 100).formatted(.number.precision(.fractionLength(1))) + "%"
    }

    /// A plain percentage without a sign, e.g. a growth assumption.
    static func rate(_ percent: Double) -> String {
        percent.formatted(.number.precision(.fractionLength(0...2))) + "%"
    }

    static func money(_ value: Double?, _ currency: String) -> String {
        PortfolioFormat.money(Decimal(ledgerPrice: value)?.ledgerRounded(2), currency)
    }

    static func day(_ day: PlanDay) -> String {
        day.date(hour: 12, in: .current).formatted(date: .abbreviated, time: .omitted)
    }
}
