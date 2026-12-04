import SwiftUI
import Observation

/// Which symbols the heatmap shows.
enum HeatmapScope: String, CaseIterable, Identifiable {
    case watchlist, sectors, indices

    var id: String { rawValue }
    var title: String {
        switch self {
        case .watchlist: "Watchlist"
        case .sectors: "Sectors"
        case .indices: "Indices"
        }
    }
}

/// The eleven US market sectors, each followed through its S&P 500 sector fund.
enum HeatmapSectors {
    static let all: [(symbol: String, short: String)] = [
        ("XLK", "Technology"), ("XLF", "Financials"), ("XLV", "Health Care"), ("XLY", "Consumer Discretionary"),
        ("XLC", "Communication"), ("XLI", "Industrials"), ("XLP", "Consumer Staples"), ("XLE", "Energy"),
        ("XLU", "Utilities"), ("XLRE", "Real Estate"), ("XLB", "Materials"),
    ]
}

/// The market group: the indices the Android app offers, with the short names it shows.
enum HeatmapIndices {
    static let all: [(symbol: String, short: String)] = [
        ("^GSPC", "S&P 500"), ("^IXIC", "NASDAQ"), ("^DJI", "Dow"), ("^RUT", "Russell 2000"), ("^VIX", "VIX"),
        ("^GSPTSE", "TSX"), ("^FTSE", "FTSE 100"), ("^GDAXI", "DAX"), ("^FCHI", "CAC 40"),
        ("^STOXX50E", "Euro Stoxx 50"), ("FTSEMIB.MI", "FTSE MIB"), ("^IBEX", "IBEX 35"), ("^N225", "Nikkei"),
        ("^HSI", "Hang Seng"), ("000001.SS", "Shanghai"), ("^BSESN", "Sensex"), ("^NSEI", "Nifty 50"),
        ("^AXJO", "ASX 200"),
    ]

    static func short(_ symbol: String) -> String? { all.first { $0.symbol == symbol }?.short }
}

struct HeatmapEntry: Identifiable, Hashable {
    let symbol: String
    let label: String
    let name: String?
    /// Today's move in percent; nil when there is no quote or previous close.
    let changePercent: Double?
    var id: String { symbol }
}

struct HeatmapTile: Hashable {
    let id: String
    let rect: CGRect
}

/// Squarified treemap (Bruls, Huizing, van Wijk), ported from the Android app. Cells are laid out
/// largest first, keeping each row as square as possible, so equal weights fill any screen shape
/// with an even grid: more columns when wide, more rows when tall.
enum HeatmapLayout {
    static func tiles(_ values: [(id: String, weight: Double)], in size: CGSize) -> [HeatmapTile] {
        guard size.width > 0, size.height > 0 else { return [] }
        let positive = values.filter { $0.weight.isFinite && $0.weight > 0 }
        let total = positive.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return [] }
        let scale = Double(size.width * size.height) / total
        // A stable sort, so equal weights keep the caller's order.
        let cells = positive.enumerated()
            .map { (offset: $0.offset, id: $0.element.id, area: $0.element.weight * scale) }
            .sorted { $0.area != $1.area ? $0.area > $1.area : $0.offset < $1.offset }

        var out: [HeatmapTile] = []
        var x = 0.0, y = 0.0, w = Double(size.width), h = Double(size.height)
        var start = 0
        while start < cells.count {
            let shortSide = min(w, h)
            guard shortSide > 0 else { break }
            var end = start + 1
            var rowArea = cells[start].area
            var best = worst(cells[start..<end].map(\.area), sum: rowArea, shortSide: shortSide)
            while end < cells.count {
                let candidate = rowArea + cells[end].area
                let ratio = worst(cells[start...end].map(\.area), sum: candidate, shortSide: shortSide)
                guard ratio <= best else { break }
                rowArea = candidate
                best = ratio
                end += 1
            }
            let thickness = rowArea / shortSide
            if w >= h {
                // A column of this width, tiles stacked top to bottom.
                var top = y
                for cell in cells[start..<end] {
                    let height = cell.area / thickness
                    out.append(HeatmapTile(id: cell.id, rect: CGRect(x: x, y: top, width: thickness, height: height)))
                    top += height
                }
                x += thickness
                w -= thickness
            } else {
                // A row of this height, tiles placed left to right.
                var left = x
                for cell in cells[start..<end] {
                    let width = cell.area / thickness
                    out.append(HeatmapTile(id: cell.id, rect: CGRect(x: left, y: y, width: width, height: thickness)))
                    left += width
                }
                y += thickness
                h -= thickness
            }
            start = end
        }
        return out
    }

    /// The worst (largest) aspect ratio among tiles sharing a row of `sum` area.
    private static func worst(_ areas: [Double], sum: Double, shortSide: Double) -> Double {
        guard let smallest = areas.min(), let largest = areas.max(), smallest > 0, sum > 0 else { return .greatestFiniteMagnitude }
        let side2 = shortSide * shortSide, sum2 = sum * sum
        return max(side2 * largest / sum2, sum2 / (side2 * smallest))
    }
}

/// Green/red heat colours, ported from the Android app.
enum HeatmapColors {
    /// The move that reaches full colour strength.
    static let fullScalePercent = 3.0

