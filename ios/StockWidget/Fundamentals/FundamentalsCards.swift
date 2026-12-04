import Foundation

/// One label/value row. An explanation makes the label tappable for a short description.
struct FundamentalsMetric {
    let label: String
    let value: String
    var explanation: String? = nil
    /// Colors the value green (true) or red (false).
    var signal: Bool? = nil
    var link: URL? = nil

    init(_ term: FundamentalsTerm, _ value: String, signal: Bool? = nil, link: URL? = nil) {
        self.init(label: term.label, value: value, explanation: term.explanation, signal: signal, link: link)
    }

    init(label: String, value: String, explanation: String? = nil, signal: Bool? = nil, link: URL? = nil) {
        self.label = label
        self.value = value
        self.explanation = explanation
        self.signal = signal
        self.link = link
    }
}

enum FundamentalsBlock {
    case metrics([FundamentalsMetric])
    case heading(String)
    case text(String)
    case note(String)
    case insiders([FundamentalsSnapshot.InsiderTransaction], currency: String)
    case chart([FundamentalsSnapshot.Period], caption: String, currency: String)
}

struct FundamentalsCard: Identifiable {
    let kind: FundamentalsCardKind
    let title: String
    var subtitle: String? = nil
    var blocks: [FundamentalsBlock]
    var id: FundamentalsCardKind { kind }
}

/// Every metric the cards can show, with its explanation in one place.
enum FundamentalsTerm {
    case marketCap, enterpriseValue, averageVolume, sharesOutstanding, float, beta, sharesShort, shortRatio
    case sector, industry, website, employees
    case revenue, netIncome, grossProfit, ebitda, epsTrailing, epsForward, peTrailing, peForward
    case grossMargin, operatingMargin, netMargin, cash, debt, freeCashFlow, revenueGrowth, earningsGrowth, nextEarnings
    case dividendYield, dividendRate, dividendFrequency, lastPayment, exDate, payDate, payout
    case consensus, ratingMean, analystCount, targetLow, targetMean, targetHigh
    case insiders, institutions
    case expenseRatio, totalAssets, etfYield
    case circulatingSupply, cryptoVolume

    var label: String {
        switch self {
        case .marketCap: "Market cap"
        case .enterpriseValue: "Enterprise value"
        case .averageVolume: "Average volume (3 months)"
        case .sharesOutstanding: "Shares outstanding"
        case .float: "Float"
        case .beta: "Beta"
        case .sharesShort: "Shares short"
        case .shortRatio: "Short ratio"
        case .sector: "Sector"
        case .industry: "Industry"
        case .website: "Website"
        case .employees: "Employees"
        case .revenue: "Revenue"
        case .netIncome: "Net income"
        case .grossProfit: "Gross profit"
        case .ebitda: "EBITDA"
        case .epsTrailing: "EPS (trailing)"
        case .epsForward: "EPS (forward)"
        case .peTrailing: "P/E (trailing)"
        case .peForward: "P/E (forward)"
        case .grossMargin: "Gross margin"
        case .operatingMargin: "Operating margin"
        case .netMargin: "Net margin"
        case .cash: "Cash"
        case .debt: "Debt"
        case .freeCashFlow: "Free cash flow"
        case .revenueGrowth: "Revenue growth (year over year)"
        case .earningsGrowth: "Earnings growth (year over year)"
        case .nextEarnings: "Next earnings"
        case .dividendYield: "Dividend yield"
        case .dividendRate: "Annual dividend"
        case .dividendFrequency: "Payments"
        case .lastPayment: "Last payment"
        case .exDate: "Ex-dividend date"
        case .payDate: "Payment date"
        case .payout: "Payout ratio"
        case .consensus: "Consensus"
        case .ratingMean: "Analyst rating (1–5)"
        case .analystCount: "Analysts covering"
        case .targetLow: "Target low"
        case .targetMean: "Target mean"
        case .targetHigh: "Target high"
        case .insiders: "Insiders"
        case .institutions: "Institutions"
        case .expenseRatio: "Expense ratio"
        case .totalAssets: "Total assets"
        case .etfYield: "Yield"
        case .circulatingSupply: "Circulating supply"
        case .cryptoVolume: "24-hour volume"
        }
    }

