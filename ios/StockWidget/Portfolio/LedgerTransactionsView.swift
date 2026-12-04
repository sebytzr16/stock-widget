import SwiftUI
import UniformTypeIdentifiers

extension LedgerTransactionType {
    var label: String {
        switch self {
        case .buy: "Buy"
        case .sell: "Sell"
        case .dividend: "Dividend"
        case .fee: "Fee"
        case .split: "Split"
        case .openingBalance: "Opening balance"
        case .correction: "Correction"
        case .positionAdjustment: "Position adjustment"
        }
    }

    var tint: Color {
        switch self {
        case .buy, .openingBalance: .green
        case .sell: .red
        case .dividend: .blue
        case .fee: .orange
        case .split, .positionAdjustment: .purple
        case .correction: .gray
        }
    }
}

extension LedgerTransactionStatus {
    var label: String {
        switch self {
        case .confirmed: "Confirmed"
        case .estimated: "Estimated"
        case .pending: "Pending"
        case .skipped: "Skipped"
        }
    }
}

extension LedgerTransaction {
    /// One line saying what the row did, e.g. "10 × $182.50".
    var detail: String {
        switch type {
        case .buy, .sell, .openingBalance:
            "\(PortfolioFormat.quantity(quantity)) × \(PortfolioFormat.price(unitPrice, currency))"
        case .dividend:
            quantity == nil ? PortfolioFormat.money(unitPrice, currency)
                : "\(PortfolioFormat.quantity(quantity)) × \(PortfolioFormat.price(unitPrice, currency))"
        case .fee: PortfolioFormat.money(fees != 0 ? fees : unitPrice, currency)
        case .split: "\(PortfolioFormat.quantity(quantity)) for 1"
        case .correction: "Cancels an earlier entry"
        case .positionAdjustment:
            "Set to \(PortfolioFormat.quantity(quantity)) at \(PortfolioFormat.price(unitPrice, currency))"
        }
    }
}

/// One transaction as shown in lists.
struct LedgerTransactionRow: View {
    let transaction: LedgerTransaction
    let reversed: Bool

    var body: some View {
        let muted = reversed || transaction.status == .skipped || transaction.type == .correction
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(transaction.symbol).font(.headline).lineLimit(1)
                    badge(transaction.type.label, transaction.type.tint)
                    if reversed {
                        badge("Reversed", .gray)
                    } else if transaction.status != .confirmed {
                        badge(transaction.status.label, transaction.status == .skipped ? .gray : .orange)
                    }
                }
                Text(extras)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Text(transaction.detail)
                .font(.subheadline.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .opacity(muted ? 0.55 : 1)
        .accessibilityElement(children: .combine)
    }

    private var extras: String {
        var parts = [transaction.tradeTime.formatted(date: .abbreviated, time: .shortened)]
        if transaction.fees != 0, transaction.type != .fee {
            parts.append("Fees \(PortfolioFormat.money(transaction.fees, transaction.currency))")
        }
        if let fx = transaction.fxRate { parts.append("FX \(PortfolioFormat.quantity(fx))") }
        if transaction.occurrenceId != nil { parts.append("Recurring") }
        if transaction.source == .imported { parts.append("Imported") }
        if let note = transaction.note, !note.isEmpty, transaction.type != .correction { parts.append(note) }
        return parts.joined(separator: " · ")
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: .capsule)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
    }
}

/// The CSV text handed to the system's export sheet.
struct CsvLedgerDocument: FileDocument {
    static let readableContentTypes = [UTType.commaSeparatedText]
    var text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private struct CsvImportSource: Identifiable {
    let id = UUID()
    let text: String
}

/// Every transaction, newest first, with filters, CSV import and export.
struct LedgerTransactionsView: View {
    @State private var store = LedgerStore.shared
    @State private var query: String
    @State private var type: LedgerTransactionType?
    @State private var status: LedgerTransactionStatus?
    @State private var limitFrom = false
    @State private var limitTo = false
    @State private var from = Date.now
    @State private var to = Date.now
    @State private var editor: LedgerEditorRequest?
    @State private var reversing: LedgerTransaction?
    @State private var deleting: LedgerTransaction?
    @State private var exporting = false
    @State private var importing = false
    @State private var importSource: CsvImportSource?
    @State private var message: String?

