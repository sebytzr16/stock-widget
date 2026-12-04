import SwiftUI
import UIKit
import Observation

/// A colour that can be saved.
struct RGBA: Codable, Equatable {
    var r: Double, g: Double, b: Double, a: Double = 1

    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(_ color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(Double(r), Double(g), Double(b), Double(a))
    }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    var isLight: Bool { 0.299 * r + 0.587 * g + 0.114 * b > 0.6 }

    static let teal = RGBA(0.15, 0.65, 0.60)
    static let coral = RGBA(0.94, 0.33, 0.31)
    static let alert = RGBA(1.0, 0.60, 0.0)
}

/// How the charts are drawn, set from the chart settings the way a charting app's
/// Symbol, Canvas and Scales tabs work. Saved on the device.
struct ChartStyle: Codable, Equatable {
    enum Grid: String, Codable, CaseIterable, Identifiable {
        case both, vertical, horizontal, none
        var id: String { rawValue }
        var title: String {
            switch self {
            case .both: "Vertical and horizontal"
            case .vertical: "Vertical only"
            case .horizontal: "Horizontal only"
            case .none: "None"
            }
        }
        var showsVertical: Bool { self == .both || self == .vertical }
        var showsHorizontal: Bool { self == .both || self == .horizontal }
    }

    // Symbol: the three parts of a candle, each with its own rising and falling colour.
    var body = true
    var bodyUp = RGBA.teal
    var bodyDown = RGBA.coral
    var borders = true
    var borderUp = RGBA.teal
    var borderDown = RGBA.coral
    var wick = true
    var wickUp = RGBA.teal
    var wickDown = RGBA.coral
    // Canvas.
    /// nil follows the system light or dark background.
    var background: RGBA?
    var grid = Grid.both
    var gridColor = RGBA(0.5, 0.5, 0.5, 0.3)
    var crosshairColor = RGBA(0.5, 0.5, 0.5, 1)
    // Scales and lines.
    var lastPriceLine = true
    var priceLabels = true
    var showAlerts = true
    var alertColor = RGBA.alert

    func bodyColor(_ up: Bool) -> Color { (up ? bodyUp : bodyDown).color }
    func borderColor(_ up: Bool) -> Color { (up ? borderUp : borderDown).color }
    func wickColor(_ up: Bool) -> Color { (up ? wickUp : wickDown).color }

    /// Colour sets offered in the settings, like a charting app's ready-made candle styles.
    static let presets: [(name: String, up: RGBA, down: RGBA)] = [
        ("Classic", .teal, .coral),
        ("Green and red", RGBA(0.20, 0.78, 0.35), RGBA(1.0, 0.23, 0.19)),
        ("Blue and orange", RGBA(0.16, 0.47, 1.0), RGBA(1.0, 0.58, 0.0)),
        ("Mono", RGBA(0.85, 0.85, 0.85), RGBA(0.35, 0.35, 0.35))
    ]

    mutating func apply(up: RGBA, down: RGBA) {
        bodyUp = up; borderUp = up; wickUp = up
        bodyDown = down; borderDown = down; wickDown = down
    }

    init() {}

    // Decoded field by field so a style saved before a setting existed still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ChartStyle()
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        body = v(.body, d.body); bodyUp = v(.bodyUp, d.bodyUp); bodyDown = v(.bodyDown, d.bodyDown)
        borders = v(.borders, d.borders); borderUp = v(.borderUp, d.borderUp); borderDown = v(.borderDown, d.borderDown)
        wick = v(.wick, d.wick); wickUp = v(.wickUp, d.wickUp); wickDown = v(.wickDown, d.wickDown)
        background = try? c.decodeIfPresent(RGBA.self, forKey: .background)
        grid = v(.grid, d.grid); gridColor = v(.gridColor, d.gridColor); crosshairColor = v(.crosshairColor, d.crosshairColor)
        lastPriceLine = v(.lastPriceLine, d.lastPriceLine); priceLabels = v(.priceLabels, d.priceLabels)
        showAlerts = v(.showAlerts, d.showAlerts); alertColor = v(.alertColor, d.alertColor)
    }
}

