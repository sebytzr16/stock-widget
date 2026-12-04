import SwiftUI

/// Adds a transaction or edits an existing one.
struct LedgerTransactionEditor: View {
    let request: LedgerEditorRequest
    @Environment(\.dismiss) private var dismiss
    @State private var store = LedgerStore.shared
    @State private var symbol = ""
    @State private var type = LedgerTransactionType.buy
    @State private var date = Date.now
    @State private var quantity = ""
    @State private var price = ""
    @State private var currency = ""
    @State private var fees = ""
    @State private var fx = ""
    @State private var note = ""
    @State private var failed = false

    /// Corrections are written by the ledger itself, never by hand.
    private static let types = LedgerTransactionType.allCases.filter { $0 != .correction }

    private var ticker: String { symbol.trimmingCharacters(in: .whitespaces).uppercased() }

    private var draft: LedgerDraft {
        LedgerDraft(symbol: ticker, type: type, tradeTime: date,
                    quantity: showsQuantity ? PortfolioFormat.parse(quantity) : nil,
                    unitPrice: showsPrice ? PortfolioFormat.parse(price) : nil,
                    currency: currency.trimmingCharacters(in: .whitespaces),
                    fees: showsFees ? PortfolioFormat.parse(fees) ?? 0 : 0, fxRate: type == .split ? nil : PortfolioFormat.parse(fx),
                    note: note.trimmingCharacters(in: .whitespaces).isEmpty ? nil : note.trimmingCharacters(in: .whitespaces))
    }

    private var showsQuantity: Bool { type != .fee }
    private var showsPrice: Bool { type != .split }
    private var showsFees: Bool { type != .fee && type != .positionAdjustment }

    /// Text that is typed but is not a number must not be read as "empty".
    private var unreadable: Bool {
        [quantity, price, fees, fx].contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty && PortfolioFormat.parse($0) == nil }
    }

    var body: some View {
        let draft = draft
        let problem = unreadable ? "One of the amounts is not a number." : Self.message(draft.problems, type)
        NavigationStack {
            Form {
                Section {
                    TextField("Symbol, e.g. AAPL", text: $symbol)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        // An estimate stays tied to its plan's stock.
                        .disabled(request.editing?.isOpenEstimate == true)
                    Picker("Type", selection: $type) {
                        ForEach(Self.types, id: \.self) { Text($0.label).tag($0) }
                    }
                    DatePicker("Date", selection: $date)
                }
                Section {
                    if showsQuantity {
                        amount(quantityLabel, $quantity)
                    }
                    if showsPrice {
                        amount(priceLabel, $price)
                    }
                    if type != .split {
                        LabeledContent("Currency") {
                            TextField("USD", text: $currency)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if showsFees {
                        amount("Fees", $fees)
                    }
                    if type != .split {
                        amount("Exchange rate to \(store.homeCurrency) (optional)", $fx)
                    }
                    TextField("Note (optional)", text: $note)
                } footer: {
                    Text(hint)
                }
                Section("After saving") {
                    if let position = store.book.previewPosition(draft, editingId: request.editing?.id), problem == nil {
                        LabeledContent("Shares", value: PortfolioFormat.quantity(position.quantity))
                        LabeledContent("Average cost", value: PortfolioFormat.price(position.averageCost, position.currency))
                        LabeledContent("Cost basis", value: PortfolioFormat.money(position.investedAmount, position.currency))
                        if position.realizedGain != 0 {
                            LabeledContent("Realized gain", value: PortfolioFormat.money(position.realizedGain, position.currency, signed: true))
                        }
                        if position.hasInconsistency {
                            Label("This would leave the position inconsistent, for example selling more shares than you hold or mixing currencies.",
                                  systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    } else {
                        Text(problem ?? "Fill in the fields to see the resulting position.")
                            .foregroundStyle(.secondary)
                    }
                    if failed {
                        Text("The transaction could not be saved. It may have been changed or reversed meanwhile.")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(request.editing == nil ? "New transaction" : "Edit transaction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(draft) }
                        .disabled(problem != nil || !store.isWritable)
                }
            }
            .onAppear(perform: load)
            .onChange(of: ticker) { _, _ in fillCurrency() }
        }
    }

    private func amount(_ label: String, _ text: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField("0", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
        }
    }

    private var quantityLabel: String {
        switch type {
        case .split: "New shares per old share"
        case .positionAdjustment: "Shares held now"
        case .dividend: "Shares (optional)"
        default: "Shares"
        }
    }

    private var priceLabel: String {
        switch type {
        case .dividend: "Dividend per share, or total"
        case .fee: "Fee amount"
        case .positionAdjustment: "Average cost"
        default: "Price per share"
        }
    }

    private var hint: String {
        switch type {
        case .buy, .openingBalance: "Fees are added to the cost of the shares."
        case .sell: "The gain is the proceeds minus fees and the average cost of the shares sold."
        case .dividend: "Leave the shares empty to enter the total amount received."
        case .fee: "A cost that is not part of a trade, such as a custody fee."
        case .split: "For a 2-for-1 split enter 2; for a 1-for-10 reverse split enter 0.1."
        case .positionAdjustment: "Sets the shares and average cost from this moment on, whatever came before."
        case .correction: ""
        }
    }

    private func load() {
        if let row = request.editing {
            symbol = row.symbol
            type = row.type
            date = row.tradeTime
            quantity = PortfolioFormat.field(row.quantity)
            price = PortfolioFormat.field(row.unitPrice)
            currency = row.currency
            fees = row.fees == 0 ? "" : PortfolioFormat.field(row.fees)
            fx = PortfolioFormat.field(row.fxRate)
            note = row.note ?? ""
        } else if let preset = request.symbol {
            symbol = preset
            fillCurrency()
        }
    }

    /// Suggests the currency the stock is already held or quoted in.
    private func fillCurrency() {
        guard currency.isEmpty else { return }
        if let held = store.positions[ticker]?.currency, !held.isEmpty {
            currency = held
        } else if let quoted = store.quotes[ticker]?.currency, !quoted.isEmpty {
            currency = quoted
        }
    }

    private func save(_ draft: LedgerDraft) {
        let saved = request.editing.map { store.edit($0.id, draft) } ?? store.add(draft)
        if saved { dismiss() } else { failed = true }
    }

    private static func message(_ problems: [LedgerDraft.Problem], _ type: LedgerTransactionType) -> String? {
        guard let first = problems.first else { return nil }
        return switch first {
        case .symbolRequired: "Enter a symbol."
        case .quantityRequired: type == .split ? "Enter the split ratio." : "Enter the number of shares."
        case .quantityPositive: type == .positionAdjustment ? "Shares can't be negative." : "The quantity must be more than zero."
        case .priceRequired: "Enter the price."
        case .priceNegative: "The price can't be negative."
        case .feesNegative: "Fees can't be negative."
        case .fxInvalid: "The exchange rate must be more than zero."
        case .currencyRequired: "Enter the currency, for example USD."
        case .amountRequired: "Enter the fee amount."
        }
    }
}