    init(symbol: String? = nil) {
        _query = State(initialValue: symbol ?? "")
    }

    private var filtered: [LedgerTransaction] {
        let symbol = query.trimmingCharacters(in: .whitespaces).uppercased()
        let calendar = Calendar.current
        let start = limitFrom ? calendar.startOfDay(for: from) : nil
        let end = limitTo ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: to)) : nil
        return store.transactions
            .filter { row in
                (symbol.isEmpty || row.symbol.uppercased().contains(symbol)) &&
                    (type == nil || row.type == type) && (status == nil || row.status == status) &&
                    (start.map { row.tradeTime >= $0 } ?? true) && (end.map { row.tradeTime < $0 } ?? true)
            }
            .sorted { $0.tradeTime > $1.tradeTime }
    }

    var body: some View {
        let rows = filtered
        List {
            Section {
                DisclosureGroup("Filters\(activeFilters > 0 ? " (\(activeFilters))" : "")") {
                    Picker("Type", selection: $type) {
                        Text("All").tag(LedgerTransactionType?.none)
                        ForEach(LedgerTransactionType.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                    }
                    Picker("Status", selection: $status) {
                        Text("All").tag(LedgerTransactionStatus?.none)
                        ForEach(LedgerTransactionStatus.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                    }
                    Toggle("From a date", isOn: $limitFrom)
                    if limitFrom { DatePicker("From", selection: $from, displayedComponents: .date) }
                    Toggle("Up to a date", isOn: $limitTo)
                    if limitTo { DatePicker("To", selection: $to, displayedComponents: .date) }
                }
            }
            Section {
                if rows.isEmpty {
                    Text(store.transactions.isEmpty ? "No transactions yet. Tap + to add one, or import a CSV file from the menu."
                                                    : "No transactions match the filters.")
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    let reversed = store.isReversed(row.id)
                    LedgerTransactionRow(transaction: row, reversed: reversed)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if canChange(row, reversed) {
                                Button("Reverse", systemImage: "arrow.uturn.backward") { reversing = row }.tint(.red)
                                Button("Edit", systemImage: "pencil") { editor = LedgerEditorRequest(editing: row) }.tint(.blue)
                            }
                            if isRecurring(row) {
                                Button("Delete", systemImage: "trash") { deleting = row }.tint(.orange)
                            }
                        }
                        .contextMenu {
                            if canChange(row, reversed) {
                                Button("Edit", systemImage: "pencil") { editor = LedgerEditorRequest(editing: row) }
                                Button("Reverse", systemImage: "arrow.uturn.backward", role: .destructive) { reversing = row }
                            }
                            if isRecurring(row) {
                                Button("Delete recurring purchase", systemImage: "trash", role: .destructive) { deleting = row }
                            }
                            Button("Open \(row.symbol)", systemImage: "chart.xyaxis.line") { AppStore.shared.open(row.symbol) }
                        }
                }
            } footer: {
                if !rows.isEmpty {
                    Text("Swipe a row to edit or reverse it. A confirmed transaction is never erased: reversing adds a correction, so the history stays complete.")
                }
            }
        }
        .navigationTitle("Transactions")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Symbol")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.characters)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add transaction", systemImage: "plus") {
                    editor = LedgerEditorRequest(symbol: query.isEmpty ? nil : query.uppercased())
                }
                .disabled(!store.isWritable)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Import CSV…", systemImage: "square.and.arrow.down") { importing = true }
                        .disabled(!store.isWritable)
                    Button("Export CSV", systemImage: "square.and.arrow.up") { exporting = true }
                        .disabled(store.transactions.isEmpty)
                }
            }
        }
        .sheet(item: $editor) { LedgerTransactionEditor(request: $0) }
        .sheet(item: $importSource) { source in
            CsvImportView(text: source.text) { count in
                message = count == 1 ? "Imported 1 transaction." : "Imported \(count) transactions."
            }
        }
        .fileExporter(isPresented: $exporting, document: CsvLedgerDocument(text: CsvExport.encode(store.transactions)),
                      contentType: .commaSeparatedText, defaultFilename: CsvExport.fileName()) { result in
            if case .failure(let error) = result { message = "Export failed: \(error.localizedDescription)" }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]) { result in
            switch result {
            case .success(let url): read(url)
            case .failure(let error): message = "The file could not be opened: \(error.localizedDescription)"
            }
        }
        .alert(message ?? "", isPresented: Binding { message != nil } set: { if !$0 { message = nil } }) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog("Reverse this transaction?", isPresented: Binding { reversing != nil } set: { if !$0 { reversing = nil } },
                            titleVisibility: .visible, presenting: reversing) { row in
            Button("Reverse", role: .destructive) {
                if !store.reverse(row.id) { message = "This transaction can't be reversed." }
            }
        } message: { row in
            Text(row.isOpenEstimate
                 ? "\(row.symbol) \(row.type.label.lowercased()): the estimate is marked as skipped and no longer counts."
                 : "\(row.symbol) \(row.type.label.lowercased()), \(row.detail): a correction is added so it no longer counts. Both stay in the history.")
        }
        .confirmationDialog("Delete this recurring purchase?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                            titleVisibility: .visible, presenting: deleting) { row in
            Button("Delete", role: .destructive) {
                if !store.deleteRecurring(row.id) { message = "This purchase can't be deleted." }
            }
        } message: { _ in
            Text("Its rows are removed and the plan treats the purchase as not made yet, so it is estimated again.")
        }
    }

    private var activeFilters: Int {
        [type != nil, status != nil, limitFrom, limitTo].filter { $0 }.count
    }

    private func canChange(_ row: LedgerTransaction, _ reversed: Bool) -> Bool {
        store.isWritable && row.type != .correction && !reversed && row.status != .skipped
    }

    private func isRecurring(_ row: LedgerTransaction) -> Bool {
        store.isWritable && row.type != .correction && row.occurrenceId != nil
    }

    private func read(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            message = "The file could not be read."
            return
        }
        // Broker exports are usually UTF-8; older ones are Windows Latin 1.
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252),
              !CsvTables.parse(text).headers.isEmpty else {
            message = "The file is empty or not a text file."
            return
        }
        importSource = CsvImportSource(text: text)
    }
}

