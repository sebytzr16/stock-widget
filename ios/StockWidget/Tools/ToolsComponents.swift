import SwiftUI

/// The scrolling page of a tool. It tells its content whether the screen is wide enough for
/// two columns.
struct ToolsPage<Content: View>: View {
    static var wideWidth: CGFloat { 620 }
    @State private var width: CGFloat = 0
    private let content: (Bool) -> Content

    init(@ViewBuilder content: @escaping (_ wide: Bool) -> Content) {
        self.content = content
    }

    var body: some View {
        ScrollView {
            content(width >= Self.wideWidth)
                .padding(16)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .scrollDismissesKeyboard(.interactively)
    }
}

/// Two columns side by side on a wide screen, one after the other on a narrow one.
struct ToolsColumns<Left: View, Right: View>: View {
    private let wide: Bool
    private let left: Left
    private let right: Right

    init(wide: Bool, @ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right) {
        self.wide = wide
        self.left = left()
        self.right = right()
    }

    var body: some View {
        if wide {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) { left }.frame(maxWidth: .infinity)
                VStack(spacing: 16) { right }.frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 16) {
                left
                right
            }
        }
    }
}

struct ToolsCard<Content: View>: View {
    private let title: String?
    private let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.headline) }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.fill.tertiary, in: .rect(cornerRadius: 16))
    }
}

/// A small label over a value.
struct ToolsStat: View {
    let label: String
    let value: String
    var color: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.body.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A name, its share of the whole and a bar of that length.
struct ToolsWeightBar: View {
    let label: String
    let weight: Double

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(label).lineLimit(1)
                Spacer()
                Text(ToolsFormat.share(weight)).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.subheadline)
            ProgressView(value: min(max(weight, 0), 1))
        }
        .accessibilityElement(children: .combine)
    }
}

struct ToolsNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A slider with its title and current value above it.
struct ToolsSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let display: String

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(display).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.subheadline)
            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(display)
        }
    }
}

/// A money amount the user types. Text that is not a positive number leaves the value alone.
struct ToolsAmountField: View {
    let title: String
    @Binding var value: Decimal
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            TextField(title, text: $text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 150)
                .focused($focused)
                .onChange(of: text) {
                    if let parsed = PortfolioFormat.parse(text), parsed >= 0, parsed != value { value = parsed }
                }
        }
        .onAppear { text = PortfolioFormat.field(value) }
        // The value can also change from outside, e.g. "Use portfolio value".
        .onChange(of: value) {
            if PortfolioFormat.parse(text) != value { text = PortfolioFormat.field(value) }
        }
    }
}

/// Shown instead of a tool's content while the portfolio has no holdings.
struct ToolsNoHoldings: View {
    let detail: String

    var body: some View {
        ContentUnavailableView {
            Label("No holdings yet", systemImage: "chart.pie")
        } description: {
            Text(detail)
        } actions: {
            Button("Open portfolio") { AppStore.shared.tab = .portfolio }
        }
        .frame(maxWidth: .infinity, minHeight: 320)
    }
}

/// The tool rows for a list: one link per tool.
struct ToolsLinks: View {
    init() {}

    var body: some View {
        Group {
            NavigationLink {
                ScenarioScreen()
            } label: {
                row("Scenario simulator", "A price move on your holdings, or a long-term projection", "chart.line.uptrend.xyaxis")
            }
            NavigationLink {
                DiversificationScreen()
            } label: {
                row("Diversification", "Concentration and mix of your holdings", "chart.pie")
            }
            NavigationLink {
                IncomeCalendarScreen()
            } label: {
                row("Income calendar", "Dividend dates, estimated income and plan dates", "calendar")
            }
            NavigationLink {
                CompareScreen()
            } label: {
                row("Compare", "Up to four instruments side by side", "arrow.left.arrow.right")
            }
            NavigationLink {
                BacktestScreen()
            } label: {
                row("Recurring investment history", "What regular purchases would have done", "clock.arrow.circlepath")
            }
        }
    }

    private func row(_ title: String, _ detail: String, _ symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
        }
    }
}
