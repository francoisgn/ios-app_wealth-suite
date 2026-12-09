import Testing

@testable import WealthCore

private func day(_ iso: String) -> LocalDay {
    LocalDay(iso: iso)!
}

@Suite("Transaction cache window (setting, window start, size projection)")
struct CacheWindowTests {
    @Test("offers 3, 6, 13, 24 months and all, in that order, 13 months by default")
    func choices() {
        #expect(CacheWindow.allCases == [.months(3), .months(6), .months(13), .months(24), .all])
        #expect(CacheWindow.default == .months(13))
        #expect(CacheWindow.allCases.map(\.months) == [3, 6, 13, 24, nil])
    }

    @Test("the stored form reads back as the same choice")
    func storedRoundTrip() {
        #expect(CacheWindow.allCases.map(\.storedValue) == ["3", "6", "13", "24", "all"])
        for choice in CacheWindow.allCases {
            #expect(CacheWindow(storedValue: choice.storedValue) == choice)
        }
    }

    @Test(
        "no setting saved, or one this version does not offer, is the default",
        arguments: [nil, "", "12", "0", "-3", "13 ", "ALL", "13.0", "٣"] as [String?])
    func defaultWhenMissingOrUnknown(stored: String?) {
        #expect(CacheWindow(storedValue: stored) == .months(13))
    }

    @Test("the window starts the same day number, that many calendar months back; all has no start")
    func windowStart() {
        let today = day("2026-12-09")
        #expect(CacheWindow.months(3).start(today: today) == day("2026-09-09"))
        #expect(CacheWindow.months(6).start(today: today) == day("2026-06-09"))
        #expect(CacheWindow.months(13).start(today: today) == day("2025-11-09"))
        #expect(CacheWindow.months(24).start(today: today) == day("2024-12-09"))
        #expect(CacheWindow.all.start(today: today) == nil)
        // a shorter month: the last day of it
        #expect(CacheWindow.months(3).start(today: day("2026-05-31")) == day("2026-02-28"))
    }

    @Test("shortening is the only change that prunes: its start is later")
    func shortening() {
        let today = day("2026-12-09")
        #expect(CacheWindow.months(3).isShorter(than: .months(13), today: today))
        #expect(CacheWindow.months(24).isShorter(than: .all, today: today))
        #expect(!CacheWindow.months(13).isShorter(than: .months(13), today: today))
        #expect(!CacheWindow.months(24).isShorter(than: .months(13), today: today))
        #expect(!CacheWindow.all.isShorter(than: .months(24), today: today))
        #expect(!CacheWindow.all.isShorter(than: .all, today: today))
    }

    // 91 days cached (2026-09-09 to 2026-12-09), 91,000 bytes for 1,000 transactions: 1,000 bytes a day.
    private let footprint = CacheFootprint(bytesOnDisk: 91_000, transactionCount: 1_000, oldest: day("2026-09-09"))
    private let today = day("2026-12-09")

    @Test("projects each choice from the bytes per day observed on the phone")
    func projection() {
        func size(_ choice: CacheWindow) -> CacheSizeEstimate {
            choice.projectedSize(from: footprint, today: today)
        }
        #expect(size(.months(3)) == .bytes(91_000))  // the window already cached projects to its own size
        #expect(size(.months(6)) == .bytes(183_000))
        #expect(size(.months(13)) == .bytes(395_000))
        #expect(size(.months(24)) == .bytes(730_000))
    }

    @Test("is the issue's arithmetic: bytes per transaction, transactions per month, months of the choice")
    func projectionArithmetic() throws {
        let footprint = try #require(footprint)
        #expect(footprint.bytesPerTransaction == 91)
        let perMonth = footprint.transactionsPerMonth(today: today)
        #expect(abs(perMonth - 1_000 / (91 / CacheFootprint.daysPerMonth)) < 1e-9)
        // 13 calendar months back from 2026-12-09 are 395 days
        let months = 395 / CacheFootprint.daysPerMonth
        #expect(abs(footprint.bytesPerTransaction * perMonth * months - 395_000) < 1e-6)
    }

