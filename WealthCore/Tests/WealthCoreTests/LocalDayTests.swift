import Foundation
import Testing

@testable import WealthCore

private func day(_ iso: String) -> LocalDay {
    LocalDay(iso: iso)!
}

private func instant(_ iso: String) -> Date {
    ISO8601DateFormatter().date(from: iso)!
}

@Suite("Local days (calendar day arithmetic, time-zone bucketing)")
struct LocalDayTests {
    @Test("reads and writes the backend's YYYY-MM-DD")
    func isoRoundTrip() throws {
        let parsed = try #require(LocalDay(iso: "2026-12-08"))
        #expect(parsed.year == 2026)
        #expect(parsed.month == 12)
        #expect(parsed.day == 8)
        #expect(parsed.description == "2026-12-08")
        #expect(LocalDay(year: 2024, month: 2, day: 29)?.description == "2024-02-29")
    }

    @Test(
        "refuses what is not a calendar day",
        arguments: [
            "2026-02-29", "2026-13-01", "2026-00-10", "2026-04-31", "2026-4-01", "2026-12-08T10:00:00", "",
            "abcd-ef-gh", "2026/12/08", "0000-01-01", " 2026-12-08", "2026-12-00", "２０２６-12-08",
        ])
    func refusesInvalid(text: String) {
        #expect(LocalDay(iso: text) == nil)
    }

    @Test("orders days and counts the days between two of them")
    func orderAndDistance() {
        #expect(day("2025-12-31") < day("2026-01-01"))
        #expect(day("2025-12-31").days(to: day("2026-01-01")) == 1)
        #expect(day("2024-02-28").days(to: day("2024-03-01")) == 2)
        #expect(day("2026-03-01").days(to: day("2026-02-28")) == -1)
        #expect(day("2026-12-08").adding(days: -365) == day("2025-12-08"))
        #expect(day("1970-01-01").daysSince1970 == 0)
    }

