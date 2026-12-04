import Foundation

/// A price alert: one target price, or a ladder of levels every `step` between `low` and `high`.
/// It fires when the price crosses a level in either direction.
struct AlertRule: Codable, Identifiable, Hashable {
    var id = UUID()
    var symbol: String
    /// The target for a single alert; the first level of a ladder.
    var low: Double
    var high: Double
    /// 0 for a single alert.
    var step: Double
    /// Single alerts only: keep firing on later crossings instead of switching off.
    var repeats: Bool
    var enabled = true
    var lastPrice: Double?
    var lastLevel: Double?
    var lastFired: Date?

    /// What the alert watches. `price` is a crossing (single or ladder); the others fire at most once a day.
    enum Kind: String, Codable {
        case price, dayMove, periodMove, high52, low52, earnings, dividend
    }

    var kind: Kind = .price
    /// `dayMove` / `periodMove`: the move, in percent, that triggers the alert (either direction).
    var percent: Double = 0
    /// `periodMove`: the window in days. `earnings` / `dividend`: how many days before to remind.
    var days: Int = 0
    /// `high52` / `low52`: the extreme to beat, carried over from the last check.
    var baseline: Double?
    /// The calendar day a once-a-day alert last fired, or the event date a reminder covered.
    var lastFiredDay: String?

    static let maxLevels = 2000
    /// The same level won't fire twice within this time, so a price hovering on it doesn't spam.
    static let quietPeriod: TimeInterval = 300

    static func single(_ symbol: String, target: Double, repeats: Bool) -> AlertRule {
        AlertRule(symbol: symbol, low: target, high: target, step: 0, repeats: repeats)
    }

    static func ladder(_ symbol: String, from: Double, to: Double, step: Double) -> AlertRule {
        AlertRule(symbol: symbol, low: from, high: to, step: step, repeats: true)
    }

    static func daily(_ symbol: String, kind: Kind, percent: Double = 0, days: Int = 0) -> AlertRule {
        var rule = AlertRule(symbol: symbol, low: 0, high: 0, step: 0, repeats: true)
        rule.kind = kind
        rule.percent = percent
        rule.days = days
        return rule
    }

    var isLadder: Bool { kind == .price && step > 0 && high > low }

    var levelCount: Int {
        isLadder ? Int(((high - low) / step + 1e-9).rounded(.down)) + 1 : 1
    }

    struct Hit: Equatable {
        let symbol: String
        let level: Double
        let rising: Bool
        let price: Double
        /// Set for the once-a-day kinds; price crossings build their text from the level.
        var title: String?
    }

    /// What the once-a-day kinds need besides the price.
    struct Context {
        var changePercent: Double?
        var yearHigh: Double?
        var yearLow: Double?
        /// Percentage change over this rule's `days`, when daily history is available.
        var periodPercent: Double?
        var earningsDate: Date?
        var dividendDate: Date?
    }