    @Test("rounds to whole bytes")
    func rounding() {
        let odd = CacheFootprint(bytesOnDisk: 1_000, transactionCount: 7, oldest: day("2026-09-09"))
        // 1,000 bytes over 91 days, 183 days asked: 2010.98...
        #expect(CacheWindow.months(6).projectedSize(from: odd, today: today) == .bytes(2_011))
    }

    @Test("all: from the oldest transaction known, else unknown")
    func allChoice() {
        #expect(CacheWindow.all.projectedSize(from: footprint, today: today) == .unknown(.oldestTransactionUnknown))
        #expect(
            CacheWindow.all.projectedSize(from: footprint, today: today, oldestKnown: day("2021-12-09"))
                == .bytes(1_826_000))
        // an oldest transaction later than what the phone already holds cannot shrink the answer below the cache
        #expect(
            CacheWindow.all.projectedSize(from: footprint, today: today, oldestKnown: day("2026-11-09"))
                == .bytes(91_000))
        // the oldest known does not change a duration choice
        #expect(
            CacheWindow.months(6).projectedSize(from: footprint, today: today, oldestKnown: day("2021-12-09"))
                == .bytes(183_000))
    }

    @Test("fewer than 30 days of transactions: unknown, for every choice")
    func notEnoughData() {
        let short = CacheFootprint(bytesOnDisk: 2_900, transactionCount: 40, oldest: day("2026-11-10"))  // 29 days
        let enough = CacheFootprint(bytesOnDisk: 3_000, transactionCount: 40, oldest: day("2026-11-09"))  // 30 days
        for choice in CacheWindow.allCases {
            #expect(
                choice.projectedSize(from: short, today: today, oldestKnown: day("2020-01-01"))
                    == .unknown(.notEnoughData))
            #expect(
                choice.projectedSize(from: nil, today: today, oldestKnown: day("2020-01-01"))
                    == .unknown(.notEnoughData))
        }
        #expect(CacheWindow.months(3).projectedSize(from: enough, today: today) == .bytes(9_100))
        // only transactions dated after today (not yet posted): nothing observed yet
        let ahead = CacheFootprint(bytesOnDisk: 500, transactionCount: 5, oldest: day("2026-12-12"))
        #expect(CacheWindow.months(3).projectedSize(from: ahead, today: today) == .unknown(.notEnoughData))
    }

    @Test("an empty cache or a size that makes no sense is no footprint")
    func noFootprint() {
        #expect(CacheFootprint(bytesOnDisk: 0, transactionCount: 0, oldest: day("2026-01-01")) == nil)
        #expect(CacheFootprint(bytesOnDisk: 500, transactionCount: 0, oldest: day("2026-01-01")) == nil)
        #expect(CacheFootprint(bytesOnDisk: 0, transactionCount: 5, oldest: day("2026-01-01")) == nil)
        #expect(CacheFootprint(bytesOnDisk: -1, transactionCount: 5, oldest: day("2026-01-01")) == nil)
    }

    @Test("reads the footprint from the cached transactions: unreadable dates are counted, not dated")
    func footprintFromDates() {
        let built = CacheFootprint(
            bytesOnDisk: 400, transactionDates: ["2026-10-02", nil, "2026-09-09", "not a day", "2026-12-01"])
        #expect(built == CacheFootprint(bytesOnDisk: 400, transactionCount: 5, oldest: day("2026-09-09")))
        #expect(CacheFootprint(bytesOnDisk: 400, transactionDates: [nil, "x"]) == nil)
        #expect(CacheFootprint(bytesOnDisk: 400, transactionDates: []) == nil)
    }

    @Test("a huge cache does not overflow")
    func limits() {
        let huge = CacheFootprint(bytesOnDisk: Int.max, transactionCount: 1, oldest: day("2026-09-09"))
        #expect(
            CacheWindow.all.projectedSize(from: huge, today: today, oldestKnown: day("0001-01-01"))
                == .bytes(Int.max))
    }
}
