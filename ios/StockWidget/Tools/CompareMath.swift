import Foundation

/// The chart ranges the compare tool offers, as Yahoo's range and bar size.
enum CompareRange: String, CaseIterable, Identifiable {
    case threeMonths = "3M", year = "1Y", fiveYears = "5Y", max = "Max"
    var id: String { rawValue }

    var query: (range: String, interval: String) {
        switch self {
        case .threeMonths: ("3mo", "1d")
        case .year: ("1y", "1d")
        case .fiveYears: ("5y", "1wk")
        case .max: ("max", "1mo")
        }
    }
}

/// A percent-change series that keeps the time of every point, so stocks whose history starts
/// on different dates share one time axis.
struct CompareNormalizedSeries: Hashable {
    var percent: [Double]
    var times: [Date]
}

enum CompareSeries {
    static let maxSymbols = 4

    /// Percent change from the first usable close, or nil when there is nothing to plot.
    static func normalize(_ points: [PricePoint]) -> CompareNormalizedSeries? {
        let valid = points.filter { $0.close.isFinite && $0.close > 0 }.sorted { $0.time < $1.time }
        guard valid.count >= 2 else { return nil }
        let first = valid[0].close
        return CompareNormalizedSeries(percent: valid.map { ($0.close / first - 1) * 100 }, times: valid.map(\.time))
    }

    /// Adds or removes a symbol; a fifth symbol is ignored.
    static func toggling(_ symbol: String, in selected: [String]) -> [String] {
        let upper = symbol.uppercased()
        if selected.contains(upper) { return selected.filter { $0 != upper } }
        return selected.count >= maxSymbols ? selected : selected + [upper]
    }
}
