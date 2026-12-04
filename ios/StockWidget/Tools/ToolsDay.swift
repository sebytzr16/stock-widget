import Foundation

/// Calendar steps on a `PlanDay` that the tools need: whole months and years, with the day
/// pulled back when the target month is shorter (31 January plus one month is 28 February).
enum ToolsDay {
    static func addingMonths(_ day: PlanDay, _ months: Int) -> PlanDay {
        let index = day.year * 12 + (day.month - 1) + months
        let year = Int((Double(index) / 12).rounded(.down))
        return clamped(year: year, month: index - year * 12 + 1, day: day.day)
    }

    static func addingYears(_ day: PlanDay, _ years: Int) -> PlanDay {
        clamped(year: day.year + years, month: day.month, day: day.day)
    }

    static func clamped(year: Int, month: Int, day: Int) -> PlanDay {
        let first = PlanDay(year: year, month: month, day: 1)
        return PlanDay(year: year, month: month, day: min(max(day, 1), first.lengthOfMonth))
    }

    /// Yahoo stamps daily bars and dividends at the exchange's open, so the UTC date is the trading date.
    static func utc(_ date: Date) -> PlanDay { PlanDay(date, in: .gmt) }

    static func today() -> PlanDay { PlanDay(.now, in: .current) }

    /// 0 is Sunday.
    static func weekday(_ day: PlanDay) -> Int { ((day.epochDay % 7) + 11) % 7 }
}
