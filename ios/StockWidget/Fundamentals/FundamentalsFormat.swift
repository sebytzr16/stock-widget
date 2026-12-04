import Foundation

/// Number formatting for the cards. `currency` is a quote currency and may be a minor unit such
/// as GBp; statements use `FundamentalsSnapshot.statementCurrency`, which is always major.
enum FundamentalsFormat {
    /// The major unit of a quote currency: "GBp" becomes "GBP".
    static func major(_ currency: String) -> String { FundamentalsCurrency.unit(currency).major }

    /// A large amount in its currency: "$3.21T", "412.5B SEK".
    static func compactMoney(_ value: Double, _ currency: String) -> String {
        let unit = FundamentalsCurrency.unit(currency)
        return money(Format.compact(abs(value * unit.factor)), negative: value < 0, code: unit.major)
    }

    /// A per-share amount in the currency it is quoted in: "$1.08", "182.50p".
    static func perShare(_ value: Double, _ currency: String) -> String {
        let unit = FundamentalsCurrency.unit(currency)
        let amount = Format.price(abs(value))
        if let suffix = unit.suffix { return (value < 0 ? "-" : "") + amount + suffix }
        return money(amount, negative: value < 0, code: unit.major)
    }

    /// A count of shares, coins or people: "15.3B".
    static func count(_ value: Double) -> String { Format.compact(value) }

    static func number(_ value: Double, digits: Int = 2) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    /// A ratio, margin or weight as a percentage: "46.21%".
    static func percent(_ fraction: Double?) -> String {
        guard let fraction, fraction.isFinite else { return "–" }
        return number(fraction * 100) + "%"
    }

    /// A change such as revenue growth, always signed: "+6.10%".
    static func growth(_ fraction: Double) -> String { Format.percent(fraction * 100) }

    /// A price range, low first whatever order the two ends arrive in. Nil when both are missing.
    static func range(_ low: Double?, _ high: Double?, _ currency: String) -> String? {
        switch (low, high) {
        case let (a?, b?): "\(perShare(min(a, b), currency)) – \(perShare(max(a, b), currency))"
        case let (a?, nil): perShare(a, currency)
        case let (nil, b?): perShare(b, currency)
        case (nil, nil): nil
        }
    }

    /// A calendar day, e.g. "9 Sep 2026". Yahoo stamps dividend and filing days at midnight UTC,
    /// so those are read in UTC; otherwise they would show a day early west of Greenwich.
    static func day(_ date: Date, utc: Bool = false) -> String {
        var style = Date.FormatStyle.dateTime.day().month(.abbreviated).year()
        if utc, let zone = TimeZone(identifier: "UTC") { style.timeZone = zone }
        return date.formatted(style)
    }

    private static func money(_ amount: String, negative: Bool, code: String) -> String {
        let sign = negative ? "-" : ""
        guard !code.isEmpty else { return sign + amount }
        guard let symbol = FundamentalsCurrency.symbol(code) else { return "\(sign)\(amount) \(code)" }
        return FundamentalsCurrency.suffixed.contains(code) ? "\(sign)\(amount) \(symbol)" : sign + symbol + amount
    }
}
