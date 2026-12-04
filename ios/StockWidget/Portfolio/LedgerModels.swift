import Foundation

enum LedgerTransactionType: String, Codable, CaseIterable, Hashable {
    case buy = "BUY", sell = "SELL", dividend = "DIVIDEND", fee = "FEE", split = "SPLIT"
    case openingBalance = "OPENING_BALANCE", correction = "CORRECTION"
    case positionAdjustment = "POSITION_ADJUSTMENT"
}

enum LedgerTransactionSource: String, Codable, Hashable {
    case manual = "MANUAL", estimated = "ESTIMATED", imported = "IMPORTED", migrated = "MIGRATED"
}

enum LedgerTransactionStatus: String, Codable, CaseIterable, Hashable {
    case confirmed = "CONFIRMED", estimated = "ESTIMATED", pending = "PENDING", skipped = "SKIPPED"
}

/// Stores a Decimal as a plain string in JSON, so no digit is lost going through a JSON number.
@propertyWrapper
struct LedgerExact: Codable, Hashable {
    var wrappedValue: Decimal

    init(wrappedValue: Decimal) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let value = Decimal(ledgerText: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a decimal")
        }
        wrappedValue = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue.ledgerText)
    }
}

@propertyWrapper
struct LedgerExactOptional: Codable, Hashable {
    var wrappedValue: Decimal?

    init(wrappedValue: Decimal?) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            wrappedValue = nil
        } else if let value = Decimal(ledgerText: try container.decode(String.self)) {
            wrappedValue = value
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a decimal")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let wrappedValue { try container.encode(wrappedValue.ledgerText) } else { try container.encodeNil() }
    }
}

extension KeyedDecodingContainer {
    // A missing key is the same as no value.
    func decode(_ type: LedgerExactOptional.Type, forKey key: Key) throws -> LedgerExactOptional {
        try decodeIfPresent(type, forKey: key) ?? LedgerExactOptional(wrappedValue: nil)
    }
}

extension Decimal {
    /// Parses "-12.5" style text only. `Decimal(string:)` alone would accept "12abc" as 12.
    init?(ledgerText text: String) {
        guard text.range(of: #"^-?\d+(\.\d+)?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        self = value
    }

    /// From a price the network delivered as a Double, without the binary noise (1.1 stays 1.1).
    init?(ledgerPrice price: Double?) {
        guard let price, price.isFinite, let value = Decimal(string: "\(price)") else { return nil }
        self = value
    }

    /// Dot decimal with no grouping and no exponent, the same in every locale.
    var ledgerText: String {
        var value = self
        return NSDecimalString(&value, Locale(identifier: "en_US_POSIX"))
    }

    var ledgerDouble: Double { NSDecimalNumber(decimal: self).doubleValue }

    func ledgerRounded(_ scale: Int, _ mode: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
        var value = self, result = Decimal()
        NSDecimalRound(&result, &value, scale, mode)
        return result
    }
}

struct LedgerTransaction: Identifiable, Hashable, Codable {
    var id: String
    var symbol: String
    var type: LedgerTransactionType
    var tradeTime: Date
    /// A split ratio for a split, or the new share count for a position adjustment.
    @LedgerExactOptional var quantity: Decimal?
    /// Total cash for a dividend with no quantity, or the new average cost for an adjustment.
    @LedgerExactOptional var unitPrice: Decimal?
    var currency = ""
    @LedgerExact var fees: Decimal = 0
    /// Rate from `currency` to the home currency at the time of the trade, when known.
    @LedgerExactOptional var fxRate: Decimal?
    var source = LedgerTransactionSource.manual
    var status = LedgerTransactionStatus.confirmed
    /// Links the row to one scheduled purchase of a recurring plan.
    var occurrenceId: String?
    var note: String?
    /// For a correction: the row it cancels.
    var reversedId: String?
    var hasInconsistency = false

