import Foundation

/// RFC 4180 CSV for the ledger. Amounts are always plain dot decimals, whatever the locale.
enum CsvExport {
    static let header = ["id", "symbol", "type", "date", "status", "source", "quantity", "price",
                         "currency", "fees", "fx", "note"]

    static func encode(_ transactions: [LedgerTransaction], delimiter: Character = ",") -> String {
        ([header] + transactions.map(row)).map { encodeRow($0, delimiter: delimiter) + "\r\n" }.joined()
    }

    static func row(_ t: LedgerTransaction) -> [String] {
        [t.id, t.symbol, t.type.rawValue, CsvTimes.instant(t.tradeTime), t.status.rawValue, t.source.rawValue,
         t.quantity?.ledgerText ?? "", t.unitPrice?.ledgerText ?? "", t.currency, t.fees.ledgerText,
         t.fxRate?.ledgerText ?? "", t.note ?? ""]
    }

    /// Quotes a field only when it contains the delimiter, a quote or a line break.
    static func encodeRow(_ values: [String], delimiter: Character) -> String {
        values.map { field in
            let needsQuotes = field.unicodeScalars.contains { scalar in
                scalar == "\"" || scalar == "\n" || scalar == "\r" || Character(scalar) == delimiter
            }
            return needsQuotes ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : field
        }
        .joined(separator: String(delimiter))
    }

    static func fileName(_ day: PlanDay = PlanDay(Date(), in: .current)) -> String {
        "stock-widget-transactions-\(day.iso).csv"
    }
}

enum CsvField: String, CaseIterable, Hashable {
    case date, symbol, type, quantity, price, currency, fees, fx, note, status
}

enum CsvDecimalStyle: Hashable {
    /// 1,234.56
    case dot
    /// 1.234,56
    case comma
}

struct CsvTable: Hashable {
    var delimiter: Character
    var headers: [String]
    var rows: [[String]]
}

/// Which file column feeds which ledger field.
struct CsvMapping: Hashable {
    var columns: [CsvField: Int] = [:]

    var isUsable: Bool { columns[.date] != nil && columns[.symbol] != nil && columns[.type] != nil }

    private static let keywords: [(CsvField, [String])] = [
        (.date, ["date", "time", "tradedate", "executiondate", "datum", "timestamp"]),
        (.symbol, ["symbol", "ticker", "instrument", "security", "isin"]),
        (.type, ["type", "action", "side", "transactiontype", "kind"]),
        (.quantity, ["quantity", "qty", "shares", "units", "amount", "volume"]),
        (.price, ["price", "unitprice", "tradeprice", "kurs", "rateperunit"]),
        (.currency, ["currency", "ccy", "cur"]),
        (.fees, ["fee", "fees", "commission", "charge", "cost"]),
        (.fx, ["fx", "fxrate", "exchangerate", "conversionrate"]),
        (.note, ["note", "notes", "comment", "description", "memo"]),
        (.status, ["status", "state", "transactionstatus"]),
    ]

