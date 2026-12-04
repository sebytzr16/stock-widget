import SwiftUI

struct MoversView: View {
    let model: MoversModel
    @State private var category = MoversCategory.trending

    var body: some View {
        VStack(spacing: 0) {
            Picker("Category", selection: $category) {
                ForEach(MoversCategory.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            content
        }
        .task(id: category) { await model.load(category) }
    }

    @ViewBuilder private var content: some View {
        let snapshot = model.snapshots[category]
        let error = model.errors[category]
        if let snapshot {
            List {
                Section {
                    ForEach(snapshot.items) { item in
                        Button {
                            AppStore.shared.open(item.symbol)
                        } label: {
                            MoversRow(item: item, quote: model.quotes[item.symbol] ?? AppStore.shared.quotes[item.symbol])
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let error { Label(error, systemImage: "exclamationmark.triangle") }
                        Text("United States · Updated \(snapshot.fetchedAt.formatted(date: .omitted, time: .shortened)). Lists come from Yahoo Finance and may be delayed.")
                        if category == .trending { Text("Trending is provider-defined, not a recommendation.") }
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await model.load(category, force: true) }
        } else if let error {
            ContentUnavailableView {
                Label("Couldn't load movers", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try again") { Task { await model.load(category, force: true) } }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct MoversRow: View {
    let item: MoversItem
    let quote: Quote?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.symbol.hasPrefix("^") ? String(item.symbol.dropFirst()) : item.symbol)
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                Text(item.name ?? " ")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let volume = item.volume {
                    Text("Vol \(Format.compact(volume))")
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let quote, quote.points.count > 1 {
                Sparkline(points: quote.points, baseline: quote.previousClose, color: .trend(item.changePercent))
                    .frame(minWidth: 36, idealWidth: 64, maxWidth: 64, minHeight: 30, maxHeight: 30)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(Format.price(item.price))
                    .font(.body.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
                Text(Format.percent(item.changePercent))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.trend(item.changePercent))
            }
            .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
