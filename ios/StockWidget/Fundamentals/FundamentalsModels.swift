import Foundation

/// Fundamentals for one symbol, from Yahoo's quoteSummary. A value Yahoo leaves out stays nil and
/// its row is not shown, never a zero. Prices are in `currency`, statements in
/// `statementCurrency`; ratios and margins are fractions (0.0052 is 0.52%).
struct FundamentalsSnapshot: Codable, Equatable {
    var symbol: String
    var fetchedAt: Date
    var currency = ""
    /// The currency the statements are reported in. Yahoo may quote the price in a minor unit
    /// (GBp, ZAc, ILA) while the statements stay in the major one.
    var financialCurrency = ""
    /// Yahoo's quote type (EQUITY, ETF, CRYPTOCURRENCY, ...).
    var type = ""
    var stats: Stats?
    var company: Company?
    var financials: Financials?
    var dividends: Dividends?
    var analysts: Analysts?
    var ownership: Ownership?
    var insiderTransactions: [InsiderTransaction] = []
    var etf: Etf?
    var crypto: Crypto?

    struct Stats: Codable, Equatable {
        var marketCap: Double?
        var enterpriseValue: Double?
        var volume: Double?
        var averageVolume3m: Double?
        var sharesOutstanding: Double?
        var floatShares: Double?
        var beta: Double?
        var sharesShort: Double?
        var shortRatio: Double?
        var week52High: Double?
        var week52Low: Double?
    }

    struct Company: Codable, Equatable {
        var description: String?
        var sector: String?
        var industry: String?
        var website: String?
        var employees: Double?
    }

    struct Financials: Codable, Equatable {
        var revenue: Double?
        var earnings: Double?
        var grossProfit: Double?
        var ebitda: Double?
        var epsTrailing: Double?
        var epsForward: Double?
        var peTrailing: Double?
        var peForward: Double?
        var grossMargin: Double?
        var operatingMargin: Double?
        var netMargin: Double?
        var totalCash: Double?
        var totalDebt: Double?
        var freeCashFlow: Double?
        var revenueGrowth: Double?
        var earningsGrowth: Double?
        var nextEarningsDate: Date?
        var quarterly: [Period] = []
        var annual: [Period] = []
    }

    /// One reported period: a label ("2023", "1Q2024") and its figures in the statement currency.
    struct Period: Codable, Equatable {
        var label: String
        var revenue: Double?
        var earnings: Double?
    }

    struct Dividends: Codable, Equatable {
        var yield: Double?
        /// Money per share per year.
        var rate: Double?
        var frequency: FundamentalsDividendFrequency = .unknown
        var lastPayment: Double?
        var exDate: Date?
        var payDate: Date?
        var payoutRatio: Double?
    }

    struct Analysts: Codable, Equatable {
        /// 1 is a strong buy, 5 a strong sell.
        var recommendationMean: Double?
        var recommendationKey: String?
        var count: Int?
        var targetLow: Double?
        var targetMean: Double?
        var targetHigh: Double?
        var strongBuy: Int?
        var buy: Int?
        var hold: Int?
        var sell: Int?
        var strongSell: Int?
    }

    struct Ownership: Codable, Equatable {
        var insiders: Double?
        var institutions: Double?
    }

    struct InsiderTransaction: Codable, Equatable {
        /// Yahoo relays these from SEC Form 4.
        static let source = "Yahoo/SEC Form 4"
        var name: String
        var relation: String?
        var date: Date?
        var shares: Double?
        var value: Double?
        var text: String?
    }

    struct Etf: Codable, Equatable {
        var expenseRatio: Double?
        var totalAssets: Double?
        var yield: Double?
        var topHoldings: [HoldingWeight] = []
        var sectorWeights: [SectorWeight] = []
    }

    struct HoldingWeight: Codable, Equatable {
        var symbol: String
        var name: String?
        var weight: Double?
    }

    struct SectorWeight: Codable, Equatable {
        var sector: String
        var weight: Double?
    }

    struct Crypto: Codable, Equatable {
        var circulatingSupply: Double?
        var marketCap: Double?
        var volume24h: Double?
    }

    /// Statements are always reported in a major unit: Yahoo's financial currency when it knows
    /// it, otherwise the quote currency with its minor unit resolved (GBp to GBP).
    var statementCurrency: String {
        FundamentalsCurrency.unit(financialCurrency.isEmpty ? currency : financialCurrency).major
    }
}