    /// A first guess from the header names.
    static func suggested(for headers: [String]) -> CsvMapping {
        let normalized = headers.map { header in
            String(String.UnicodeScalarView(header.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
        }
        var mapping = CsvMapping()
        for (field, words) in keywords {
            let index = normalized.firstIndex { header in
                !header.isEmpty && words.contains { header == $0 || header.hasPrefix($0) }
            }
            if let index, !mapping.columns.values.contains(index) { mapping.columns[field] = index }
        }
        return mapping
    }
}

enum CsvIssue: Hashable {
    case missingSymbol, unknownType, badDate, badQuantity, badPrice, badFees, badFx, missingAmount
    /// The row is an estimate, pending or skipped row of an export, not an executed trade.
    case unsupportedStatus
}

/// One file row as it would be imported. Nothing is written until the preview is confirmed.
struct CsvImportRow: Identifiable, Hashable {
    /// Line in the file, counting the header as line 1.
    var line: Int
    var draft: LedgerDraft?
    var issues: [CsvIssue]
    var duplicate = false
    /// An estimate from a recurring plan that this row would replace.
    var reconcile: LedgerTransaction?

    var id: Int { line }
    var isImportable: Bool { issues.isEmpty && !duplicate && draft != nil }
}

struct CsvImportPlan: Hashable {
    var rows: [CsvImportRow]

    var importable: [CsvImportRow] { rows.filter(\.isImportable) }

    /// Rows matched to an estimate; the preview ticks these to start with.
    var defaultReconcileLines: Set<Int> {
        Set(importable.filter { $0.reconcile != nil }.map(\.line))
    }

    /// The rows to write, and the estimates to cancel in the same step.
    func selection(reconcileLines: Set<Int>) -> (transactions: [LedgerTransaction], reconcileIds: Set<String>) {
        let chosen = importable
        let transactions = chosen.compactMap { row -> LedgerTransaction? in
            let occurrenceId = reconcileLines.contains(row.line) ? row.reconcile?.occurrenceId : nil
            return row.draft?.transaction(source: .imported, occurrenceId: occurrenceId)
        }
        let ids = chosen.filter { reconcileLines.contains($0.line) }.compactMap { $0.reconcile?.id }
        return (transactions, Set(ids))
    }
}

enum CsvImport {
    /// Builds the preview from a parsed file and the current ledger.
    static func plan(book: LedgerBook, table: CsvTable, mapping: CsvMapping, style: CsvDecimalStyle,
                     zone: TimeZone = .current) -> CsvImportPlan {
        // Every row counts for duplicate detection, not only confirmed ones: importing an exported
        // estimate or skipped row must not create a second, confirmed copy of it.
        let existing = book.transactions.filter { $0.type != .correction }
        let recurring = book.transactions.filter(\.isReconcilable)
        let reversed = Set(book.transactions.filter { $0.type == .correction }.compactMap(\.reversedId))
        var rows: [CsvImportRow] = []
        var seenInFile: [LedgerTransaction] = []
        for (index, cells) in table.rows.enumerated() {
            func cell(_ field: CsvField) -> String? {
                guard let column = mapping.columns[field], column < cells.count else { return nil }
                let text = cells[column].trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            if cells.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { continue }

            let symbol = cell(.symbol)?.uppercased() ?? ""
            let type = CsvWords.type(cell(.type))
            let tradeTime = cell(.date).flatMap { CsvTimes.parse($0, zone: zone) }
            let quantityText = cell(.quantity), priceText = cell(.price)
            let feesText = cell(.fees), fxText = cell(.fx)
            let quantity = quantityText.flatMap { CsvNumbers.parse($0, style: style) }
            let price = priceText.flatMap { CsvNumbers.parse($0, style: style) }
            let fees = feesText.flatMap { CsvNumbers.parse($0, style: style) }
            let fx = fxText.flatMap { CsvNumbers.parse($0, style: style) }
            let status = CsvWords.status(cell(.status))

            var issues: [CsvIssue] = []
            if symbol.isEmpty { issues.append(.missingSymbol) }
            // Corrections are written by the ledger itself and never imported.
            if type == nil || type == .correction { issues.append(.unknownType) }
            // An import always writes executed trades; it never confirms someone's plan silently.
            if let status, status != .confirmed { issues.append(.unsupportedStatus) }
            if tradeTime == nil { issues.append(.badDate) }
            if quantityText != nil, quantity == nil { issues.append(.badQuantity) }
            if priceText != nil, price == nil { issues.append(.badPrice) }
            if feesText != nil, fees == nil || fees! < 0 { issues.append(.badFees) }
            if fxText != nil, fx == nil || fx! <= 0 { issues.append(.badFx) }

            var draft: LedgerDraft?
            if !symbol.isEmpty, let type, let tradeTime {
                let made = LedgerDraft(symbol: symbol, type: type, tradeTime: tradeTime, quantity: quantity,
                                       unitPrice: price, currency: cell(.currency).map(normalizeCurrency) ?? "",
                                       fees: fees ?? 0, fxRate: fx, note: cell(.note))
                draft = made
                for problem in made.problems {
                    let issue: CsvIssue? = switch problem {
                    case .symbolRequired: .missingSymbol
                    case .quantityRequired, .quantityPositive: .badQuantity
                    case .priceRequired, .amountRequired: .missingAmount
                    case .priceNegative: .badPrice
                    case .feesNegative: .badFees
                    case .fxInvalid: .badFx
                    // A broker file may leave the currency out; the ledger accepts a blank one.
                    case .currencyRequired: nil
                    }
                    if let issue, !issues.contains(issue) { issues.append(issue) }
                }
            }
            let candidate = issues.isEmpty ? draft?.transaction(id: "file-\(index)") : nil
            let reconcile = candidate.flatMap { findEstimate(recurring, $0, reversed: reversed) }
            // A row matched to an estimate replaces it. Any other repeat of an existing row,
            // or of an earlier row in the same file, is a duplicate.
            var duplicate = false
            if let candidate, reconcile == nil {
                duplicate = existing.contains { isDuplicate($0, candidate) || ($0.isOpenEstimate && matchesEstimate($0, candidate)) }
                    || seenInFile.contains { isDuplicate($0, candidate) }
            }
            if let candidate { seenInFile.append(candidate) }
            rows.append(CsvImportRow(line: index + 2, draft: draft, issues: issues, duplicate: duplicate, reconcile: reconcile))
        }
        return CsvImportPlan(rows: rows)
    }

    /// Checked again when the import is committed, so an outdated preview can't write a row twice.
    /// Rows being replaced are passed in `ignoreIds`.
    static func duplicates(in book: LedgerBook, of rows: [LedgerTransaction], ignoreIds: Set<String> = []) -> [LedgerTransaction] {
        let existing = book.transactions.filter { $0.type != .correction && !ignoreIds.contains($0.id) }
        var accepted: [LedgerTransaction] = [], duplicates: [LedgerTransaction] = []
        for row in rows {
            let repeated = (existing + accepted).contains {
                isDuplicate($0, row) || ($0.isOpenEstimate && matchesEstimate($0, row))
            }
            if repeated { duplicates.append(row) } else { accepted.append(row) }
        }
        return duplicates
    }

    /// Same stock, same kind, same numbers, at most a day apart.
    private static func isDuplicate(_ existing: LedgerTransaction, _ candidate: LedgerTransaction) -> Bool {
        existing.symbol == candidate.symbol && existing.type == candidate.type &&
            abs(daysBetween(existing, candidate)) <= 1 &&
            existing.quantity == candidate.quantity && existing.unitPrice == candidate.unitPrice
    }

    private static func findEstimate(_ existing: [LedgerTransaction], _ candidate: LedgerTransaction,
                                     reversed: Set<String>) -> LedgerTransaction? {
        existing.filter { $0.isReconcilable && !reversed.contains($0.id) && matchesEstimate($0, candidate) }
            .min { abs(daysBetween($0, candidate)) < abs(daysBetween($1, candidate)) }
    }

    /// A row can replace an estimate only when the trade itself lines up, not just the cash:
    /// same kind, compatible currency, within three days and within 5% of the amount.
    private static func matchesEstimate(_ estimate: LedgerTransaction, _ row: LedgerTransaction) -> Bool {
        let currencyFits = estimate.currency.isEmpty || row.currency.isEmpty ||
            estimate.currency.caseInsensitiveCompare(row.currency) == .orderedSame
        return estimate.symbol == row.symbol && estimate.type == row.type && currencyFits &&
            abs(daysBetween(estimate, row)) <= 3 &&
            similarAmount(estimate.quantity, estimate.unitPrice, row.quantity, row.unitPrice)
    }

    private static func similarAmount(_ estimateQuantity: Decimal?, _ estimatePrice: Decimal?,
                                      _ actualQuantity: Decimal?, _ actualPrice: Decimal?) -> Bool {
        func amount(_ quantity: Decimal?, _ price: Decimal?) -> Decimal? {
            guard let price else { return nil }
            return quantity.map { $0 * price } ?? price
        }
        func close(_ a: Decimal, _ b: Decimal) -> Bool {
            abs(a - b) <= max(abs(a), abs(b)) * Decimal(string: "0.05")!
        }
        if let estimate = amount(estimateQuantity, estimatePrice), let actual = amount(actualQuantity, actualPrice) {
            return close(estimate, actual)
        }
        if let estimateQuantity, let actualQuantity { return close(estimateQuantity, actualQuantity) }
        return false
    }

    private static func daysBetween(_ a: LedgerTransaction, _ b: LedgerTransaction) -> Int {
        PlanDay(a.tradeTime, in: .current).epochDay - PlanDay(b.tradeTime, in: .current).epochDay
    }

    private static func normalizeCurrency(_ raw: String) -> String {
        // Pence stay pence; "GBP" in any other spelling means pounds.
        raw == "GBp" || raw.uppercased() == "GBX" ? "GBp" : raw.uppercased()
    }
}

private extension LedgerTransaction {
    /// A row an import may replace: an open estimate, or the app's confirmed record of a
    /// recurring purchase. A row that was itself imported is never replaced again.
    var isReconcilable: Bool {
        isOpenEstimate || (occurrenceId != nil && status == .confirmed && source != .imported)
    }
}

/// CSV parsing, with delimiter and decimal-style detection.
enum CsvTables {
    static func parse(_ text: String, delimiter: Character? = nil) -> CsvTable {
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let separator = delimiter ?? detectDelimiter(body)
        let records = readRecords(body, delimiter: separator)
        return CsvTable(delimiter: separator, headers: records.first ?? [],
                        rows: records.dropFirst().filter { row in
                            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        })
    }

    /// The separator that appears most often outside quotes in the header line.
    static func detectDelimiter(_ text: String) -> Character {
        var counts: [Unicode.Scalar: Int] = [:]
        var quoted = false
        for scalar in text.unicodeScalars {
            if scalar == "\"" { quoted.toggle() }
            else if !quoted, scalar == "\n" || scalar == "\r" { break }
            else if !quoted { counts[scalar, default: 0] += 1 }
        }
        let candidates: [Unicode.Scalar] = [",", ";", "\t"]
        let best = candidates.map { counts[$0] ?? 0 }.max() ?? 0
        guard best > 0, let winner = candidates.first(where: { counts[$0] == best }) else { return "," }
        return Character(winner)
    }

    /// Looks at the numbers of a file to tell 1,234.56 from 1.234,56.
    static func detectDecimalStyle(_ values: [String]) -> CsvDecimalStyle {
        var dot = 0, comma = 0
        for raw in values {
            let value = raw.trimmingCharacters(in: .whitespaces)
            let lastDot = value.lastIndex(of: "."), lastComma = value.lastIndex(of: ",")
            switch (lastDot, lastComma) {
            case let (d?, c?): if d > c { dot += 1 } else { comma += 1 }
            case (nil, _?):
                // "1,234" is a grouped whole number; "1,5" can only be a decimal comma.
                if value.range(of: #"^-?\d{1,3}(,\d{3})+$"#, options: .regularExpression) != nil { dot += 1 } else { comma += 1 }
            case (_?, nil):
                if value.range(of: #"^-?\d{1,3}(\.\d{3})+$"#, options: .regularExpression) != nil { comma += 1 } else { dot += 1 }
            case (nil, nil): break
            }
        }
        return comma > dot ? .comma : .dot
    }

    // Works on unicode scalars: Swift treats "\r\n" as one Character, which would hide line ends.
    private static func readRecords(_ text: String, delimiter: Character) -> [[String]] {
        let separator = delimiter.unicodeScalars.first ?? ","
        let scalars = Array(text.unicodeScalars)
        var records: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false, started = false
        func endField() {
            row.append(String(field))
            field = String.UnicodeScalarView()
            started = false
        }
        func endRow() {
            endField()
            records.append(row)
            row = []
        }
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            if quoted {
                if c == "\"", i + 1 < scalars.count, scalars[i + 1] == "\"" {
                    field.append(c)
                    i += 1
                } else if c == "\"" {
                    quoted = false
                } else {
                    field.append(c)
                }
            } else if c == "\"", field.isEmpty, !started {
                quoted = true
                started = true
            } else if c == separator {
                endField()
            } else if c == "\r" || c == "\n" {
                if c == "\r", i + 1 < scalars.count, scalars[i + 1] == "\n" { i += 1 }
                endRow()
            } else {
                field.append(c)
                started = true
            }
            i += 1
        }
        if !field.isEmpty || started || !row.isEmpty { endRow() }
        return records
    }
}

enum CsvNumbers {
    private static let noise: Set<Character> = ["'", "€", "$", "£", "¥", "₹", "₦"]

    /// The other separator may only appear as 3-digit grouping. Anything else ("1,23" in a
    /// dot-style column) is rejected rather than guessed. "(5)" is read as -5.
    static func parse(_ text: String, style: CsvDecimalStyle) -> Decimal? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        var negative = false
        if value.hasPrefix("("), value.hasSuffix(")") {
            negative = true
            value = String(value.dropFirst().dropLast())
        }
        value = String(value.filter { !$0.isWhitespace && !noise.contains($0) })
        if value.hasPrefix("+") { value.removeFirst() }
        if value.hasPrefix("-") {
            negative.toggle()
            value.removeFirst()
        }
        let pattern: String, normalized: String
        switch style {
        case .dot:
            pattern = #"^(\d+(\.\d+)?|\d{1,3}(,\d{3})+(\.\d+)?)$"#
            normalized = value.replacingOccurrences(of: ",", with: "")
        case .comma:
            pattern = #"^(\d+(,\d+)?|\d{1,3}(\.\d{3})+(,\d+)?)$"#
            normalized = value.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        }
        guard value.range(of: pattern, options: .regularExpression) != nil,
              let result = Decimal(ledgerText: normalized) else { return nil }
        return negative ? -result : result
    }
}

enum CsvTimes {
    private static let localFormats = [
        "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm",
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm",
        "yyyy-MM-dd", "yyyy/MM/dd",
    ]

    /// Accepts an ISO instant ("2024-03-01T14:30:00Z") or a local date, with or without a time.
    static func parse(_ text: String, zone: TimeZone = .current) -> Date? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            iso.formatOptions = options
            if let date = iso.date(from: value) { return date }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.isLenient = false
        for format in localFormats {
            formatter.dateFormat = format
            // DateFormatter accepts trailing text; requiring the same text back rules that out.
            if let date = formatter.date(from: value), formatter.string(from: date) == value { return date }
        }
        return nil
    }

    /// "2024-03-01T14:30:00Z", with milliseconds only when there are any.
    static func instant(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        let seconds = date.timeIntervalSince1970
        if seconds != seconds.rounded(.down) {
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        }
        return formatter.string(from: date)
    }
}

/// The words brokers use for transaction kinds and states.
enum CsvWords {
    static func type(_ text: String?) -> LedgerTransactionType? {
        switch normalized(text) {
        case "BUY", "BOUGHT", "PURCHASE", "PURCHASED": .buy
        case "SELL", "SOLD", "SALE": .sell
        case "DIV", "DIVIDEND", "DIVIDENDS": .dividend
        case "FEE", "FEES", "COMMISSION", "CHARGE": .fee
        case "SPLIT", "STOCK_SPLIT": .split
        case "OPENING_BALANCE", "OPENING", "START": .openingBalance
        case "CORRECTION", "REVERSAL": .correction
        case "POSITION_ADJUSTMENT", "ADJUSTMENT": .positionAdjustment
        default: nil
        }
    }

    /// Unknown words are ignored; known ones decide whether the row can be imported.
    static func status(_ text: String?) -> LedgerTransactionStatus? {
        switch normalized(text) {
        case "CONFIRMED", "FILLED", "EXECUTED", "SETTLED", "COMPLETED", "DONE": .confirmed
        case "ESTIMATED", "ESTIMATE", "PLANNED", "SCHEDULED": .estimated
        case "PENDING", "OPEN", "NEW": .pending
        case "SKIPPED", "CANCELLED", "CANCELED", "REJECTED", "VOID", "EXPIRED": .skipped
        default: nil
        }
    }

    private static func normalized(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespaces).uppercased().replacingOccurrences(of: " ", with: "_")
    }
}
