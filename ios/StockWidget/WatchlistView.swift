import SwiftUI
import Charts

struct WatchlistView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var searchFailed = false
    @State private var showingAlerts = false
    @State private var namingList: ListNaming?
    @State private var listName = ""
    @State private var confirmingDelete = false

    private enum ListNaming { case new, rename }

    var body: some View {
        @Bindable var store = store
        List(selection: $store.selection) {
            if query.isEmpty {
                Section {
                    IndexStrip()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .selectionDisabled()
                }
                Section {
                    ForEach(store.symbols, id: \.self) { symbol in
                        QuoteRow(symbol: symbol, quote: store.quotes[symbol], source: store.priceSource(symbol))
                            .tag(symbol)
                    }
                    .onDelete { store.remove(at: $0) }
                    .onMove { store.move(from: $0, to: $1) }
                } footer: {
                    footer
                }
            } else {
                Section("Results") {
                    if results.isEmpty {
                        Text(searchFailed ? "Search failed. Check your connection." : "No matches")
                            .foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                    ForEach(results) { result in
                        SearchRow(result: result, added: store.symbols.contains(result.symbol)) {
                            store.add(result)
                        }
                        .selectionDisabled()
                    }
                }
            }
        }
        .navigationTitle(store.activeList.name)
        .toolbarTitleMenu {
            Picker("Watchlist", selection: $store.activeListID) {
                ForEach(store.watchlists) { Text($0.name).tag($0.id) }
            }
            Divider()
            Button("New List…", systemImage: "plus") {
                listName = ""
                namingList = .new
            }
            Button("Rename List…", systemImage: "pencil") {
                listName = store.activeList.name
                namingList = .rename
            }
            if store.watchlists.count > 1 {
                Button("Delete List", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            }
        }
        .alert(namingList == .rename ? "Rename List" : "New List", isPresented: Binding(get: { namingList != nil }, set: { if !$0 { namingList = nil } })) {
            TextField("Name", text: $listName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if namingList == .rename { store.renameActiveList(listName) } else { store.addList(named: listName) }
            }
        }
        .confirmationDialog("Delete “\(store.activeList.name)”?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete List", role: .destructive) { store.deleteActiveList() }
        } message: {
            Text("The stocks in it are removed from this list only.")
        }
        .task(id: store.activeListID) { await store.refresh() }
        .searchable(text: $query, prompt: "Search stocks, ETFs, crypto")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.characters)
        .refreshable { await store.refresh() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Alerts", systemImage: store.alerts.contains(where: \.enabled) ? "bell.badge" : "bell") {
                    showingAlerts = true
                }
            }
        }
        .sheet(isPresented: $showingAlerts) { AlertsView() }
        .task(id: query) {
            let text = query.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { results = []; return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            do {
                results = try await store.search(text)
                searchFailed = false
            } catch is CancellationError {
            } catch {
                results = []
                searchFailed = true
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if let error = store.lastError {
            Label(error, systemImage: "exclamationmark.triangle")
        } else if let updated = store.lastUpdated {
            Text("Updated \(updated.formatted(date: .omitted, time: .shortened)). Prices from Yahoo Finance and may be delayed.")
        }
    }
}

/// The market cards above the watchlist. Tap one to choose which markets show; press and hold
/// one to remove it or move it.
private struct IndexStrip: View {
    @Environment(AppStore.self) private var store
    @State private var editing = false

    static func name(_ symbol: String, _ quote: Quote?) -> String {
        if let short = HeatmapIndices.short(symbol) { return short }
        if let name = quote?.name, name.count <= 14 { return name }
        return symbol
    }

    var body: some View {
        let indices = store.indices
        // One layout for any number of cards, so adding a fourth doesn't rebuild the strip (which
        // closed the editor). Up to three fill the width; with more, half a card peeks in at the edge.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { cards(indices) }
        }
        .scrollDisabled(indices.count <= 3)
        .sheet(isPresented: $editing) { IndexEditor() }
    }

    @ViewBuilder private func cards(_ indices: [String]) -> some View {
        let fit = indices.count <= 3
        ForEach(indices, id: \.self) { symbol in
            let quote = store.quotes[symbol]
            Button { editing = true } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.name(symbol, quote))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(Format.price(quote?.price))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text(Format.percent(quote?.changePercent))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.trend(quote?.change))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.fill.tertiary, in: .rect(cornerRadius: 12))
                .contentShape(.rect(cornerRadius: 12))
                .containerRelativeFrame(.horizontal, count: fit ? max(indices.count, 1) : 7, span: fit ? 1 : 2, spacing: 8)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Edit Markets", systemImage: "slider.horizontal.3") { editing = true }
                if let index = indices.firstIndex(of: symbol) {
                    if index > 0 {
                        Button("Move Left", systemImage: "arrow.left") { move(symbol, by: -1) }
                    }
                    if index < indices.count - 1 {
                        Button("Move Right", systemImage: "arrow.right") { move(symbol, by: 1) }
                    }
                }
                Button("Remove", systemImage: "minus.circle", role: .destructive) {
                    store.setIndices(store.indices.filter { $0 != symbol })
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the market cards editor")
        }
        if indices.isEmpty {
            Button { editing = true } label: {
                Label("Add markets", systemImage: "plus")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
                    .padding(14)
                    .background(.fill.tertiary, in: .rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
    }

    private func move(_ symbol: String, by offset: Int) {
        var list = store.indices
        guard let index = list.firstIndex(of: symbol) else { return }
        let target = min(max(index + offset, 0), list.count - 1)
        list.swapAt(index, target)
        store.setIndices(list)
    }
}

/// Chooses the market cards: reorder or delete the ones shown, add from a list of world indices,
/// or add any symbol Yahoo knows (a future like GC=F, a crypto pair like BTC-USD, an ETF).
private struct IndexEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var custom = ""
    @State private var checking = false
    @State private var problem: String?

    private var full: Bool { store.indices.count >= AppStore.maxIndices }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.indices, id: \.self) { symbol in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(IndexStrip.name(symbol, store.quotes[symbol]))
                                Text(symbol).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Format.percent(store.quotes[symbol]?.changePercent))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Color.trend(store.quotes[symbol]?.change))
                        }
                    }
                    .onDelete { offsets in
                        var list = store.indices
                        list.remove(atOffsets: offsets)
                        store.setIndices(list)
                    }
                    .onMove { from, to in
                        var list = store.indices
                        list.move(fromOffsets: from, toOffset: to)
                        store.setIndices(list)
                    }
                } header: {
                    Text("Shown")
                } footer: {
                    Text("Drag the handles to reorder; tap − to remove. Up to \(AppStore.maxIndices); with more than three, the cards scroll sideways.")
                }

                Section {
                    HStack {
                        TextField("Any symbol, for example GC=F or BTC-USD", text: $custom)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .onSubmit { addCustom() }
                        if checking {
                            ProgressView()
                        } else {
                            Button("Add") { addCustom() }
                                .disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty || full)
                        }
                    }
                    if let problem {
                        Text(problem).font(.caption).foregroundStyle(.orange)
                    }
                } header: {
                    Text("Add a symbol")
                }

                Section("Markets") {
                    ForEach(HeatmapIndices.all.filter { !store.indices.contains($0.symbol) }, id: \.symbol) { index in
                        Button {
                            store.setIndices(store.indices + [index.symbol])
                        } label: {
                            HStack {
                                Text(index.short).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(.green)
                            }
                        }
                        .disabled(full)
                    }
                }

                Section {
                    Button("Reset to S&P 500, Nasdaq and Dow") { store.setIndices(AppStore.defaultIndices) }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Market Cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func addCustom() {
        let symbol = custom.trimmingCharacters(in: .whitespaces).uppercased()
        guard !symbol.isEmpty, !full else { return }
        guard !store.indices.contains(symbol) else {
            problem = "\(symbol) is already shown."
            return
        }
        checking = true
        problem = nil
        Task {
            if await store.lookUp(symbol) != nil {
                store.setIndices(store.indices + [symbol])
                custom = ""
            } else {
                problem = "Yahoo Finance has no price for \(symbol)."
            }
            checking = false
        }
    }
}

private struct QuoteRow: View {
    let symbol: String
    let quote: Quote?
    let source: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(symbol).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                    Text(quote?.name ?? " ")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let quote, quote.points.count > 1 {
                    Sparkline(points: quote.points, baseline: quote.previousClose, color: .trend(quote.change))
                        .frame(minWidth: 36, idealWidth: 64, maxWidth: 64, minHeight: 30, maxHeight: 30)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Format.price(quote?.price))
                        .font(.body.weight(.medium).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize()
                    Text(Format.percent(quote?.changePercent))
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(Color.trend(quote?.change))
                }
                .frame(minWidth: 72, alignment: .trailing)
            }
            // On its own line so it has the full row width and is never cut off.
            Text(source)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityLabel("Price from \(source)")
        }
        .padding(.vertical, 2)
    }
}

private struct SearchRow: View {
    let result: SearchResult
    let added: Bool
    let add: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(result.symbol).font(.headline)
                Text(result.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(result.exchange).font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            Button(action: add) {
                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle")
                    .font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled(added)
            .accessibilityLabel(added ? "Added" : "Add \(result.symbol)")
        }
    }
}