    var explanation: String {
        switch self {
        case .marketCap: "Total market value of the shares outstanding, in the quote currency."
        case .enterpriseValue: "Market cap plus debt minus cash: what buying the whole business could cost."
        case .averageVolume: "Shares traded today. The average uses the last three months."
        case .sharesOutstanding, .float: "Reported by the provider and may lag the latest filing."
        case .beta: "How much the price has moved compared with the market; 1 moves with it."
        case .sharesShort, .shortRatio:
            "Shares sold short, and how many days of average trading it would take to cover them."
        case .sector, .industry, .website, .employees: "As reported by the company to the data provider."
        case .revenue, .netIncome, .grossProfit, .ebitda: "Reported revenue and net income for each period."
        case .epsTrailing, .epsForward:
            "Profit per share: trailing is the last twelve months, forward is an estimate."
        case .peTrailing, .peForward: "Price divided by earnings per share; forward uses estimated earnings."
        case .grossMargin, .operatingMargin, .netMargin:
            "Share of revenue kept at each level: gross, operating, and net."
        case .cash, .debt: "Cash and debt from the latest balance sheet."
        case .freeCashFlow: "Cash left after running and investing in the business."
        case .revenueGrowth, .earningsGrowth: "Change from a year earlier, as reported."
        case .nextEarnings: "The next scheduled report, when the provider knows it."
        case .dividendYield, .dividendRate, .lastPayment, .payout:
            "Dividend per share and the share of earnings paid out; yields depend on the price."
        case .dividendFrequency: "Inferred from the annual rate and the last payment; the company may change it."
        case .exDate, .payDate: "The day a buyer no longer receives the dividend, and the day it is paid."
        case .consensus, .ratingMean, .analystCount: Self.recommendationExplanation
        case .targetLow, .targetMean, .targetHigh: "Analysts' price targets; they are opinions, not promises."
        case .insiders, .institutions: "Share of the company held by insiders and by institutions."
        case .expenseRatio: "Yearly fund cost as a share of assets."
        case .totalAssets: "Everything the fund manages, in the quote currency."
        case .etfYield: "Income paid over the past year as a share of the price."
        case .circulatingSupply, .cryptoVolume:
            "Coins in circulation, their market value, and the volume traded in the last 24 hours."
        }
    }

    static let recommendationExplanation = "The average of analysts' ratings, from 1 (strong buy) to 5 (strong sell)."
}

extension FundamentalsSnapshot {
    /// The cards this instrument can show, in order, leaving out every card Yahoo has no data for.
    var cards: [FundamentalsCard] {
        let instrument = FundamentalsRules.instrument(symbol: symbol, type: type)
        return FundamentalsRules.cards(instrument).compactMap { kind in
            switch kind {
            case .keyStats: keyStatsCard
            case .company: companyCard
            case .financials: financialsCard
            case .dividends: dividendsCard
            case .analysts: analystsCard
            case .ownership: ownershipCard
            case .etf: etfCard
            case .crypto: cryptoCard
            }
        }
    }

    private typealias F = FundamentalsFormat
    private typealias Metric = FundamentalsMetric

    /// Size, trading activity and volatility. Today's volume and the 52-week high and low are
    /// already in the figures above the cards, so they are not repeated here.
    private var keyStatsCard: FundamentalsCard? {
        guard let stats else { return nil }
        let money = F.major(currency)
        var rows: [Metric] = []
        if let v = stats.marketCap { rows.append(Metric(.marketCap, F.compactMoney(v, money))) }
        if let v = stats.enterpriseValue { rows.append(Metric(.enterpriseValue, F.compactMoney(v, money))) }
        if let v = stats.averageVolume3m { rows.append(Metric(.averageVolume, F.count(v))) }
        if let v = stats.sharesOutstanding { rows.append(Metric(.sharesOutstanding, F.count(v))) }
        if let v = stats.floatShares { rows.append(Metric(.float, F.count(v))) }
        if let v = stats.beta { rows.append(Metric(.beta, F.number(v))) }
        if let v = stats.sharesShort { rows.append(Metric(.sharesShort, F.count(v))) }
        if let v = stats.shortRatio { rows.append(Metric(.shortRatio, F.number(v))) }
        return rows.isEmpty ? nil : FundamentalsCard(kind: .keyStats, title: "Key statistics", blocks: [.metrics(rows)])
    }