/// Preview of a CSV file before anything is written: column mapping, problems, duplicates and
/// which recurring estimates the rows would replace.
struct CsvImportView: View {
    let text: String
    let onImported: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var store = LedgerStore.shared
    @State private var table: CsvTable
    @State private var mapping: CsvMapping
    @State private var style: CsvDecimalStyle
    @State private var reconcile: Set<Int>
    @State private var showAll = false

    init(text: String, onImported: @escaping (Int) -> Void) {
        self.text = text
        self.onImported = onImported
        let table = CsvTables.parse(text)
        let mapping = CsvMapping.suggested(for: table.headers)
        let style = Self.detectStyle(table, mapping)
        _table = State(initialValue: table)
        _mapping = State(initialValue: mapping)
        _style = State(initialValue: style)
        let plan = CsvImport.plan(book: LedgerStore.shared.book, table: table, mapping: mapping, style: style)
        _reconcile = State(initialValue: plan.defaultReconcileLines)
    }

    private static func detectStyle(_ table: CsvTable, _ mapping: CsvMapping) -> CsvDecimalStyle {
        let columns = [CsvField.quantity, .price, .fees, .fx].compactMap { mapping.columns[$0] }
        return CsvTables.detectDecimalStyle(table.rows.flatMap { row in columns.compactMap { $0 < row.count ? row[$0] : nil } })
    }

