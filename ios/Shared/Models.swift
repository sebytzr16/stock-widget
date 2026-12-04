import Foundation

struct PricePoint: Identifiable, Hashable {
    let time: Date
    var close: Double
    var open: Double? = nil
    var high: Double? = nil
    var low: Double? = nil
    var volume: Double? = nil
    var id: Date { time }
}

struct Quote: Hashable {
    var symbol: String
    var name: String
    var currency: String
    var exchange: String
    var price: Double?
    var previousClose: Double?
    var open: Double?
    var dayHigh: Double?
    var dayLow: Double?
    var volume: Double?
    var yearHigh: Double?
    var yearLow: Double?
    var points: [PricePoint]

    var change: Double? {
        guard let price, let previousClose else { return nil }
        return price - previousClose
    }

    var changePercent: Double? {
        guard let change, let previousClose, previousClose != 0 else { return nil }
        return change / previousClose * 100
    }
}

struct SearchResult: Identifiable, Hashable {
    let symbol: String
    let name: String
    let exchange: String
    let type: String
    var id: String { symbol }
}

struct NewsItem: Identifiable, Hashable {
    let id: String
    let title: String
    let publisher: String
    let link: URL
    let time: Date
}

enum ChartRange: String, CaseIterable, Identifiable {
    case day = "1D", week = "5D", month = "1M", halfYear = "6M", year = "1Y", fiveYears = "5Y"
    var id: String { rawValue }

    var query: (range: String, interval: String) {
        switch self {
        case .day: ("1d", "5m")
        case .week: ("5d", "30m")
        case .month: ("1mo", "1d")
        case .halfYear: ("6mo", "1d")
        case .year: ("1y", "1d")
        case .fiveYears: ("5y", "1wk")
        }
    }
}

enum Format {
    static func price(_ value: Double?) -> String {
        guard let value else { return "–" }
        let digits = abs(value) < 1 ? 4 : 2
        return value.formatted(.number.precision(.fractionLength(digits)))
    }

    /// An alert level: no forced decimals, so 60000 reads "60,000".
    static func level(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...4)))
    }

    static func signed(_ value: Double?) -> String {
        guard let value else { return "–" }
        let digits = abs(value) < 1 ? 4 : 2
        return value.formatted(.number.precision(.fractionLength(digits)).sign(strategy: .always()))
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return "–" }
        return value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always())) + "%"
    }

    static func compact(_ value: Double?) -> String {
        guard let value else { return "–" }
        return value.formatted(.number.notation(.compactName).precision(.fractionLength(0...2)))
    }
}