    init(id: String, symbol: String, type: LedgerTransactionType, tradeTime: Date, quantity: Decimal? = nil,
         unitPrice: Decimal? = nil, currency: String = "", fees: Decimal = 0, fxRate: Decimal? = nil,
         source: LedgerTransactionSource = .manual, status: LedgerTransactionStatus = .confirmed,
         occurrenceId: String? = nil, note: String? = nil, reversedId: String? = nil,
         hasInconsistency: Bool = false) {
        self.id = id
        self.symbol = symbol
        self.type = type
        self.tradeTime = tradeTime
        self.quantity = quantity
        self.unitPrice = unitPrice
        self.currency = currency
        self.fees = fees
        self.fxRate = fxRate
        self.source = source
        self.status = status
        self.occurrenceId = occurrenceId
        self.note = note
        self.reversedId = reversedId
        self.hasInconsistency = hasInconsistency
    }

    var isEstimate: Bool { status == .estimated || source == .estimated }
    var isOpenEstimate: Bool { status == .estimated || status == .pending }

    var hasRequiredValues: Bool {
        switch type {
        case .buy, .sell, .openingBalance:
            return (quantity ?? 0) > 0 && unitPrice != nil && unitPrice! >= 0
        case .dividend:
            return unitPrice != nil && unitPrice! >= 0 && (quantity == nil || quantity! > 0)
        case .fee:
            return unitPrice == nil || unitPrice! >= 0
        case .split:
            return (quantity ?? 0) > 0
        case .correction:
            return !(reversedId ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        case .positionAdjustment:
            return quantity != nil && quantity! >= 0 && unitPrice != nil && unitPrice! >= 0
        }
    }
}

/// Yahoo prices some markets in minor units: London in pence ("GBp"), Johannesburg in cents
/// ("ZAc"), Tel Aviv in agorot ("ILA"). The ledger keeps money in the major unit.
enum LedgerCurrency {
    struct Unit {
        let major: String
        let factor: Decimal
    }

    static func unit(_ code: String) -> Unit {
        switch code {
        case "GBp", "GBX": Unit(major: "GBP", factor: Decimal(string: "0.01")!)
        case "ZAc", "ZAC": Unit(major: "ZAR", factor: Decimal(string: "0.01")!)
        case "ILA": Unit(major: "ILS", factor: Decimal(string: "0.01")!)
        default: Unit(major: code.uppercased(), factor: 1)
        }
    }

    static let homeChoices = [
        "USD", "EUR", "GBP", "CHF", "JPY", "CAD", "AUD", "NZD", "SEK", "NOK", "DKK", "PLN",
        "CZK", "HUF", "INR", "CNY", "HKD", "SGD", "KRW", "BRL", "MXN", "ZAR", "TRY", "ILS",
    ]

    /// "eur" becomes "EUR"; anything that isn't a plausible code is nil.
    static func code(_ text: String) -> String? {
        let code = text.trimmingCharacters(in: .whitespaces).uppercased()
        return code.range(of: "^[A-Z0-9]{3,10}$", options: .regularExpression) == nil ? nil : code
    }
}

// MARK: Recurring plans

/// A calendar date without a time or zone.
struct PlanDay: Codable, Hashable, Comparable {
    var year: Int
    var month: Int
    var day: Int

    init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    init(_ date: Date, in zone: TimeZone) {
        let parts = PlanDay.calendar(zone).dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// Days since 1970-01-01.
    init(epochDay: Int) {
        let z = epochDay + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let month = mp < 10 ? mp + 3 : mp - 9
        self.init(year: yoe + era * 400 + (month <= 2 ? 1 : 0), month: month, day: doy - (153 * mp + 2) / 5 + 1)
    }

    init?(iso text: String) {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), day >= 1 else { return nil }
        self.init(year: year, month: month, day: day)
        guard day <= lengthOfMonth else { return nil }
    }

    var epochDay: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    var lengthOfMonth: Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    var isWeekend: Bool {
        // 1970-01-01 was a Thursday.
        let weekday = ((epochDay % 7) + 11) % 7   // 0 = Sunday
        return weekday == 0 || weekday == 6
    }