    static func day(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Evaluates a once-a-day alert. Price crossings go through `check(price:now:)`.
    mutating func checkDaily(price: Double, context: Context, now: Date = .now) -> Hit? {
        guard enabled, kind != .price else { return nil }
        let today = Self.day(now)
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2))) }
        func signed(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always())) }

        switch kind {
        case .price:
            return nil
        case .dayMove, .periodMove:
            guard lastFiredDay != today, percent > 0,
                  let move = kind == .dayMove ? context.changePercent : context.periodPercent,
                  move.isFinite, abs(move) >= percent else { return nil }
            lastFiredDay = today
            lastFired = now
            let span = kind == .dayMove ? "today" : "in \(days) days"
            return Hit(symbol: symbol, level: percent, rising: move > 0, price: price,
                       title: "\(symbol) is \(move > 0 ? "up" : "down") \(signed(move))% \(span)")
        case .high52, .low52:
            let high = kind == .high52
            let rolling = (high ? context.yearHigh : context.yearLow).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            guard let previous = baseline, previous > 0 else {
                baseline = rolling
                return nil
            }
            guard high ? price > previous : price < previous else {
                if let rolling { baseline = rolling }
                return nil
            }
            // Raise the bar either way, so a second break the same day needs a new extreme tomorrow.
            baseline = high ? max(rolling ?? price, price) : min(rolling ?? price, price)
            guard lastFiredDay != today else { return nil }
            lastFiredDay = today
            lastFired = now
            return Hit(symbol: symbol, level: previous, rising: high, price: price,
                       title: "\(symbol) hit a new 52-week \(high ? "high" : "low")")
        case .earnings, .dividend:
            guard let date = kind == .earnings ? context.earningsDate : context.dividendDate else { return nil }
            let eventDay = Self.day(date)
            let calendar = Calendar.current
            let left = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? -1
            guard left >= 0, left <= days, lastFiredDay != eventDay else { return nil }
            lastFiredDay = eventDay
            lastFired = now
            let what = kind == .earnings ? "reports earnings" : "goes ex-dividend"
            let when = left == 0 ? "today" : left == 1 ? "tomorrow" : "in \(left) days"
            return Hit(symbol: symbol, level: 0, rising: true, price: price, title: "\(symbol) \(what) \(when)")
        }
    }

    init(id: UUID = UUID(), symbol: String, low: Double, high: Double, step: Double, repeats: Bool) {
        self.id = id
        self.symbol = symbol
        self.low = low
        self.high = high
        self.step = step
        self.repeats = repeats
    }

    // Decoded by hand so alerts saved before a field existed still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        symbol = try c.decode(String.self, forKey: .symbol)
        low = try c.decode(Double.self, forKey: .low)
        high = try c.decode(Double.self, forKey: .high)
        step = try c.decode(Double.self, forKey: .step)
        repeats = try c.decode(Bool.self, forKey: .repeats)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        lastPrice = try c.decodeIfPresent(Double.self, forKey: .lastPrice)
        lastLevel = try c.decodeIfPresent(Double.self, forKey: .lastLevel)
        lastFired = try c.decodeIfPresent(Date.self, forKey: .lastFired)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .price
        percent = try c.decodeIfPresent(Double.self, forKey: .percent) ?? 0
        days = try c.decodeIfPresent(Int.self, forKey: .days) ?? 0
        baseline = try c.decodeIfPresent(Double.self, forKey: .baseline)
        lastFiredDay = try c.decodeIfPresent(String.self, forKey: .lastFiredDay)
    }

    /// Records `price` and returns the level it crossed since the last check, if any.
    /// When one move crosses several ladder levels, the furthest one is reported.
    mutating func check(price: Double, now: Date = .now) -> Hit? {
        guard enabled, kind == .price else {
            lastPrice = nil
            return nil
        }
        guard let last = lastPrice else {
            lastPrice = price
            return nil
        }
        lastPrice = price
        guard price != last else { return nil }
        let rising = price > last
        var level: Double?
        if isLadder {
            if rising {
                let k = ((min(price, high) - low) / step + 1e-9).rounded(.down)
                let candidate = low + k * step
                if k >= 0, candidate > last, candidate <= price { level = candidate }
            } else {
                let k = ((max(price, low) - low) / step - 1e-9).rounded(.up)
                let candidate = low + k * step
                if candidate <= high + step * 1e-9, candidate < last, candidate >= price { level = candidate }
            }
        } else if rising ? (last < low && low <= price) : (price <= low && low < last) {
            level = low
        }
        guard let level else { return nil }
        if let lastLevel, let lastFired, lastLevel == level, now.timeIntervalSince(lastFired) < Self.quietPeriod {
            return nil
        }
        lastLevel = level
        lastFired = now
        if !isLadder && !repeats { enabled = false }
        return Hit(symbol: symbol, level: level, rising: rising, price: price)
    }
}
