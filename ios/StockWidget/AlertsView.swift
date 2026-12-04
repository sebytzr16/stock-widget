import SwiftUI

/// All price alerts, with a switch for each.
struct AlertsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    @State private var editing: AlertRule?
    @State private var denied = false
    /// True when pushed inside another navigation stack rather than shown as a sheet.
    var embedded = false
    @State private var address = PushServer.address
    @State private var secret = PushServer.secret

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack { content }
        }
    }

    @ViewBuilder private var content: some View {
        @Bindable var store = store
        List {
                if denied {
                    Section {
                        Label("Notifications are turned off for Stock Widget. Turn them on in Settings to get alerts.",
                              systemImage: "bell.slash")
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                }
                Section {
                    if store.alerts.isEmpty {
                        Text("No alerts yet. Tap + to be notified when a price is crossed.")
                            .foregroundStyle(.secondary)
                    }
                    // Rows go by each alert's id, not its position: live prices keep rewriting the
                    // list, and a switch bound to a position crashed once a row above it was deleted.
                    ForEach(store.alerts) { rule in
                        HStack {
                            Button {
                                editing = rule
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.symbol).font(.headline)
                                    Text(rule.summary).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Edit this alert")
                            Toggle("On", isOn: Binding {
                                store.alerts.first { $0.id == rule.id }?.enabled ?? false
                            } set: { store.setAlert(rule.id, enabled: $0) })
                            .labelsHidden()
                        }
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { store.removeAlert(rule.id) }
                            Button("Edit", systemImage: "pencil") { editing = rule }
                        }
                    }
                } footer: {
                    Text(store.pushState == .on
                         ? "Your alert server is watching these around the clock and sends a notification the moment a price is crossed, even when the app is closed."
                         : "Prices stream live while the app is open, so alerts fire as the price moves. When it is closed, iOS only lets it check now and then, so alerts can arrive late. Connect an alert server below for instant alerts at any time.")
                }
                Section {
                    TextField("https://your-server.example", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Secret", text: $secret)
                    Button(store.pushState == .on ? "Reconnect" : "Connect") {
                        PushServer.address = address
                        PushServer.secret = secret
                        Task {
                            _ = await Notifier.shared.requestPermission()
                            UIApplication.shared.registerForRemoteNotifications()
                            await store.syncPush(force: true)
                        }
                    }
                    .disabled(address.isEmpty || secret.isEmpty)
                    switch store.pushState {
                    case .on: Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failed(let message): Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    case .off: EmptyView()
                    }
                } header: {
                    Text("Alert server")
                } footer: {
                    Text("Optional. Run the server from this project's server folder, then enter its address and secret here.")
                }
            }
            .navigationTitle("Alerts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add alert", systemImage: "plus") { adding = true }
                }
            }
            .sheet(isPresented: $adding) { AlertEditor(symbol: store.selection ?? store.symbols.first ?? "") }
            .sheet(item: $editing) { rule in AlertEditor(editing: rule) }
            .task { denied = await Notifier.shared.isDenied() }
    }
}

extension AlertRule {
    var summary: String {
        switch kind {
        case .price:
            if isLadder {
                return "Every \(Format.level(step)) from \(Format.level(low)) to \(Format.level(high)) · \(levelCount) levels"
            }
            return "Crosses \(Format.level(low))" + (repeats ? " · repeats" : " · once")
        case .dayMove: return "Moves \(Format.level(percent))% or more in a day"
        case .periodMove: return "Moves \(Format.level(percent))% or more over \(days) days"
        case .high52: return "New 52-week high"
        case .low52: return "New 52-week low"
        case .earnings: return "Earnings reminder, \(days) day\(days == 1 ? "" : "s") before"
        case .dividend: return "Ex-dividend reminder, \(days) day\(days == 1 ? "" : "s") before"
        }
    }
}