    private var companyCard: FundamentalsCard? {
        guard let company else { return nil }
        var rows: [Metric] = []
        if let v = company.sector { rows.append(Metric(.sector, v)) }
        if let v = company.industry { rows.append(Metric(.industry, v)) }
        if let v = company.website {
            let url = URL(string: v).flatMap { ["https", "http"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
            rows.append(Metric(.website, Self.shortWebsite(v), link: url))
        }
        if let v = company.employees { rows.append(Metric(.employees, F.number(v, digits: 0))) }
        var blocks: [FundamentalsBlock] = rows.isEmpty ? [] : [.metrics(rows)]
        if let description = company.description { blocks += [.heading("About"), .text(description)] }
        return blocks.isEmpty ? nil : FundamentalsCard(kind: .company, title: "Company", blocks: blocks)
    }

    /// Reported results, valuation ratios and the yearly (or quarterly) revenue and income bars.
    /// Statements are in their own currency, never in the quote's minor unit.
    private var financialsCard: FundamentalsCard? {
        guard let financials else { return nil }
        let statements = statementCurrency, perShare = F.major(currency)
        var rows: [Metric] = []
        if let v = financials.revenue { rows.append(Metric(.revenue, F.compactMoney(v, statements))) }
        if let v = financials.earnings { rows.append(Metric(.netIncome, F.compactMoney(v, statements))) }
        if let v = financials.grossProfit { rows.append(Metric(.grossProfit, F.compactMoney(v, statements))) }
        if let v = financials.ebitda { rows.append(Metric(.ebitda, F.compactMoney(v, statements))) }
        if let v = financials.epsTrailing { rows.append(Metric(.epsTrailing, F.perShare(v, perShare))) }
        if let v = financials.epsForward { rows.append(Metric(.epsForward, F.perShare(v, perShare))) }
        if let v = financials.peTrailing { rows.append(Metric(.peTrailing, F.number(v))) }
        if let v = financials.peForward { rows.append(Metric(.peForward, F.number(v))) }
        if let v = financials.grossMargin { rows.append(Metric(.grossMargin, F.percent(v))) }
        if let v = financials.operatingMargin { rows.append(Metric(.operatingMargin, F.percent(v))) }
        if let v = financials.netMargin { rows.append(Metric(.netMargin, F.percent(v))) }
        if let v = financials.totalCash { rows.append(Metric(.cash, F.compactMoney(v, statements))) }
        if let v = financials.totalDebt { rows.append(Metric(.debt, F.compactMoney(v, statements))) }
        if let v = financials.freeCashFlow { rows.append(Metric(.freeCashFlow, F.compactMoney(v, statements))) }
        if let v = financials.revenueGrowth { rows.append(Metric(.revenueGrowth, F.growth(v), signal: v >= 0)) }
        if let v = financials.earningsGrowth { rows.append(Metric(.earningsGrowth, F.growth(v), signal: v >= 0)) }
        if let v = financials.nextEarningsDate { rows.append(Metric(.nextEarnings, F.day(v))) }

        let yearly = financials.annual.count >= 2
        let periods = Array((yearly ? financials.annual : financials.quarterly).suffix(4))
        var blocks: [FundamentalsBlock] = rows.isEmpty ? [] : [.metrics(rows)]
        if periods.count >= 2 {
            blocks.append(.chart(periods, caption: yearly ? "Yearly revenue and net income" : "Quarterly revenue and net income",
                                 currency: statements))
        }
        return blocks.isEmpty ? nil : FundamentalsCard(kind: .financials, title: "Financials", blocks: blocks)
    }

    private var dividendsCard: FundamentalsCard? {
        guard let dividends else { return nil }
        var rows: [Metric] = []
        if let v = dividends.yield { rows.append(Metric(.dividendYield, F.percent(v))) }
        if let v = dividends.rate { rows.append(Metric(.dividendRate, F.perShare(v, currency))) }
        if let v = Self.frequencyLabel(dividends.frequency) { rows.append(Metric(.dividendFrequency, v)) }
        if let v = dividends.lastPayment { rows.append(Metric(.lastPayment, F.perShare(v, currency))) }
        if let v = dividends.exDate { rows.append(Metric(.exDate, F.day(v, utc: true))) }
        if let v = dividends.payDate { rows.append(Metric(.payDate, F.day(v, utc: true))) }
        if let v = dividends.payoutRatio { rows.append(Metric(.payout, F.percent(v))) }
        return rows.isEmpty ? nil : FundamentalsCard(kind: .dividends, title: "Dividends", blocks: [.metrics(rows)])
    }

    /// Analyst consensus and price targets, always labelled as opinions rather than advice.
    private var analystsCard: FundamentalsCard? {
        guard let analysts else { return nil }
        var rows: [Metric] = []
        if let v = analysts.recommendationKey.flatMap(Self.recommendationLabel) { rows.append(Metric(.consensus, v)) }
        if let v = analysts.recommendationMean { rows.append(Metric(.ratingMean, F.number(v))) }
        if let v = analysts.count { rows.append(Metric(.analystCount, "\(v)")) }
        if let v = analysts.targetLow { rows.append(Metric(.targetLow, F.perShare(v, currency))) }
        if let v = analysts.targetMean { rows.append(Metric(.targetMean, F.perShare(v, currency))) }
        if let v = analysts.targetHigh { rows.append(Metric(.targetHigh, F.perShare(v, currency))) }
        // Zero is a real answer here ("no analyst says sell"), so it is shown.
        let ratings = [("Strong buy", analysts.strongBuy), ("Buy", analysts.buy), ("Hold", analysts.hold),
                       ("Sell", analysts.sell), ("Strong sell", analysts.strongSell)]
        for (label, count) in ratings {
            if let count {
                rows.append(Metric(label: label, value: "\(count)", explanation: FundamentalsTerm.recommendationExplanation))
            }
        }
        return rows.isEmpty ? nil : FundamentalsCard(kind: .analysts, title: "Analysts",
                                                     subtitle: "Analyst opinions, not advice", blocks: [.metrics(rows)])
    }

    private var ownershipCard: FundamentalsCard? {
        var rows: [Metric] = []
        if let v = ownership?.insiders { rows.append(Metric(.insiders, F.percent(v))) }
        if let v = ownership?.institutions { rows.append(Metric(.institutions, F.percent(v))) }
        var blocks: [FundamentalsBlock] = rows.isEmpty ? [] : [.metrics(rows)]
        if !insiderTransactions.isEmpty {
            blocks += [.heading("Recent insider transactions"),
                       .insiders(Array(insiderTransactions.prefix(6)), currency: F.major(currency)),
                       .note("Source: \(InsiderTransaction.source)")]
        }
        return blocks.isEmpty ? nil : FundamentalsCard(kind: .ownership, title: "Ownership & insiders", blocks: blocks)
    }

    /// Fund facts: cost, size, yield, and the largest positions and sectors.
    private var etfCard: FundamentalsCard? {
        guard let etf else { return nil }
        var rows: [Metric] = []
        if let v = etf.expenseRatio { rows.append(Metric(.expenseRatio, F.percent(v))) }
        if let v = etf.totalAssets { rows.append(Metric(.totalAssets, F.compactMoney(v, statementCurrency))) }
        if let v = etf.yield { rows.append(Metric(.etfYield, F.percent(v))) }
        let holdings = etf.topHoldings.prefix(8).map { holding in
            Metric(label: holding.name.map { "\(holding.symbol) · \($0)" } ?? holding.symbol, value: F.percent(holding.weight),
                   explanation: "The fund's largest positions and their weights.")
        }
        let sectors = etf.sectorWeights.prefix(6).map { sector in
            Metric(label: sector.sector.replacingOccurrences(of: "_", with: " ").capitalized, value: F.percent(sector.weight),
                   explanation: "How the fund spreads its positions across sectors.")
        }
        var blocks: [FundamentalsBlock] = rows.isEmpty ? [] : [.metrics(rows)]
        if !holdings.isEmpty { blocks += [.heading("Top holdings"), .metrics(holdings)] }
        if !sectors.isEmpty { blocks += [.heading("Sectors"), .metrics(sectors)] }
        return blocks.isEmpty ? nil : FundamentalsCard(kind: .etf, title: "Fund facts", blocks: blocks)
    }

    private var cryptoCard: FundamentalsCard? {
        guard let crypto else { return nil }
        let money = F.major(currency)
        var rows: [Metric] = []
        if let v = crypto.circulatingSupply { rows.append(Metric(.circulatingSupply, F.count(v.rounded(.towardZero)))) }
        // The market cap is already in the key statistics card when Yahoo reports it there.
        if stats?.marketCap == nil, let v = crypto.marketCap { rows.append(Metric(.marketCap, F.compactMoney(v, money))) }
        if let v = crypto.volume24h { rows.append(Metric(.cryptoVolume, F.compactMoney(v, money))) }
        return rows.isEmpty ? nil : FundamentalsCard(kind: .crypto, title: "Crypto", blocks: [.metrics(rows)])
    }

    private static func shortWebsite(_ url: String) -> String {
        var text = url
        for prefix in ["https://", "http://", "www."] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    private static func frequencyLabel(_ frequency: FundamentalsDividendFrequency) -> String? {
        switch frequency {
        case .annual: "Yearly"
        case .semiannual: "Twice a year"
        case .quarterly: "Quarterly"
        case .monthly: "Monthly"
        case .unknown: nil
        }
    }

    private static func recommendationLabel(_ key: String) -> String? {
        switch key.lowercased().replacingOccurrences(of: "_", with: "") {
        case "strongbuy": "Strong buy"
        case "buy", "outperform": "Buy"
        case "hold", "neutral": "Hold"
        case "underperform", "sell": "Sell"
        case "strongsell": "Strong sell"
        default: nil
        }
    }
}