    /// The neutral colour for an unknown or unchanged move, otherwise a blend toward up or down.
    static func fill(_ changePercent: Double?, neutral: Color.Resolved, up: Color.Resolved, down: Color.Resolved) -> Color.Resolved {
        guard let changePercent, changePercent.isFinite, changePercent != 0 else { return neutral }
        let level = min(max(changePercent / fullScalePercent, -1), 1)
        // Even a small move is visible, while the strongest one stays readable.
        let t = Float(0.18 + 0.62 * abs(level))
        let target = level > 0 ? up : down
        return Color.Resolved(red: neutral.red + (target.red - neutral.red) * t,
                              green: neutral.green + (target.green - neutral.green) * t,
                              blue: neutral.blue + (target.blue - neutral.blue) * t)
    }

    /// Black or white, whichever contrasts more with the fill (WCAG contrast ratio).
    static func label(on fill: Color.Resolved) -> Color {
        let l = 0.2126 * Double(fill.linearRed) + 0.7152 * Double(fill.linearGreen) + 0.0722 * Double(fill.linearBlue)
        return (l + 0.05) / 0.05 >= 1.05 / (l + 0.05) ? .black : .white
    }
}

/// Quotes for the index group. Indices the watchlist already tracks come from the app's store.
@MainActor
@Observable
final class HeatmapModel {
    static let lifetime: TimeInterval = 60

    var quotes: [String: Quote] = [:]
    var error: String?
    var isLoading = false
    private var fetchedAt: [HeatmapScope: Date] = [:]

    func loadIndices(force: Bool = false) async { await load(.indices, force: force) }

    /// Loads the quotes of a market group; the watchlist's own quotes come from the app's store.
    func load(_ scope: HeatmapScope, force: Bool = false) async {
        let wanted: [String]
        switch scope {
        case .watchlist: return
        case .sectors: wanted = HeatmapSectors.all.map(\.symbol)
        case .indices: wanted = HeatmapIndices.all.map(\.symbol).filter { AppStore.shared.quotes[$0] == nil }
        }
        if !force, let last = fetchedAt[scope], Date.now.timeIntervalSince(last) < Self.lifetime { return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let found = await YahooClient().quotes(wanted)
        if Task.isCancelled { return }
        if found.isEmpty {
            error = "Couldn't load prices. Check your connection."
        } else {
            quotes.merge(found) { _, new in new }
            error = nil
            fetchedAt[scope] = .now
        }
    }
}

struct HeatmapView: View {
    let model: HeatmapModel
    @State private var scope = HeatmapScope.watchlist
    @Environment(\.self) private var environment

    private var entries: [HeatmapEntry] {
        let store = AppStore.shared
        switch scope {
        case .watchlist:
            var seen = Set<String>()
            return store.symbols.filter { seen.insert($0).inserted }.map { symbol in
                let quote = store.quotes[symbol]
                let short = HeatmapIndices.short(symbol)
                return HeatmapEntry(symbol: symbol,
                                    label: short ?? (symbol.hasPrefix("^") ? String(symbol.dropFirst()) : symbol),
                                    name: short == nil ? quote?.name : nil,
                                    changePercent: quote?.changePercent)
            }
        case .sectors:
            return HeatmapSectors.all.map { sector in
                let quote = store.quotes[sector.symbol] ?? model.quotes[sector.symbol]
                return HeatmapEntry(symbol: sector.symbol, label: sector.short, name: sector.symbol,
                                    changePercent: quote?.changePercent)
            }
        case .indices:
            return HeatmapIndices.all.map { index in
                let quote = store.quotes[index.symbol] ?? model.quotes[index.symbol]
                return HeatmapEntry(symbol: index.symbol, label: index.short, name: nil, changePercent: quote?.changePercent)
            }
        }
    }

    var body: some View {
        let entries = entries
        VStack(alignment: .leading, spacing: 0) {
            Picker("Symbols", selection: $scope) {
                ForEach(HeatmapScope.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            Text("Cells are equal-sized and coloured by today's move. A dash means no price yet.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
            if scope != .watchlist, let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.top, 4)
            }
            if entries.isEmpty {
                ContentUnavailableView("Nothing to show", systemImage: "square.grid.3x3",
                                       description: Text("Add stocks to your watchlist to see them here."))
            } else {
                GeometryReader { proxy in
                    let tiles = HeatmapLayout.tiles(entries.map { (id: $0.symbol, weight: 1) }, in: proxy.size)
                    let bySymbol = Dictionary(entries.map { ($0.symbol, $0) }) { first, _ in first }
                    ZStack(alignment: .topLeading) {
                        ForEach(tiles, id: \.id) { tile in
                            if let entry = bySymbol[tile.id] { cell(entry, tile.rect) }
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }
                .padding(12)
            }
        }
        .task(id: scope) {
            await model.load(scope)
        }
    }

    private func cell(_ entry: HeatmapEntry, _ rect: CGRect) -> some View {
        let fill = HeatmapColors.fill(entry.changePercent,
                                      neutral: Color(.secondarySystemBackground).resolve(in: environment),
                                      up: Color.green.resolve(in: environment),
                                      down: Color.red.resolve(in: environment))
        let change = Format.percent(entry.changePercent)
        return Button {
            AppStore.shared.open(entry.symbol)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.label).font(.caption.weight(.semibold))
                Text(change).font(.caption.monospacedDigit())
                if let name = entry.name, rect.height > 70 {
                    Text(name).font(.caption2).opacity(0.75)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(HeatmapColors.label(on: fill))
            .padding(6)
            .frame(width: max(rect.width - 2, 1), height: max(rect.height - 2, 1), alignment: .topLeading)
            .background(Color(fill), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(entry.label), \(change) today")
        .offset(x: rect.minX + 1, y: rect.minY + 1)
    }
}
