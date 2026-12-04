import SwiftUI

@main
struct StockWidgetApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = AppStore.shared

    init() {
        Notifier.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .appSettings()
        }
        .backgroundTask(.appRefresh(Notifier.refreshTask)) {
            Notifier.shared.scheduleBackgroundRefresh()
            await AppStore.shared.checkAlerts()
            await AppStore.shared.saveAlerts()
        }
    }
}

/// The app's five areas. The tab bar adapts on its own: along the bottom on a narrow screen,
/// across the top on a wide one (iPhone Duo open, iPad).
struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var store = store
        TabView(selection: $store.tab) {
            Tab("Watchlist", systemImage: "list.bullet", value: AppStore.Tab.watchlist) { WatchlistRoot() }
            Tab("Portfolio", systemImage: "chart.pie", value: AppStore.Tab.portfolio) { PortfolioTab() }
            Tab("Markets", systemImage: "square.grid.2x2", value: AppStore.Tab.markets) { MarketsTab() }
            Tab("News", systemImage: "newspaper", value: AppStore.Tab.news) { NewsTab() }
            Tab("More", systemImage: "ellipsis.circle", value: AppStore.Tab.more) {
                MoreTab { MoreExtras() }
            }
        }
        .task {
            store.eventDatesProvider = { symbol in
                let snapshot = await FundamentalsStore.shared.load(symbol)
                return (snapshot?.financials?.nextEarningsDate, snapshot?.dividends?.exDate)
            }
            await store.refresh()
        }
        .onOpenURL { url in
            // Widgets open the app on the stock that was tapped.
            if let symbol = DeepLink.symbol(from: url) { store.open(symbol) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await store.refresh() }
                Task { await store.syncPush(force: true) }
            }
            if phase == .background {
                store.saveAlerts()
                Notifier.shared.scheduleBackgroundRefresh()
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await store.monitorAlerts() }
        }
        .task(id: scenePhase == .active ? store.streamKey : "") {
            if scenePhase == .active { await store.streamPrices(store.streamKey) }
        }
    }
}

/// The watchlist and a stock's detail. On a wide screen they sit side by side;
/// on a narrow one (iPhone Duo closed, regular iPhones) the detail is pushed.
struct WatchlistRoot: View {
    @Environment(AppStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            WatchlistView()
        } detail: {
            if let symbol = store.selection {
                DetailView(symbol: symbol)
                    .id(symbol)
            } else {
                ContentUnavailableView("Pick a stock", systemImage: "chart.xyaxis.line",
                                       description: Text("Choose one from your watchlist to see its chart."))
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: sizeClass, initial: true) { _, new in
            // Side by side, an empty detail pane wastes half the screen.
            if new == .regular, store.selection == nil { store.selection = store.symbols.first }
        }
    }
}

/// Rows the More tab shows first: features that have no tab of their own.
struct MoreExtras: View {
    var body: some View {
        NavigationLink {
            AlertsView(embedded: true)
        } label: {
            Label("Alerts", systemImage: "bell")
        }
        ToolsLinks()
    }
}
