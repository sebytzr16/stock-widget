import Foundation

/// Parses Yahoo's v10 quoteSummary payload. Values arrive as `{raw, fmt}` objects, plain numbers
/// or not at all; a missing value stays nil.
enum FundamentalsParser {
    /// The modules one quoteSummary request asks for.
    static let modules = "price,summaryDetail,defaultKeyStatistics,assetProfile,financialData,earnings," +
        "calendarEvents,recommendationTrend,majorHoldersBreakdown,insiderTransactions,topHoldings,fundProfile"

    private typealias Object = [String: Any]

    /// Nil when Yahoo answers with an error block or no result (a refused or unknown symbol).
    static func parse(_ data: Data, symbol: String, now: Date = Date()) -> FundamentalsSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              let summary = root["quoteSummary"] as? Object,
              !(summary["error"] is Object),
              let result = (summary["result"] as? [Any])?.first as? Object else { return nil }

        func module(_ name: String) -> Object? { result[name] as? Object }
        let price = module("price")
        let detail = module("summaryDetail")
        let keys = module("defaultKeyStatistics")
        let financial = module("financialData")
        let earnings = module("earnings")
        let calendar = module("calendarEvents")

        let financialCurrency = text(financial, "financialCurrency") ?? text(earnings, "financialCurrency") ?? ""
        return FundamentalsSnapshot(
            symbol: symbol,
            fetchedAt: now,
            currency: text(price, "currency") ?? text(detail, "currency") ?? financialCurrency,
            financialCurrency: financialCurrency,
            type: text(price, "quoteType") ?? "",
            stats: stats(price, detail, keys),
            company: company(module("assetProfile")),
            financials: financials(financial, keys, detail, earnings,
                                   nextEarnings: nextEarningsDate(earnings) ?? nextEarningsDate(calendar)),
            dividends: dividends(detail, keys, calendar),
            analysts: analysts(financial, module("recommendationTrend")),
            ownership: ownership(module("majorHoldersBreakdown"), keys),
            insiderTransactions: insiderTransactions(module("insiderTransactions")),
            etf: etf(detail, keys, module("topHoldings"), module("fundProfile")),
            crypto: crypto(price, detail)
        )
    }

    private static func stats(_ price: Object?, _ detail: Object?, _ keys: Object?) -> FundamentalsSnapshot.Stats? {
        let stats = FundamentalsSnapshot.Stats(
            marketCap: raw(price, "marketCap") ?? raw(detail, "marketCap"),
            enterpriseValue: raw(keys, "enterpriseValue"),
            volume: count(detail, "volume"),
            averageVolume3m: count(detail, "averageVolume"),
            sharesOutstanding: count(keys, "sharesOutstanding") ?? count(price, "sharesOutstanding"),
            floatShares: count(keys, "floatShares"),
            beta: raw(detail, "beta") ?? raw(keys, "beta"),
            sharesShort: count(keys, "sharesShort"),
            shortRatio: raw(keys, "shortRatio"),
            week52High: raw(detail, "fiftyTwoWeekHigh"),
            week52Low: raw(detail, "fiftyTwoWeekLow")
        )
        return stats == FundamentalsSnapshot.Stats() ? nil : stats
    }

    private static func company(_ profile: Object?) -> FundamentalsSnapshot.Company? {
        let company = FundamentalsSnapshot.Company(
            description: text(profile, "longBusinessSummary"),
            sector: text(profile, "sector"),
            industry: text(profile, "industry"),
            website: text(profile, "website"),
            employees: count(profile, "fullTimeEmployees")
        )
        return company == FundamentalsSnapshot.Company() ? nil : company
    }

    private static func financials(_ financial: Object?, _ keys: Object?, _ detail: Object?, _ earnings: Object?,
                                   nextEarnings: Date?) -> FundamentalsSnapshot.Financials? {
        let financials = FundamentalsSnapshot.Financials(
            revenue: raw(financial, "totalRevenue"),
            earnings: raw(keys, "netIncomeToCommon"),
            grossProfit: raw(financial, "grossProfits"),
            ebitda: raw(financial, "ebitda"),
            epsTrailing: raw(keys, "trailingEps"),
            epsForward: raw(keys, "forwardEps"),
            peTrailing: raw(detail, "trailingPE"),
            peForward: raw(detail, "forwardPE"),
            grossMargin: raw(financial, "grossMargins"),
            operatingMargin: raw(financial, "operatingMargins"),
            netMargin: raw(financial, "profitMargins"),
            totalCash: raw(financial, "totalCash"),
            totalDebt: raw(financial, "totalDebt"),
            freeCashFlow: raw(financial, "freeCashflow"),
            revenueGrowth: raw(financial, "revenueGrowth"),
            earningsGrowth: raw(financial, "earningsGrowth"),
            nextEarningsDate: nextEarnings,
            quarterly: periods(earnings, "quarterly"),
            annual: periods(earnings, "yearly")
        )
        return financials == FundamentalsSnapshot.Financials() ? nil : financials
    }

    private static func periods(_ earnings: Object?, _ key: String) -> [FundamentalsSnapshot.Period] {
        let chart = (earnings?["financialsChart"] as? Object)?[key] as? [Any] ?? []
        return chart.compactMap { entry in
            guard let item = entry as? Object else { return nil }
            let revenue = raw(item, "revenue"), earnings = raw(item, "earnings")
            if revenue == nil && earnings == nil { return nil }
            // Yearly labels arrive as numbers (2023), quarterly ones as text ("1Q2024").
            return FundamentalsSnapshot.Period(label: text(item, "date") ?? "", revenue: revenue, earnings: earnings)
        }
    }

    private static func dividends(_ detail: Object?, _ keys: Object?, _ calendar: Object?) -> FundamentalsSnapshot.Dividends? {
        let rate = raw(detail, "dividendRate") ?? raw(detail, "trailingAnnualDividendRate")
        let lastPayment = raw(keys, "lastDividendValue")
        let dividends = FundamentalsSnapshot.Dividends(
            yield: raw(detail, "dividendYield"),
            rate: rate,
            frequency: FundamentalsRules.frequency(annualRate: rate, lastPayment: lastPayment),
            lastPayment: lastPayment,
            exDate: date(detail, "exDividendDate") ?? date(calendar, "exDividendDate"),
            payDate: date(calendar, "dividendDate") ?? date(detail, "dividendDate"),
            payoutRatio: raw(detail, "payoutRatio")
        )
        return dividends == FundamentalsSnapshot.Dividends() ? nil : dividends
    }

    private static func analysts(_ financial: Object?, _ trend: Object?) -> FundamentalsSnapshot.Analysts? {
        let current = (trend?["trend"] as? [Any])?.first as? Object
        func whole(_ o: Object?, _ key: String) -> Int? { raw(o, key).flatMap { Int(exactly: $0.rounded(.towardZero)) } }
        let analysts = FundamentalsSnapshot.Analysts(
            recommendationMean: raw(financial, "recommendationMean"),
            recommendationKey: text(financial, "recommendationKey"),
            count: whole(financial, "numberOfAnalystOpinions"),
            targetLow: raw(financial, "targetLowPrice"),
            targetMean: raw(financial, "targetMeanPrice"),
            targetHigh: raw(financial, "targetHighPrice"),
            strongBuy: whole(current, "strongBuy"),
            buy: whole(current, "buy"),
            hold: whole(current, "hold"),
            sell: whole(current, "sell"),
            strongSell: whole(current, "strongSell")
        )
        return analysts == FundamentalsSnapshot.Analysts() ? nil : analysts
    }

    private static func ownership(_ holders: Object?, _ keys: Object?) -> FundamentalsSnapshot.Ownership? {
        let insiders = raw(holders, "insidersPercentHeld") ?? raw(keys, "heldPercentInsiders")
        let institutions = raw(holders, "institutionsPercentHeld") ?? raw(keys, "heldPercentInstitutions")
        if insiders == nil && institutions == nil { return nil }
        return FundamentalsSnapshot.Ownership(insiders: insiders, institutions: institutions)
    }

    private static func insiderTransactions(_ insider: Object?) -> [FundamentalsSnapshot.InsiderTransaction] {
        (insider?["transactions"] as? [Any] ?? []).compactMap { entry in
            // Yahoo sends filerName/filerRelation/transactionText; the shorter names are older payloads.
            guard let item = entry as? Object, let name = text(item, "filerName") ?? text(item, "name") else { return nil }
            return FundamentalsSnapshot.InsiderTransaction(
                name: name,
                relation: text(item, "filerRelation") ?? text(item, "position") ?? text(item, "relationship"),
                date: date(item, "startDate") ?? date(item, "latestTransDate"),
                shares: count(item, "shares"),
                value: raw(item, "value"),
                text: text(item, "transactionText") ?? text(item, "text") ?? text(item, "transactionDescription")
            )
        }
    }

    private static func etf(_ detail: Object?, _ keys: Object?, _ top: Object?, _ fund: Object?) -> FundamentalsSnapshot.Etf? {
        let assets = raw(keys, "totalAssets")
        // Fund facts only exist for funds; a dividend yield on its own is not evidence of one.
        if fund == nil && top == nil && assets == nil { return nil }
        let fees = fund?["feesExpensesInvestment"] as? Object
        let holdings: [FundamentalsSnapshot.HoldingWeight] = (top?["holdings"] as? [Any] ?? []).compactMap { entry in
            guard let item = entry as? Object, let symbol = text(item, "symbol") else { return nil }
            return .init(symbol: symbol, name: text(item, "holdingName"), weight: raw(item, "holdingPercent"))
        }
        // Each sector weight is an object with a single sector key, e.g. {"technology": {"raw": 0.3}}.
        let sectors: [FundamentalsSnapshot.SectorWeight] = (top?["sectorWeightings"] as? [Any] ?? []).compactMap { entry in
            guard let item = entry as? Object,
                  let sector = item.keys.sorted().first(where: { item[$0] is Object }) ?? item.keys.sorted().first
            else { return nil }
            return .init(sector: sector, weight: raw(item, sector))
        }
        return FundamentalsSnapshot.Etf(
            expenseRatio: raw(fees, "netExpRatio") ?? raw(fees, "annualReportExpenseRatio") ?? raw(fees, "grossExpRatio"),
            totalAssets: assets,
            yield: raw(detail, "yield") ?? raw(detail, "dividendYield") ?? raw(detail, "trailingAnnualDividendYield"),
            topHoldings: holdings,
            sectorWeights: sectors.sorted { ($0.weight ?? -.infinity) > ($1.weight ?? -.infinity) }
        )
    }

    private static func crypto(_ price: Object?, _ detail: Object?) -> FundamentalsSnapshot.Crypto? {
        let supply = raw(detail, "circulatingSupply")
        let volume = raw(detail, "volume24Hr")
        // Every instrument has a market cap; supply or a 24-hour volume only appears for coins.
        if supply == nil && volume == nil { return nil }
        return FundamentalsSnapshot.Crypto(circulatingSupply: supply,
                                           marketCap: raw(detail, "marketCap") ?? raw(price, "marketCap"),
                                           volume24h: volume)
    }

    /// The earliest earnings date Yahoo lists in an `earnings` or `calendarEvents` module.
    private static func nextEarningsDate(_ module: Object?) -> Date? {
        let fromChart = (module?["earningsChart"] as? Object)?["earningsDate"] as? [Any] ?? []
        let fromCalendar = (module?["earnings"] as? Object)?["earningsDate"] as? [Any] ?? []
        return (fromChart + fromCalendar).compactMap(epoch).min()
    }

    private static func number(_ value: Any?) -> Double? {
        let candidate = (value as? Object).map { $0["raw"] } ?? value
        // JSON true/false also bridge to NSNumber; they are never amounts.
        guard let n = candidate as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    private static func epoch(_ value: Any?) -> Date? {
        guard let seconds = number(value), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private static func raw(_ o: Object?, _ key: String) -> Double? { number(o?[key]) }

    /// A whole count (shares, people); zero and below mean "not reported".
    private static func count(_ o: Object?, _ key: String) -> Double? {
        guard let value = raw(o, key)?.rounded(.towardZero), value > 0 else { return nil }
        return value
    }

    private static func date(_ o: Object?, _ key: String) -> Date? { epoch(o?[key]) }

    private static func text(_ o: Object?, _ key: String) -> String? {
        let value: String?
        switch o?[key] {
        case let string as String: value = string
        case let n as NSNumber: value = n.stringValue
        default: value = nil
        }
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}
