import Foundation

// Calendar days and day bucketing for series computed on the phone (first user: the time-weighted return, #26).
// Kept in its own file: the net-worth history (#16) needs the same bucketing and may merge its own with this one.
// `DayDate` (APIClient.swift) stays what it is, the text of the `since` filter: it neither orders nor counts days.

/// A day of the proleptic Gregorian calendar, without a time or a time zone.
///
/// Day arithmetic is done on integers, never by adding 86,400 seconds to an instant: a local day lasts 23 or 25 hours
/// when daylight saving time changes.
public struct LocalDay: Hashable, Comparable, Sendable, CustomStringConvertible {
    /// Number of calendar days after 1970-01-01 (negative before); not an instant.
    public let daysSince1970: Int

    /// The day with this serial number.
    public init(daysSince1970: Int) {
        self.daysSince1970 = daysSince1970
    }

    /// `nil` unless the three numbers are a real day, years 1 to 9999.
    public init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1,
            day <= Self.daysInMonth(year: year, month: month)
        else { return nil }
        daysSince1970 = Self.serial(year: year, month: month, day: day)
    }

    /// Reads the backend's `YYYY-MM-DD` (ASCII digits, nothing before or after); `nil` otherwise.
    public init?(iso text: String) {
        let bytes = Array(text.utf8)
        guard bytes.count == 10, bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-") else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for byte in bytes[range] {
                guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
                value = value * 10 + Int(byte - UInt8(ascii: "0"))
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10) else { return nil }
        self.init(year: year, month: month, day: day)
    }

    /// The day on which `instant` falls for someone in `timeZone`.
    public init(_ instant: Date, in timeZone: TimeZone) {
        self.init(instant, calendar: Self.gregorian(in: timeZone))
    }

    /// Same, with a calendar built once by a caller that converts many instants.
    init(_ instant: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month, .day], from: instant)
        daysSince1970 = Self.serial(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    static func gregorian(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// Gregorian year.
    public var year: Int { civil.year }
    /// Month of the year, 1 to 12.
    public var month: Int { civil.month }
    /// Day of the month, from 1.
    public var day: Int { civil.day }

    /// The day `days` later (earlier when negative).
    public func adding(days: Int) -> LocalDay {
        LocalDay(daysSince1970: daysSince1970 + days)
    }

    /// The same day number `months` later (earlier when negative), or the last day of that month when it is shorter:
    /// one month before 31 March is 28 or 29 February. Same rule as Foundation's `Calendar.date(byAdding: .month)`.
    public func adding(months: Int) -> LocalDay {
        let (year, month, day) = civil
        let index = year * 12 + (month - 1) + months
        let targetYear = index >= 0 ? index / 12 : (index - 11) / 12
        let targetMonth = index - targetYear * 12 + 1
        let targetDay = min(day, Self.daysInMonth(year: targetYear, month: targetMonth))
        return LocalDay(daysSince1970: Self.serial(year: targetYear, month: targetMonth, day: targetDay))
    }

    /// Number of days from this day to `other` (negative when `other` is earlier).
    public func days(to other: LocalDay) -> Int {
        other.daysSince1970 - daysSince1970
    }

    /// Earlier days first.
    public static func < (lhs: LocalDay, rhs: LocalDay) -> Bool {
        lhs.daysSince1970 < rhs.daysSince1970
    }

    /// `YYYY-MM-DD`.
    public var description: String {
        let (year, month, day) = civil
        func padded(_ value: Int, _ width: Int) -> String {
            let digits = String(value)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        return "\(padded(year, 4))-\(padded(month, 2))-\(padded(day, 2))"
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 4, 6, 9, 11: return 30
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        default: return 31
        }
    }

    // Serial number of a civil date and back: Howard Hinnant, "chrono-Compatible Low-Level Date Algorithms",
    // `days_from_civil` and `civil_from_days`, https://howardhinnant.github.io/date_algorithms.html (read 2026-12-08).
    // Checked day by day against Foundation's Gregorian calendar in `LocalDayTests`.
    private static func serial(year: Int, month: Int, day: Int) -> Int {
        let shiftedYear = month <= 2 ? year - 1 : year  // the year starts on 1 March, so a leap day ends it
        let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    private var civil: (year: Int, month: Int, day: Int) {
        let shifted = daysSince1970 + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return (year, month, day)
    }
}

/// Turns timestamped observations into one value per local day.
public enum DayBucketing {
    /// The last observation of each day of `timeZone`; at the same instant, the later one in the input wins.
    /// Days without an observation are absent: carrying the last value forward is the reader's job.
    public static func lastValuePerDay<Value>(
        _ observations: [(at: Date, value: Value)], in timeZone: TimeZone
    ) -> [LocalDay: Value] {
        let calendar = LocalDay.gregorian(in: timeZone)
        var latest: [LocalDay: (at: Date, value: Value)] = [:]
        for observation in observations {
            let day = LocalDay(observation.at, calendar: calendar)
            if let kept = latest[day], kept.at > observation.at { continue }
            latest[day] = observation
        }
        return latest.mapValues(\.value)
    }
}