/// Creates or edits one alert: a price, a ladder of evenly spaced prices, a percentage move,
/// a new 52-week extreme, or a reminder before earnings or a dividend.
struct AlertEditor: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case single = "One price"
        case ladder = "Every step"
        case dayMove = "Daily move"
        case periodMove = "Move over days"
        case high52 = "52-week high"
        case low52 = "52-week low"
        case earnings = "Earnings"
        case dividend = "Dividend"
        var id: String { rawValue }
    }

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var symbol: String
    @State private var mode = Mode.single
    @State private var target: Double?
    @State private var repeats = false
    @State private var from: Double?
    @State private var to: Double?
    @State private var step: Double?
    @State private var percent: Double?
    @State private var days: Double?
    @State private var price: Double?
    @State private var confirmingDelete = false
    /// The alert being changed; nil for a new one.
    private let original: AlertRule?

    init(symbol: String, target: Double? = nil) {
        _symbol = State(initialValue: symbol)
        _target = State(initialValue: target)
        original = nil
    }

    /// Opens an existing alert with its settings filled in.
    init(editing rule: AlertRule) {
        original = rule
        _symbol = State(initialValue: rule.symbol)
        _repeats = State(initialValue: rule.repeats)
        _percent = State(initialValue: rule.percent > 0 ? rule.percent : nil)
        _days = State(initialValue: rule.days > 0 ? Double(rule.days) : nil)
        let mode: Mode
        switch rule.kind {
        case .price:
            mode = rule.isLadder ? .ladder : .single
            if rule.isLadder {
                _from = State(initialValue: rule.low)
                _to = State(initialValue: rule.high)
                _step = State(initialValue: rule.step)
            } else {
                _target = State(initialValue: rule.low)
            }
        case .dayMove: mode = .dayMove
        case .periodMove: mode = .periodMove
        case .high52: mode = .high52
        case .low52: mode = .low52
        case .earnings: mode = .earnings
        case .dividend: mode = .dividend
        }
        _mode = State(initialValue: mode)
    }

    private var cleanSymbol: String { symbol.trimmingCharacters(in: .whitespaces).uppercased() }

    private var wholeDays: Int? {
        guard let days, days >= 1, days <= 365 else { return nil }
        return Int(days)
    }

    private var rule: AlertRule? {
        guard !cleanSymbol.isEmpty else { return nil }
        switch mode {
        case .single:
            guard let target, target > 0 else { return nil }
            return .single(cleanSymbol, target: target, repeats: repeats)
        case .ladder:
            guard let from, let to, let step, from > 0, to > from, step > 0 else { return nil }
            let rule = AlertRule.ladder(cleanSymbol, from: from, to: to, step: step)
            return rule.levelCount <= AlertRule.maxLevels ? rule : nil
        case .dayMove:
            guard let percent, percent > 0 else { return nil }
            return .daily(cleanSymbol, kind: .dayMove, percent: percent)
        case .periodMove:
            guard let percent, percent > 0, let wholeDays, wholeDays >= 2 else { return nil }
            return .daily(cleanSymbol, kind: .periodMove, percent: percent, days: wholeDays)
        case .high52: return .daily(cleanSymbol, kind: .high52)
        case .low52: return .daily(cleanSymbol, kind: .low52)
        case .earnings, .dividend:
            guard let wholeDays, wholeDays <= 30 else { return nil }
            return .daily(cleanSymbol, kind: mode == .earnings ? .earnings : .dividend, days: wholeDays)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Symbol, for example BTC-USD", text: $symbol)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    LabeledContent("Current price", value: Format.price(price))
                }
                Section {
                    Picker("Alert me when", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    switch mode {
                    case .single:
                        field("Price", price.map { Format.level($0.rounded()) } ?? "0", $target)
                        Toggle("Repeat every time it crosses", isOn: $repeats)
                    case .ladder:
                        field("From", "60000", $from)
                        field("To", "100000", $to)
                        field("Every", "500", $step)
                    case .dayMove:
                        field("Percent", "5", $percent)
                    case .periodMove:
                        field("Percent", "10", $percent)
                        field("Over days", "7", $days)
                    case .high52, .low52:
                        EmptyView()
                    case .earnings, .dividend:
                        field("Days before", "1", $days)
                    }
                } footer: {
                    Text(footer)
                }
                if original != nil {
                    Section {
                        Button("Delete Alert", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .confirmationDialog("Delete this alert?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete Alert", role: .destructive) {
                    if let original { store.removeAlert(original.id) }
                    dismiss()
                }
            }
            .navigationTitle(original == nil ? "New Alert" : "Edit Alert")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(rule == nil)
                }
            }
            .task(id: cleanSymbol) {
                price = store.quotes[cleanSymbol]?.price
                guard !cleanSymbol.isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(400))
                if let quote = try? await store.detail(cleanSymbol, range: .day) { price = quote.price }
            }
        }
    }

    private var footer: String {
        switch mode {
        case .single:
            return repeats ? "You'll be notified every time the price crosses this, going up or down."
                           : "You'll be notified the first time the price crosses this, then the alert switches off."
        case .ladder:
            guard let from, let to, let step, from > 0, to > from, step > 0 else {
                return "You'll be notified each time the price crosses a level, going up or down."
            }
            let count = AlertRule.ladder(cleanSymbol, from: from, to: to, step: step).levelCount
            if count > AlertRule.maxLevels { return "That is \(count) levels. Use a bigger step (the limit is \(AlertRule.maxLevels))." }
            return "\(count) levels: \(Format.level(from)), \(Format.level(from + step)), … up to \(Format.level(to)). You'll be notified each time the price crosses one, going up or down."
        case .dayMove:
            return "Once a day, when the price is up or down by this much since the previous close."
        case .periodMove:
            return "Once a day, when the price is up or down by this much compared with its close that many days ago."
        case .high52, .low52:
            return "Once a day, when the price sets a new 52-week \(mode == .high52 ? "high" : "low")."
        case .earnings:
            return "A reminder this many days before the next earnings date Yahoo lists (up to 30)."
        case .dividend:
            return "A reminder this many days before the next ex-dividend date Yahoo lists (up to 30)."
        }
    }

    private func field(_ title: String, _ prompt: String, _ value: Binding<Double?>) -> some View {
        LabeledContent(title) {
            NumberField(title: title, prompt: prompt, value: value)
        }
    }

    private func save() {
        guard var rule else { return }
        if let original {
            rule.id = original.id
            store.updateAlert(rule)
        } else {
            store.addAlert(rule)
        }
        Task { _ = await Notifier.shared.requestPermission() }
        dismiss()
    }
}

/// A number field that hands over its value on every keystroke. A number-formatted text field only
/// does so when it loses focus, so tapping Save while still typing would keep the old number.
private struct NumberField: View {
    let title: String
    let prompt: String
    @Binding var value: Double?
    @State private var text: String

    init(title: String, prompt: String, value: Binding<Double?>) {
        self.title = title
        self.prompt = prompt
        _value = value
        _text = State(initialValue: value.wrappedValue.map {
            $0.formatted(.number.precision(.fractionLength(0...4)).grouping(.never))
        } ?? "")
    }

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .labelsHidden()
            .onChange(of: text) { _, new in value = Self.parse(new) }
    }

    static func parse(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: Locale.current.groupingSeparator ?? ",", with: "")
        guard !cleaned.isEmpty else { return nil }
        return Double(cleaned.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: "."))
    }
}