    @Test("agrees with Foundation's Gregorian calendar on every day from 1999 to 2031")
    func matchesFoundationCalendar() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let first = try #require(calendar.date(from: DateComponents(year: 1999, month: 1, day: 1)))
        var current = try #require(LocalDay(year: 1999, month: 1, day: 1))
        var mismatches: [String] = []
        for offset in 0..<12_053 {
            let date = first.addingTimeInterval(TimeInterval(offset) * 86_400)
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            if current.year != parts.year || current.month != parts.month || current.day != parts.day {
                mismatches.append("offset \(offset): \(current)")
            }
            if LocalDay(year: current.year, month: current.month, day: current.day) != current {
                mismatches.append("round trip \(current)")
            }
            current = current.adding(days: 1)
        }
        #expect(mismatches.isEmpty)
        #expect(current == day("2032-01-01"))
    }

    @Test("a month earlier or later is the same day number, clamped to the end of a shorter month")
    func addingMonths() {
        #expect(day("2026-12-08").adding(months: -1) == day("2026-11-08"))
        #expect(day("2026-03-31").adding(months: -1) == day("2026-02-28"))
        #expect(day("2024-03-31").adding(months: -1) == day("2024-02-29"))
        #expect(day("2026-01-31").adding(months: 1) == day("2026-02-28"))
        #expect(day("2026-01-15").adding(months: -3) == day("2025-10-15"))
        #expect(day("2024-02-29").adding(months: -12) == day("2023-02-28"))
        #expect(day("2026-05-31").adding(months: -3) == day("2026-02-28"))
        #expect(day("2026-12-08").adding(months: 0) == day("2026-12-08"))
        #expect(day("2025-11-30").adding(months: 14) == day("2027-01-30"))
    }

    @Test("adding months agrees with Foundation's calendar, month ends included")
    func addingMonthsMatchesFoundation() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        var mismatches: [String] = []
        for start in ["2024-01-31", "2024-02-29", "2025-03-31", "2025-08-30", "2026-12-08", "2023-10-01"] {
            let from = day(start)
            let date = try #require(
                calendar.date(from: DateComponents(year: from.year, month: from.month, day: from.day)))
            for months in -30...30 {
                let moved = try #require(calendar.date(byAdding: .month, value: months, to: date))
                if LocalDay(moved, in: calendar.timeZone) != from.adding(months: months) {
                    mismatches.append("\(start) + \(months)")
                }
            }
        }
        #expect(mismatches.isEmpty)
    }

    @Test("an instant falls on the day it is in the given time zone, across both DST changes")
    func bucketsAcrossDaylightSaving() throws {
        let paris = try #require(TimeZone(identifier: "Europe/Paris"))
        let utc = try #require(TimeZone(identifier: "UTC"))
        // Spring forward, Sunday 2026-03-29: the local day lasts 23 hours (UTC+1 until 01:00 UTC, then UTC+2).
        #expect(LocalDay(instant("2026-03-28T22:59:59Z"), in: paris) == day("2026-03-28"))
        #expect(LocalDay(instant("2026-03-28T23:00:00Z"), in: paris) == day("2026-03-29"))
        #expect(LocalDay(instant("2026-03-29T21:59:59Z"), in: paris) == day("2026-03-29"))
        #expect(LocalDay(instant("2026-03-29T22:00:00Z"), in: paris) == day("2026-03-30"))
        // Fall back, Sunday 2026-10-25: the local day lasts 25 hours (UTC+2 until 01:00 UTC, then UTC+1).
        #expect(LocalDay(instant("2026-10-24T21:59:59Z"), in: paris) == day("2026-10-24"))
        #expect(LocalDay(instant("2026-10-24T22:00:00Z"), in: paris) == day("2026-10-25"))
        #expect(LocalDay(instant("2026-10-25T22:59:59Z"), in: paris) == day("2026-10-25"))
        #expect(LocalDay(instant("2026-10-25T23:00:00Z"), in: paris) == day("2026-10-26"))
        // The same instant is another day elsewhere.
        #expect(LocalDay(instant("2026-03-28T23:00:00Z"), in: utc) == day("2026-03-28"))
    }

    @Test("stepping day by day over a DST change neither repeats nor loses a day")
    func stepsOverDaylightSaving() {
        #expect(day("2026-03-28").adding(days: 1) == day("2026-03-29"))
        #expect(day("2026-03-29").adding(days: 1) == day("2026-03-30"))
        #expect(day("2026-10-25").adding(days: 1) == day("2026-10-26"))
        #expect(day("2026-03-28").days(to: day("2026-03-30")) == 2)
        #expect(day("2026-10-24").days(to: day("2026-10-26")) == 2)
    }

    @Test("keeps the last observation of each local day, whatever the input order")
    func lastValuePerDay() throws {
        let paris = try #require(TimeZone(identifier: "Europe/Paris"))
        let observations: [(at: Date, value: Decimal)] = [
            (instant("2026-03-29T21:30:00Z"), 30),  // 23:30 on the 29th, the 23-hour day
            (instant("2026-03-29T08:00:00Z"), 20),
            (instant("2026-03-29T22:30:00Z"), 40),  // 00:30 on the 30th
            (instant("2026-03-28T23:30:00Z"), 10),  // 00:30 on the 29th
            (instant("2026-03-27T12:00:00Z"), 5),
        ]
        let days = DayBucketing.lastValuePerDay(observations, in: paris)
        #expect(days == [day("2026-03-27"): 5, day("2026-03-29"): 30, day("2026-03-30"): 40])
    }

    @Test("two observations at the same instant: the later one in the input wins")
    func lastValuePerDayTie() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let at = instant("2026-12-08T10:00:00Z")
        let days = DayBucketing.lastValuePerDay([(at: at, value: 1), (at: at, value: 2)], in: utc)
        #expect(days == [day("2026-12-08"): 2])
    }
}