    var body: some View {
        let plan = CsvImport.plan(book: store.book, table: table, mapping: mapping, style: style)
        let ready = plan.importable.count
        let duplicates = plan.rows.filter(\.duplicate).count
        let problems = plan.rows.filter { !$0.issues.isEmpty }.count
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Rows", value: "\(plan.rows.count)")
                    LabeledContent("Ready to import", value: "\(ready)")
                    if duplicates > 0 { LabeledContent("Already in the ledger", value: "\(duplicates)") }
                    if problems > 0 { LabeledContent("With problems", value: "\(problems)") }
                } footer: {
                    Text("Nothing is saved until you tap Import. Duplicates and rows with problems are left out.")
                }
                Section("Columns") {
                    ForEach(CsvField.allCases, id: \.self) { field in
                        Picker(Self.label(field), selection: column(field)) {
                            Text("None").tag(Int?.none)
                            ForEach(Array(table.headers.enumerated()), id: \.offset) { index, header in
                                Text(header.isEmpty ? "Column \(index + 1)" : header).tag(Optional(index))
                            }
                        }
                    }
                    Picker("Numbers look like", selection: $style) {
                        Text("1,234.56").tag(CsvDecimalStyle.dot)
                        Text("1.234,56").tag(CsvDecimalStyle.comma)
                    }
                    Picker("Separator", selection: delimiter) {
                        Text("Comma").tag(Character(","))
                        Text("Semicolon").tag(Character(";"))
                        Text("Tab").tag(Character("\t"))
                    }
                }
                if !mapping.isUsable {
                    Section {
                        Label("Choose the date, symbol and type columns to continue.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                } else {
                    Section("Preview") {
                        let shown = showAll ? plan.rows : Array(plan.rows.prefix(30))
                        ForEach(shown) { row in
                            CsvImportRowView(row: row, reconcile: Binding {
                                reconcile.contains(row.line)
                            } set: { on in
                                if on { reconcile.insert(row.line) } else { reconcile.remove(row.line) }
                            })
                        }
                        if plan.rows.count > shown.count {
                            Button("Show all \(plan.rows.count) rows") { showAll = true }
                        }
                    }
                }
            }
            .navigationTitle("Import CSV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import \(ready)") {
                        let count = store.commitImport(plan, reconcileLines: reconcile)
                        dismiss()
                        onImported(count)
                    }
                    .disabled(ready == 0 || !mapping.isUsable)
                }
            }
        }
    }

    private func column(_ field: CsvField) -> Binding<Int?> {
        Binding { mapping.columns[field] } set: { index in
            mapping.columns[field] = index
            remap()
        }
    }

    private var delimiter: Binding<Character> {
        Binding { table.delimiter } set: { separator in
            table = CsvTables.parse(text, delimiter: separator)
            mapping = CsvMapping.suggested(for: table.headers)
            remap()
        }
    }

    /// The matches to recurring estimates depend on the mapping; start again from the defaults.
    private func remap() {
        reconcile = CsvImport.plan(book: store.book, table: table, mapping: mapping, style: style).defaultReconcileLines
    }

    private static func label(_ field: CsvField) -> String {
        switch field {
        case .date: "Date (required)"
        case .symbol: "Symbol (required)"
        case .type: "Type (required)"
        case .quantity: "Quantity"
        case .price: "Price"
        case .currency: "Currency"
        case .fees: "Fees"
        case .fx: "Exchange rate"
        case .note: "Note"
        case .status: "Status"
        }
    }
}

private struct CsvImportRowView: View {
    let row: CsvImportRow
    @Binding var reconcile: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Line \(row.line)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if let draft = row.draft {
                    Text("\(draft.symbol) · \(draft.type.label)").font(.subheadline.weight(.medium))
                    Spacer()
                    Text(draft.tradeTime.formatted(date: .numeric, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let draft = row.draft {
                Text(draft.transaction(id: "preview").detail + (draft.fees != 0 ? " · Fees \(PortfolioFormat.money(draft.fees, draft.currency))" : ""))
                    .font(.caption.monospacedDigit())
            }
            if !row.issues.isEmpty {
                Label(row.issues.map(Self.label).joined(separator: ", "), systemImage: "xmark.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if row.duplicate {
                Label("Already in the ledger, skipped", systemImage: "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if let estimate = row.reconcile {
                Toggle(isOn: $reconcile) {
                    Text("Replace the recurring estimate of \(estimate.tradeTime.formatted(date: .abbreviated, time: .omitted)) (\(estimate.detail))")
                        .font(.caption)
                    if !reconcile {
                        Text("Off: this row is left out, because it would count the purchase twice.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .opacity(row.isImportable ? 1 : 0.7)
    }

    private static func label(_ issue: CsvIssue) -> String {
        switch issue {
        case .missingSymbol: "no symbol"
        case .unknownType: "unknown type"
        case .badDate: "unreadable date"
        case .badQuantity: "bad quantity"
        case .badPrice: "bad price"
        case .badFees: "bad fees"
        case .badFx: "bad exchange rate"
        case .missingAmount: "no price or amount"
        case .unsupportedStatus: "not an executed trade"
        }
    }
}