    var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }

    func adding(_ days: Int) -> PlanDay { PlanDay(epochDay: epochDay + days) }

    func date(hour: Int = 0, minute: Int = 0, in zone: TimeZone) -> Date {
        let parts = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        return PlanDay.calendar(zone).date(from: parts) ?? Date(timeIntervalSince1970: Double(epochDay) * 86_400)
    }

    static func < (a: PlanDay, b: PlanDay) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}

enum PlanCadence: Codable, Hashable {
    case daily, weekly, biweekly, monthly
    case custom(days: Int)
}

/// What to do when a purchase falls on a day the market is closed.
enum PlanHolidayPolicy: String, Codable, CaseIterable, Hashable {
    case next, previous, skip
}

enum PlanRecordingMode: String, Codable, CaseIterable, Hashable {
    /// Every estimated purchase waits in the inbox until it is confirmed.
    case confirm
    /// Estimates count towards the position without asking.
    case autoEstimate
}

/// What the plan needs to know about where its stock trades.
struct PlanMarket: Codable, Hashable {
    var exchange: String
    /// Quote currency as Yahoo reports it, e.g. "USD" or "GBp".
    var currency: String
    var zoneId: String
    /// Crypto trades every day; everything else Monday to Friday.
    var isCrypto: Bool

    var zone: TimeZone? { TimeZone(identifier: zoneId) }
}

struct LedgerPlan: Identifiable, Codable, Hashable {
    var id: String
    var symbol: String
    var cadence: PlanCadence
    var startDate: PlanDay
    var endDate: PlanDay?
    var zoneId: String
    var hour: Int
    var minute: Int
    /// Exactly one of `amountCash` and `shares` is set.
    @LedgerExactOptional var amountCash: Decimal?
    @LedgerExactOptional var shares: Decimal?
    var fundingCurrency: String
    /// Decimal places a cash plan may buy, e.g. 4 for 0.0001 shares.
    var fractionalScale: Int
    var holidayPolicy: PlanHolidayPolicy
    var paused = false
    var mode = PlanRecordingMode.confirm
    /// Use the day's closing price when no intraday price is available.
    var allowCloseFallback = false
    @LedgerExact var estimatedFees: Decimal = 0
    var market: PlanMarket?
    /// Purchases scheduled before this moment are not recorded (set by resume and by edits).
    var resumeAt: Date?
    var cancelledAt: Date?
    /// An older revision of an edited plan, kept only until its overdue purchases are recorded.
    var superseded = false

    var zone: TimeZone { TimeZone(identifier: zoneId) ?? .gmt }

    var isValid: Bool {
        guard (amountCash == nil) != (shares == nil), (amountCash ?? shares ?? 0) > 0 else { return false }
        if let endDate, endDate < startDate { return false }
        if case .custom(let days) = cadence, days <= 0 { return false }
        guard (0...18).contains(fractionalScale), (0...23).contains(hour), (0...59).contains(minute),
              TimeZone(identifier: zoneId) != nil, !symbol.isEmpty else { return false }
        return estimatedFees >= 0 && (amountCash == nil || estimatedFees < amountCash!)
    }
}

/// What happened to one scheduled purchase of a plan.
struct PlanOccurrenceState: Codable, Hashable {
    var planId: String
    /// "planId@yyyy-MM-ddTHH:mm", unique per scheduled purchase.
    var keyId: String
    var status: LedgerTransactionStatus
    var transactionId: String?
    /// Whether the inbox asks about it; fixed when the purchase is recorded.
    var requiresConfirmation: Bool?
}

/// The whole ledger as a value. Every change returns a new book; `LedgerStore` saves it.
struct LedgerBook: Hashable {
    var transactions: [LedgerTransaction] = []
    var plans: [LedgerPlan] = []
    var occurrences: [PlanOccurrenceState] = []
}