/// Dividend cadence, inferred from the annual rate and the last cash payment.
enum FundamentalsDividendFrequency: String, Codable {
    case annual, semiannual, quarterly, monthly, unknown
}

enum FundamentalsInstrument {
    case equity, etf, index, crypto, currency, future, other
}

/// The cards the section can show. A card still hides when Yahoo has nothing for it.
enum FundamentalsCardKind: Hashable {
    case keyStats, company, financials, dividends, analysts, ownership, etf, crypto
}

enum FundamentalsRules {
    /// How long a fetched snapshot stays fresh; an older one still shows, marked as old.
    static let cacheLifetime: TimeInterval = 24 * 3600

    static func instrument(symbol: String, type: String) -> FundamentalsInstrument {
        switch type.uppercased() {
        case "CRYPTOCURRENCY": return .crypto
        case "ETF", "MUTUALFUND": return .etf
        default: break
        }
        if type.uppercased() == "INDEX" || symbol.hasPrefix("^") { return .index }
        if type.uppercased() == "CURRENCY" || symbol.hasSuffix("=X") { return .currency }
        switch type.uppercased() {
        case "FUTURE": return .future
        case "EQUITY": return .equity
        default: return .other
        }
    }

    static func cards(_ kind: FundamentalsInstrument) -> [FundamentalsCardKind] {
        switch kind {
        case .equity: [.keyStats, .company, .financials, .dividends, .analysts, .ownership]
        case .etf: [.keyStats, .etf, .dividends]
        case .crypto: [.keyStats, .crypto]
        case .index, .currency, .future, .other: [.keyStats]
        }
    }

    static func isStale(_ snapshot: FundamentalsSnapshot, now: Date = Date()) -> Bool {
        now.timeIntervalSince(snapshot.fetchedAt) > cacheLifetime
    }

    static func frequency(annualRate: Double?, lastPayment: Double?) -> FundamentalsDividendFrequency {
        guard let annualRate, let lastPayment, annualRate.isFinite, lastPayment.isFinite,
              annualRate > 0, lastPayment > 0 else { return .unknown }
        switch (annualRate / lastPayment).rounded() {
        case 1: return .annual
        case 2: return .semiannual
        case 4: return .quarterly
        case 12: return .monthly
        default: return .unknown
        }
    }
}

/// Currency symbols and the minor units Yahoo quotes some markets in: London in pence ("GBp"),
/// Johannesburg in cents ("ZAc"), Tel Aviv in agorot ("ILA"), each 1/100 of the major unit.
enum FundamentalsCurrency {
    struct Unit {
        let major: String
        let factor: Double
        let suffix: String?
    }

    static func unit(_ code: String) -> Unit {
        switch code {
        case "GBp", "GBX": Unit(major: "GBP", factor: 0.01, suffix: "p")
        case "ZAc", "ZAC": Unit(major: "ZAR", factor: 0.01, suffix: "c")
        case "ILA": Unit(major: "ILS", factor: 0.01, suffix: " ag.")
        default: Unit(major: code.uppercased(), factor: 1, suffix: nil)
        }
    }

    static func symbol(_ code: String) -> String? { symbols[code.uppercased()] }

    /// Currencies whose symbol goes after the amount, e.g. "1,234.50 kr".
    static let suffixed: Set = ["SEK", "NOK", "DKK", "PLN", "CZK", "HUF"]

    private static let symbols = [
        "USD": "$", "EUR": "€", "GBP": "£", "JPY": "¥", "CNY": "CN¥",
        "HKD": "HK$", "AUD": "A$", "CAD": "CA$", "NZD": "NZ$", "SGD": "S$",
        "INR": "₹", "KRW": "₩", "BRL": "R$", "RUB": "₽", "ZAR": "R",
        "TRY": "₺", "TWD": "NT$", "THB": "฿", "MXN": "MX$", "ILS": "₪",
        "PHP": "₱", "VND": "₫", "NGN": "₦", "UAH": "₴", "CHF": "CHF",
        "SEK": "kr", "NOK": "kr", "DKK": "kr", "PLN": "zł", "CZK": "Kč",
        "HUF": "Ft",
    ]
}
