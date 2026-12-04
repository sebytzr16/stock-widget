import SwiftUI

extension PlanCadence {
    var label: String {
        switch self {
        case .daily: "Every day"
        case .weekly: "Every week"
        case .biweekly: "Every 2 weeks"
        case .monthly: "Every month"
        case .custom(let days): "Every \(days) days"
        }
    }
}

extension LedgerPlan {
    var timeText: String { String(format: "%02d:%02d", hour, minute) }

    var amountText: String {
        if let amountCash { return "\(PortfolioFormat.money(amountCash, fundingCurrency)) each time" }
        return "\(PortfolioFormat.quantity(shares)) shares each time"
    }
}

/// Recurring investment plans: buy a fixed amount or number of shares on a schedule.
struct PlansView: View {
    @State private var store = LedgerStore.shared
    @State private var editing: PlanEditorRequest?
    @State private var cancelling: LedgerPlan?
    @State private var showingInbox = false
    @State private var saveFailed = false
    @State private var width: CGFloat = 0

    var body: some View {
        let reviews = store.book.planReviews(promptOnly: false)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("A plan records each scheduled purchase as an estimate, priced at the first trade after its time. Purchases are recorded when you open the portfolio, not in the background. Confirm, correct or skip them in the inbox.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !reviews.isEmpty {
                    Button { showingInbox = true } label: {
                        Label(reviews.count == 1 ? "1 purchase to review" : "\(reviews.count) purchases to review", systemImage: "tray.full")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                if saveFailed {
                    Text("The change could not be saved.").font(.footnote).foregroundStyle(.red)
                }
                if store.plans.isEmpty {
                    ContentUnavailableView("No recurring plans", systemImage: "repeat",
                                           description: Text("Tap + to buy a stock automatically every week or month."))
                        .frame(minHeight: 260)
                }
                // Two columns of plans on a wide screen.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: width >= 620 ? 2 : 1),
                          spacing: 16) {
                    ForEach(store.plans) { plan in card(plan) }
                }
            }
            .padding(16)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .navigationTitle("Recurring plans")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add plan", systemImage: "plus") { editing = PlanEditorRequest(plan: nil) }
                    .disabled(!store.isWritable)
            }
        }
        .sheet(item: $editing) { PlanEditorView(initial: $0.plan) }
        .sheet(isPresented: $showingInbox) { PlanInboxView(promptOnly: false) }
        .confirmationDialog("Stop future purchases?", isPresented: Binding { cancelling != nil } set: { if !$0 { cancelling = nil } },
                            titleVisibility: .visible, presenting: cancelling) { plan in
            Button("Stop \(plan.symbol) plan", role: .destructive) {
                var stopped = plan
                stopped.cancelledAt = .now
                saveFailed = !store.savePlan(stopped, previous: plan)
            }
        } message: { _ in
            Text("Nothing more is bought. Purchases already recorded stay in the ledger. This can't be undone; create a new plan to start again.")
        }
        .task { await store.runPlans() }
    }

    private func card(_ plan: LedgerPlan) -> some View {
        let status = status(plan)
        return PortfolioCard(plan.symbol) {
            Text("\(status.text) · \(plan.mode == .confirm ? "Asks before counting" : "Counts estimates automatically")")
                .font(.subheadline)
                .foregroundStyle(status.color)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(plan.amountText), \(plan.cadence.label.lowercased()) at \(plan.timeText) (\(plan.zoneId))")
                Text(plan.endDate.map { "From \(plan.startDate.iso) to \($0.iso)" } ?? "From \(plan.startDate.iso)")
                if status.active, let next = PlanSchedule.next(plan, after: .now) {
                    Text("Next purchase \(next.expectedAt.formatted(date: .abbreviated, time: .shortened))")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            if store.isWritable, plan.cancelledAt == nil {
                HStack {
                    Button("Edit") { editing = PlanEditorRequest(plan: plan) }
                    Button(plan.paused ? "Resume" : "Pause") {
                        var changed = plan
                        changed.paused.toggle()
                        saveFailed = !store.savePlan(changed, previous: plan)
                    }
                    Spacer()
                    Button("Stop", role: .destructive) { cancelling = plan }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func status(_ plan: LedgerPlan) -> (text: String, color: Color, active: Bool) {
        if plan.cancelledAt != nil { return ("Stopped", .secondary, false) }
        if plan.paused { return ("Paused", .orange, false) }
        if let end = plan.endDate, end < PlanDay(.now, in: plan.zone) { return ("Ended", .secondary, false) }
        return ("Active", .green, true)
    }
}

struct PlanEditorRequest: Identifiable {
    let id = UUID()
    var plan: LedgerPlan?
}

private enum PlanCadenceChoice: String, CaseIterable, Identifiable {
    case daily = "Every day", weekly = "Every week", biweekly = "Every 2 weeks", monthly = "Every month"
    case custom = "Every few days"
    var id: String { rawValue }

    init(_ cadence: PlanCadence) {
        self = switch cadence {
        case .daily: .daily
        case .weekly: .weekly
        case .biweekly: .biweekly
        case .monthly: .monthly
        case .custom: .custom
        }
    }
}

/// Creates or edits a recurring plan.
struct PlanEditorView: View {
    let initial: LedgerPlan?
    @Environment(\.dismiss) private var dismiss
    @State private var store = LedgerStore.shared
    @State private var symbol = ""
    @State private var market: PlanMarket?
    @State private var resolvedSymbol: String?
    @State private var cadence = PlanCadenceChoice.monthly
    @State private var days = 10
    @State private var start = Date.now
    @State private var hasEnd = false
    @State private var end = Date.now
    @State private var time = Date.now
    @State private var zoneId = TimeZone.current.identifier
    @State private var fixedShares = false
    @State private var amount = ""
    @State private var funding = ""
    @State private var fees = ""
    @State private var scale = 4
    @State private var holiday = PlanHolidayPolicy.next
    @State private var mode = PlanRecordingMode.confirm
    @State private var closeFallback = true
    @State private var busy = false
    @State private var error: String?

    private var ticker: String { symbol.trimmingCharacters(in: .whitespaces).uppercased() }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Symbol, e.g. VOO", text: $symbol)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .onSubmit { Task { _ = await resolve() } }
                        .task(id: ticker) {
                            // Look the symbol up once typing pauses, so its time zone can be chosen.
                            try? await Task.sleep(for: .milliseconds(700))
                            if !Task.isCancelled, !ticker.isEmpty, resolvedSymbol != ticker,
                               let found = await PlanMarketData.market(for: ticker), !Task.isCancelled {
                                market = found
                                resolvedSymbol = ticker
                            }
                        }
                    if let market, resolvedSymbol == ticker {
                        Text("Trades in \(market.currency) on \(market.exchange.isEmpty ? "its exchange" : market.exchange), \(market.isCrypto ? "every day" : "Monday to Friday")")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Schedule") {
                    Picker("Repeat", selection: $cadence) {
                        ForEach(PlanCadenceChoice.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if cadence == .custom {
                        Stepper("Every \(days) days", value: $days, in: 2...365)
                    }
                    DatePicker("First purchase", selection: $start, displayedComponents: .date)
                    Toggle("End date", isOn: $hasEnd)
                    if hasEnd {
                        DatePicker("Last purchase", selection: $end, in: start..., displayedComponents: .date)
                    }
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    Picker("Time zone", selection: $zoneId) {
                        ForEach(zoneChoices, id: \.self) { Text($0).tag($0) }
                    }
                    if cadence != .daily, market?.isCrypto != true {
                        Picker("If the market is closed", selection: $holiday) {
                            Text("Buy the next trading day").tag(PlanHolidayPolicy.next)
                            Text("Buy the day before").tag(PlanHolidayPolicy.previous)
                            Text("Skip that purchase").tag(PlanHolidayPolicy.skip)
                        }
                    }
                }
                Section {
                    Toggle("Buy a fixed number of shares", isOn: $fixedShares)
                    LabeledContent(fixedShares ? "Shares each time" : "Amount each time") {
                        TextField("0", text: $amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Paid in") {
                        TextField(store.homeCurrency, text: $funding)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Fee per purchase") {
                        TextField("0", text: $fees).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    if !fixedShares {
                        Stepper("Fractional shares: \(scale) decimals", value: $scale, in: 0...8)
                    }
                } header: {
                    Text("Purchase")
                } footer: {
                    Text(fixedShares ? "The fee is in the currency you pay in."
                                     : "The fee is taken from the amount; the rest buys shares, rounded down. Set the decimals to 0 if your broker only sells whole shares.")
                }
                Section {
                    Picker("Recording", selection: $mode) {
                        Text("Ask me to confirm").tag(PlanRecordingMode.confirm)
                        Text("Count estimates automatically").tag(PlanRecordingMode.autoEstimate)
                    }
                    Toggle("Use the closing price if needed", isOn: $closeFallback)
                } footer: {
                    Text("Each purchase is estimated at the first price after the scheduled time. With the closing price allowed, a day without such a price uses that day's close; otherwise the purchase waits in the inbox for you to fill in.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle(initial == nil ? "New plan" : "Edit plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else {
                        Button("Save") { Task { await save() } }.disabled(ticker.isEmpty || !store.isWritable)
                    }
                }
            }
            .disabled(busy)
            .onAppear(perform: load)
        }
    }

    /// The device's zone, the exchange's zone (once the symbol is looked up) and the plan's own.
    private var zoneChoices: [String] {
        var choices = [TimeZone.current.identifier]
        for extra in [market?.zoneId, initial?.zoneId, zoneId] {
            if let extra, !choices.contains(extra) { choices.append(extra) }
        }
        return choices
    }

    private func load() {
        funding = store.homeCurrency
        guard let plan = initial else { return }
        symbol = plan.symbol
        market = plan.market
        resolvedSymbol = plan.market == nil ? nil : plan.symbol
        cadence = PlanCadenceChoice(plan.cadence)
        if case .custom(let interval) = plan.cadence { days = interval }
        start = plan.startDate.date(in: .current)
        hasEnd = plan.endDate != nil
        end = plan.endDate?.date(in: .current) ?? start
        time = PlanDay(.now, in: .current).date(hour: plan.hour, minute: plan.minute, in: .current)
        zoneId = plan.zoneId
        fixedShares = plan.shares != nil
        amount = PortfolioFormat.field(plan.shares ?? plan.amountCash)
        funding = plan.fundingCurrency
        fees = plan.estimatedFees == 0 ? "" : PortfolioFormat.field(plan.estimatedFees)
        scale = plan.fractionalScale
        holiday = plan.holidayPolicy
        mode = plan.mode
        closeFallback = plan.allowCloseFallback
    }

    /// Looks the symbol up on Yahoo to learn its currency and exchange time zone.
    private func resolve() async -> Bool {
        if resolvedSymbol == ticker, market != nil { return true }
        guard !ticker.isEmpty, let found = await PlanMarketData.market(for: ticker) else {
            error = "\(ticker) was not found, or its currency is unknown. Check the symbol and your connection."
            return false
        }
        market = found
        resolvedSymbol = ticker
        error = nil
        return true
    }

    private func save() async {
        busy = true
        defer { busy = false }
        error = nil
        guard await resolve() else { return }
        let clock = Calendar.current.dateComponents([.hour, .minute], from: time)
        guard let value = PortfolioFormat.parse(amount), value > 0 else {
            error = fixedShares ? "Enter how many shares to buy each time." : "Enter the amount to invest each time."
            return
        }
        guard let fundingCode = LedgerCurrency.code(funding) else {
            error = "Enter the currency you pay in, for example \(store.homeCurrency)."
            return
        }
        let feeText = fees.trimmingCharacters(in: .whitespaces)
        guard let fee = feeText.isEmpty ? 0 : PortfolioFormat.parse(feeText), fee >= 0, fixedShares || fee < value else {
            error = "The fee must be a number smaller than the amount."
            return
        }
        let rule: PlanCadence = switch cadence {
        case .daily: .daily
        case .weekly: .weekly
        case .biweekly: .biweekly
        case .monthly: .monthly
        case .custom: .custom(days: days)
        }
        var plan = LedgerPlan(
            id: initial?.id ?? UUID().uuidString, symbol: ticker, cadence: rule,
            startDate: PlanDay(start, in: .current), endDate: hasEnd ? PlanDay(end, in: .current) : nil,
            zoneId: zoneId, hour: clock.hour ?? 12, minute: clock.minute ?? 0,
            amountCash: fixedShares ? nil : value, shares: fixedShares ? value : nil,
            fundingCurrency: fundingCode, fractionalScale: scale, holidayPolicy: holiday,
            paused: initial?.paused ?? false, mode: mode, allowCloseFallback: closeFallback,
            estimatedFees: fee, market: market, resumeAt: initial?.resumeAt)
        if let endDate = plan.endDate, endDate < plan.startDate { plan.endDate = plan.startDate }
        guard plan.isValid else {
            error = "Some of the plan's details are not valid."
            return
        }
        if plan == initial || store.savePlan(plan, previous: initial) {
            dismiss()
        } else {
            error = "The plan could not be saved. It may have been changed meanwhile."
        }
    }
}

/// Estimated recurring purchases waiting for a decision: confirm, correct, skip, or leave for later.
struct PlanInboxView: View {
    /// True for the automatic inbox (plans that ask); false shows every open estimate.
    let promptOnly: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var store = LedgerStore.shared
    @State private var correcting: PlanReview?

    var body: some View {
        let reviews = store.book.planReviews(promptOnly: promptOnly)
        NavigationStack {
            List {
                if reviews.isEmpty {
                    ContentUnavailableView("Nothing to review", systemImage: "checkmark.circle",
                                           description: Text("Every recurring purchase has been dealt with."))
                }
                ForEach(reviews) { review in
                    let row = review.transaction
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(row.symbol).font(.headline)
                                Spacer()
                                Text(row.status == .pending ? "No price found" : "Estimated")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                            }
                            Text(row.tradeTime.formatted(date: .complete, time: .shortened))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if row.status == .pending {
                                Text("Enter what you actually bought, or skip it.").font(.subheadline)
                            } else {
                                Text("\(row.detail)\(row.fees != 0 ? " + \(PortfolioFormat.money(row.fees, row.currency)) fees" : "")")
                                    .font(.subheadline.monospacedDigit())
                            }
                            if row.note == PlanEstimator.dailyCloseNote {
                                Text("Priced at that day's close.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        HStack {
                            if row.status == .estimated {
                                Button("Confirm") { store.confirmOccurrence(review.id) }
                                    .buttonStyle(.borderedProminent)
                            }
                            Button("Correct…") { correcting = review }
                            Spacer()
                            Button("Skip", role: .destructive) { store.skipOccurrence(review.id) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .navigationTitle("Recurring purchases")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(reviews.isEmpty ? "Done" : "Later") { dismiss() } }
            }
            .sheet(item: $correcting) { PlanCorrectionView(review: $0) }
        }
    }
}

/// Replaces an estimate with the purchase as the broker executed it.
private struct PlanCorrectionView: View {
    let review: PlanReview
    @Environment(\.dismiss) private var dismiss
    @State private var store = LedgerStore.shared
    @State private var price = ""
    @State private var quantity = ""
    @State private var fees = ""
    @State private var currency = ""
    @State private var fx = ""
    @State private var date = Date.now
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    field("Price per share", $price)
                    field("Shares", $quantity)
                    field("Fees", $fees)
                    LabeledContent("Currency") {
                        TextField("USD", text: $currency)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    field("Exchange rate to \(store.homeCurrency) (optional)", $fx)
                    DatePicker("Bought on", selection: $date)
                } footer: {
                    Text("The estimate is cancelled and this purchase takes its place.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Actual \(review.transaction.symbol) purchase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
            .onAppear {
                let row = review.transaction
                price = PortfolioFormat.field(row.unitPrice)
                quantity = PortfolioFormat.field(row.quantity)
                fees = row.fees == 0 ? "" : PortfolioFormat.field(row.fees)
                currency = row.currency.isEmpty ? store.quotes[row.symbol]?.currency ?? "" : row.currency
                fx = PortfolioFormat.field(row.fxRate)
                date = row.tradeTime
            }
        }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField("0", text: text).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
        }
    }

    private func save() {
        let feeText = fees.trimmingCharacters(in: .whitespaces), fxText = fx.trimmingCharacters(in: .whitespaces)
        guard let amount = PortfolioFormat.parse(quantity), amount > 0,
              let paid = PortfolioFormat.parse(price), paid >= 0,
              let fee = feeText.isEmpty ? 0 : PortfolioFormat.parse(feeText), fee >= 0,
              let code = LedgerCurrency.code(LedgerCurrency.unit(currency.trimmingCharacters(in: .whitespaces)).major),
              fxText.isEmpty || (PortfolioFormat.parse(fxText) ?? 0) > 0 else {
            error = "Enter the price, the shares (more than zero) and the currency."
            return
        }
        var actual = review.transaction
        actual.id = UUID().uuidString
        actual.tradeTime = date
        actual.quantity = amount
        // A price typed in pence is stored in pounds, like the currency.
        actual.unitPrice = paid * LedgerCurrency.unit(currency.trimmingCharacters(in: .whitespaces)).factor
        actual.fees = fee * LedgerCurrency.unit(currency.trimmingCharacters(in: .whitespaces)).factor
        actual.currency = code
        actual.fxRate = fxText.isEmpty ? nil : PortfolioFormat.parse(fxText)
        actual.source = .manual
        actual.status = .confirmed
        actual.note = nil
        actual.occurrenceId = nil
        if store.correctOccurrence(review.id, actual: actual) {
            dismiss()
        } else {
            error = "The purchase could not be saved. It may have been reviewed already."
        }
    }
}
