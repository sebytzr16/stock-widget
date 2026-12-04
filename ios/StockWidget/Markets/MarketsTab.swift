import SwiftUI

/// Market movers and the heatmap. Side by side on a wide screen (iPhone Duo open, iPad),
/// one at a time behind a switch on a narrow one.
struct MarketsTab: View {
    private enum Page: String, CaseIterable, Identifiable {
        case movers = "Movers", heatmap = "Heatmap"
        var id: String { rawValue }
    }

    @State private var movers = MoversModel()
    @State private var heatmap = HeatmapModel()
    @State private var page = Page.movers
    @State private var isRefreshing = false

    init() {}

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let wide = proxy.size.width >= 700
                Group {
                    if wide {
                        HStack(spacing: 0) {
                            MoversView(model: movers)
                                .frame(width: min(max(proxy.size.width * 0.42, 340), 440))
                            Divider()
                            HeatmapView(model: heatmap)
                        }
                    } else {
                        switch page {
                        case .movers: MoversView(model: movers)
                        case .heatmap: HeatmapView(model: heatmap)
                        }
                    }
                }
                .toolbar {
                    if !wide {
                        ToolbarItem(placement: .principal) {
                            Picker("View", selection: $page) {
                                ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 240)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            Task { await refresh() }
                        }
                        .disabled(isRefreshing)
                    }
                }
            }
            .navigationTitle("Markets")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    /// Fetches again whatever has been shown so far, plus the watchlist prices the heatmap reads.
    private func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        await withTaskGroup(of: Void.self) { group in
            for category in MoversCategory.allCases where movers.snapshots[category] != nil || movers.errors[category] != nil {
                group.addTask { await movers.load(category, force: true) }
            }
            group.addTask { await AppStore.shared.refresh() }
            if !heatmap.quotes.isEmpty || heatmap.error != nil {
                group.addTask {
                    await heatmap.load(.indices, force: true)
                    await heatmap.load(.sectors, force: true)
                }
            }
        }
    }
}
