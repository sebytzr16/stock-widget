import AppIntents
import WidgetKit

struct StockEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Stock"
    static var defaultQuery = StockQuery()

    let id: String
    var name = ""

    var displayRepresentation: DisplayRepresentation {
        name.isEmpty ? DisplayRepresentation(title: "\(id)") : DisplayRepresentation(title: "\(id)", subtitle: "\(name)")
    }
}

/// Offers the watchlist first, and searches Yahoo for anything typed.
struct StockQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [StockEntity] {
        identifiers.map { StockEntity(id: $0) }
    }

    func entities(matching string: String) async throws -> [StockEntity] {
        try await YahooClient().search(string).map { StockEntity(id: $0.symbol, name: $0.name) }
    }

    func suggestedEntities() async throws -> [StockEntity] {
        SharedDefaults.symbols.map { StockEntity(id: $0) }
    }

    func defaultResult() async -> StockEntity? {
        SharedDefaults.symbols.first.map { StockEntity(id: $0) }
    }
}

struct SelectStockIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Choose Stock"
    static var description = IntentDescription("Pick the stock this widget shows.")

    @Parameter(title: "Stock")
    var stock: StockEntity?
}

struct WatchlistEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Watchlist"
    static var defaultQuery = WatchlistQuery()

    let id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct WatchlistQuery: EntityQuery {
    private var all: [WatchlistEntity] { SharedDefaults.watchlists.map { WatchlistEntity(id: $0.id, name: $0.name) } }

    func entities(for identifiers: [String]) async throws -> [WatchlistEntity] {
        all.filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [WatchlistEntity] { all }
}

struct SelectWatchlistIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Choose Watchlist"
    static var description = IntentDescription("Pick the watchlist this widget follows. Leave it empty to follow the list open in the app.")

    @Parameter(title: "Watchlist")
    var list: WatchlistEntity?
}

/// Performing any intent from a widget makes WidgetKit reload its timeline.
struct RefreshIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh Prices"
    static var isDiscoverable = false

    func perform() async throws -> some IntentResult { .result() }
}