@Observable final class ChartSettings {
    static let shared = ChartSettings()
    private static let key = "chart.style"

    var style: ChartStyle {
        didSet {
            if let data = try? JSONEncoder().encode(style) { UserDefaults.standard.set(data, forKey: Self.key) }
        }
    }

    private init() {
        style = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ChartStyle.self, from: $0) } ?? ChartStyle()
    }
}

/// The chart settings sheet, laid out like a charting app's: Symbol, Canvas, and Scales and lines.
struct ChartSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable private var settings = ChartSettings.shared

    private enum Tab: String, CaseIterable, Identifiable {
        case symbol = "Symbol", canvas = "Canvas", scales = "Scales"
        var id: String { rawValue }
    }
    @State private var tab = Tab.symbol

    private func color(_ path: WritableKeyPath<ChartStyle, RGBA>) -> Binding<Color> {
        Binding { settings.style[keyPath: path].color } set: { settings.style[keyPath: path] = RGBA($0) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Section", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                switch tab {
                case .symbol: symbol
                case .canvas: canvas
                case .scales: scales
                }

                Section {
                    Button("Reset to defaults", role: .destructive) { settings.style = ChartStyle() }
                }
            }
            .navigationTitle("Chart settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    @ViewBuilder private var symbol: some View {
        Section {
            candlePart("Body", isOn: $settings.style.body, up: \.bodyUp, down: \.bodyDown)
            candlePart("Borders", isOn: $settings.style.borders, up: \.borderUp, down: \.borderDown)
            candlePart("Wick", isOn: $settings.style.wick, up: \.wickUp, down: \.wickDown)
        } header: {
            Text("Candles")
        } footer: {
            Text("Turn the body off and keep the borders for hollow candles.")
        }
        Section("Colour sets") {
            ForEach(ChartStyle.presets, id: \.name) { preset in
                Button {
                    settings.style.apply(up: preset.up, down: preset.down)
                } label: {
                    HStack {
                        Text(preset.name).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chart.bar.fill").foregroundStyle(preset.up.color)
                        Image(systemName: "chart.bar.fill").foregroundStyle(preset.down.color)
                    }
                }
            }
        }
    }

    private func candlePart(_ title: String, isOn: Binding<Bool>, up: WritableKeyPath<ChartStyle, RGBA>, down: WritableKeyPath<ChartStyle, RGBA>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn).labelsHidden()
            ColorPicker("\(title) rising", selection: color(up)).labelsHidden()
            ColorPicker("\(title) falling", selection: color(down)).labelsHidden()
        }
    }

    @ViewBuilder private var canvas: some View {
        Section("Background") {
            Toggle("Follow light or dark mode", isOn: Binding {
                settings.style.background == nil
            } set: { follow in
                settings.style.background = follow ? nil : RGBA(0.07, 0.08, 0.10)
            })
            if settings.style.background != nil {
                ColorPicker("Colour", selection: Binding {
                    settings.style.background?.color ?? .black
                } set: { settings.style.background = RGBA($0) }, supportsOpacity: false)
            }
        }
        Section("Grid lines") {
            Picker("Show", selection: $settings.style.grid) {
                ForEach(ChartStyle.Grid.allCases) { Text($0.title).tag($0) }
            }
            if settings.style.grid != .none {
                ColorPicker("Colour", selection: color(\.gridColor))
            }
        }
        Section("Crosshair") {
            ColorPicker("Colour", selection: color(\.crosshairColor))
        }
    }

    @ViewBuilder private var scales: some View {
        Section("Price scale") {
            Toggle("Last price line", isOn: $settings.style.lastPriceLine)
            Toggle("Last price label", isOn: $settings.style.priceLabels)
        }
        Section {
            Toggle("Show alerts on chart", isOn: $settings.style.showAlerts)
            if settings.style.showAlerts {
                ColorPicker("Alert line colour", selection: color(\.alertColor))
            }
        } header: {
            Text("Alerts")
        } footer: {
            Text("Press and hold the price scale to add an alert at that price. Drag an alert's tag to move it, or tap it to edit or remove it.")
        }
    }
}
