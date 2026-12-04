import SwiftUI

/// News for the stocks on the watchlist, filtered by category and symbol.
struct NewsTab: View {
    @State private var model = FeedModel()
    @State private var categories: Set<FeedCategory> = []
    @State private var symbols: Set<String> = []
    @Environment(\.openURL) private var openURL

    init() {}

    /// Empty filters mean everything; a story with no ticker tags cannot match a symbol filter.
    private var shown: [FeedItem] {
        model.items.filter { item in
            (categories.isEmpty || categories.contains(item.category))
                && (symbols.isEmpty || item.relatedSymbols.contains(where: symbols.contains))
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if model.items.isEmpty {
                    empty.containerRelativeFrame(.vertical) { height, _ in height * 0.8 }
                } else {
                    feed
                }
            }
            .navigationTitle("News")
            .refreshable { await model.load(AppStore.shared.symbols, force: true) }
            .task(id: AppStore.shared.symbols) {
                await model.load(AppStore.shared.symbols)
                symbols.formIntersection(model.symbols)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if model.isLoading {
            ProgressView()
        } else if !model.failedSymbols.isEmpty {
            ContentUnavailableView {
                Label("Couldn't load news", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection, then pull down to refresh.")
            } actions: {
                Button("Try again") { Task { await model.load(AppStore.shared.symbols, force: true) } }
            }
        } else if model.symbols.isEmpty {
            ContentUnavailableView("No stocks to follow", systemImage: "newspaper",
                                   description: Text("Add stocks to your watchlist to see their news here."))
        } else {
            ContentUnavailableView("No news yet", systemImage: "newspaper",
                                   description: Text("No news for your stocks yet. Pull down to refresh."))
        }
    }

    private var feed: some View {
        VStack(alignment: .leading, spacing: 8) {
            chips {
                ForEach(FeedCategory.allCases) { category in
                    FeedChip(title: category.title, isOn: categories.contains(category)) {
                        categories.formSymmetricDifference([category])
                    }
                }
            }
            if model.totalSymbols > model.symbols.count {
                Text("News covers the first \(model.symbols.count) of your \(model.totalSymbols) stocks.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            }
            chips {
                ForEach(model.symbols, id: \.self) { symbol in
                    FeedChip(title: symbol.hasPrefix("^") ? String(symbol.dropFirst()) : symbol, isOn: symbols.contains(symbol)) {
                        symbols.formSymmetricDifference([symbol])
                    }
                }
            }
            if !model.failedSymbols.isEmpty {
                Text("Some stories couldn't be loaded (\(model.failedSymbols.joined(separator: ", "))). Pull down to refresh.")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
            }
            let shown = shown
            if shown.isEmpty {
                Text("No stories match these filters.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding()
            }
            // One column on a phone, two or more on a wide screen.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 24, alignment: .top)], spacing: 0) {
                ForEach(shown) { item in
                    Button {
                        openURL(item.link)
                    } label: {
                        FeedCard(item: item)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
        .padding(.vertical, 8)
    }

    private func chips(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) { content() }
                .padding(.horizontal)
        }
        .scrollIndicators(.hidden)
    }
}

private struct FeedChip: View {
    let title: String
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// One story: category badge, headline, source and time, and its image when the source has one.
private struct FeedCard: View {
    let item: FeedItem

    private var badgeColor: Color {
        switch item.category {
        case .official: .teal
        case .insider: .blue
        case .analystRumor: .purple
        case .news: .secondary
        }
    }

    /// "2 hours ago · Nov 28, 3:55 PM", with the year only when the story is from another one.
    private var byline: String {
        var parts = [item.publisher.isEmpty ? "Unknown source" : item.publisher]
        if let time = item.time {
            let sameYear = Calendar.current.isDate(time, equalTo: .now, toGranularity: .year)
            let style = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
            parts.append(time.formatted(.relative(presentation: .named)))
            parts.append(time.formatted(sameYear ? style : style.year()))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.category.title)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.12), in: .rect(cornerRadius: 6))
                    if item.isUnverified {
                        Text("Unverified").font(.caption2).foregroundStyle(.red)
                    }
                }
                Text(item.title)
                    .font(.body.weight(.medium))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Text(byline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !item.alsoReportedBy.isEmpty {
                    Text("Also reported by \(item.alsoReportedBy.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let thumbnail = item.thumbnail {
                AsyncImage(url: thumbnail) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo").foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 84, height: 84)
                .background(.fill.tertiary)
                .clipShape(.rect(cornerRadius: 12))
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 12)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isLink)
    }
}
