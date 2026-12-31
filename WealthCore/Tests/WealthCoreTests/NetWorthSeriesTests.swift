import Foundation
import Testing

@testable import WealthCore

private let utc = timeZone("UTC")
private let paris = timeZone("Europe/Paris")

private func daily(_ rows: [BalanceObservation], now: String, in zone: TimeZone = utc) -> [String: [NetWorthPoint]] {
    NetWorthSeries.daily(rows, through: historyInstant(now), timeZone: zone)
}

private func days(_ points: [NetWorthPoint]?) -> [String] { (points ?? []).map(\.day.text) }
private func nets(_ points: [NetWorthPoint]?) -> [Decimal] { (points ?? []).map(\.netWorth) }

@Suite("Balance observation: time of the observation")
struct ObservationDateTests {
    @Test("the backend's Python isoformat is read with or without microseconds, and with Z")
    func parses() {
        let whole = BalanceObservation.date("2026-12-07T09:14:03+00:00")
        #expect(whole == Date(timeIntervalSince1970: 1_796_634_843))
        #expect(BalanceObservation.date("2026-12-07T09:14:03Z") == whole)
        #expect(BalanceObservation.date("2026-12-07T10:14:03+01:00") == whole)
        let micro = BalanceObservation.date("2026-12-07T09:14:03.250000+00:00")
        #expect(micro == Date(timeIntervalSince1970: 1_796_634_843.25))
    }

    @Test("anything else is not a date", arguments: ["", "2026-12-07", "yesterday", "2026-12-07 09:14:03", "T+"])
    func refuses(_ text: String) {
        #expect(BalanceObservation.date(text) == nil)
    }
}

@Suite("Net worth per day: local days")
struct DayBucketingTests {
    @Test("an observation belongs to the day it was made on the phone's clock, not the UTC day")
    func localDay() {
        // 23:30 UTC on the 6th is 00:30 on the 7th in Paris.
        let rows = [observation(1, at: "2026-12-06T23:30:00+00:00", 100)]
        #expect(days(daily(rows, now: "2026-12-06T23:45:00+00:00")["EUR"]) == ["2026-12-06"])
        #expect(days(daily(rows, now: "2026-12-06T23:45:00+00:00", in: paris)["EUR"]) == ["2026-12-07"])
    }

    @Test("autumn change (25 hour day in Paris): each observation stays on its local day")
    func autumnChange() {
        let rows = [
            observation(1, at: "2026-10-24T10:00:00+00:00", 100),
            // 23:30 on the 25th, Paris already back to UTC+1.
            observation(2, at: "2026-10-25T22:30:00+00:00", 200),
            // 00:30 on the 26th.
            observation(3, at: "2026-10-25T23:30:00+00:00", 300),
        ]
        let points = daily(rows, now: "2026-10-26T12:00:00+00:00", in: paris)["EUR"]
        #expect(days(points) == ["2026-10-24", "2026-10-25", "2026-10-26"])
        #expect(nets(points) == [100, 200, 300])
        // Each point is dated at its local midnight: UTC+2 before the change, UTC+1 after.
        #expect(
            points?.map(\.date) == [
                historyInstant("2026-10-23T22:00:00+00:00"), historyInstant("2026-10-24T22:00:00+00:00"),
                historyInstant("2026-10-25T23:00:00+00:00"),
            ])
    }

    @Test("spring change (23 hour day in Paris): each observation stays on its local day")
    func springChange() {
        let rows = [
            observation(1, at: "2026-03-28T12:00:00+00:00", 100),
            // 23:30 on the 29th, Paris now at UTC+2.
            observation(2, at: "2026-03-29T21:30:00+00:00", 200),
            // 00:30 on the 30th.
            observation(3, at: "2026-03-29T22:30:00+00:00", 300),
        ]
        let points = daily(rows, now: "2026-03-30T12:00:00+00:00", in: paris)["EUR"]
        #expect(days(points) == ["2026-03-28", "2026-03-29", "2026-03-30"])
        #expect(nets(points) == [100, 200, 300])
    }

    @Test(
        "a day whose midnight does not exist (Santiago, clocks jump from 24:00 to 01:00) does not shift the next ones")
    func missingMidnight() {
        let rows = [
            observation(1, at: "2026-09-05T15:00:00+00:00", 100),
            // 00:30 on the 7th in Santiago (UTC-3 since the 6th).
            observation(2, at: "2026-09-07T03:30:00+00:00", 200),
        ]
        let points = daily(rows, now: "2026-09-07T15:00:00+00:00", in: timeZone("America/Santiago"))["EUR"]
        #expect(days(points) == ["2026-09-05", "2026-09-06", "2026-09-07"])
        #expect(nets(points) == [100, 100, 200])
    }
}

@Suite("Net worth per day: values")
struct DailyValuesTests {
    @Test("the last value is carried forward over days without an observation, up to today")
    func carryForward() {
        let rows = [
            observation(1, at: "2026-12-01T08:00:00+00:00", 100),
            observation(2, at: "2026-12-04T08:00:00+00:00", 150),
        ]
        let points = daily(rows, now: "2026-12-06T08:00:00+00:00")["EUR"]
        #expect(
            days(points) == ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05", "2026-12-06"])
        #expect(nets(points) == [100, 100, 100, 150, 150, 150])
    }

    @Test("several observations in a day: the last one is the day's value, whatever the order of the rows")
    func lastOfTheDay() {
        let rows = [
            observation(3, at: "2026-12-01T20:00:00+00:00", 300),
            observation(1, at: "2026-12-01T08:00:00+00:00", 100),
            observation(2, at: "2026-12-01T12:00:00+00:00", 200),
        ]
        #expect(nets(daily(rows, now: "2026-12-01T21:00:00+00:00")["EUR"]) == [300])
    }

    @Test("accounts add up; each one carries its own last value")
    func severalAccounts() {
        let rows = [
            observation(1, account: 1, at: "2026-12-01T08:00:00+00:00", 100),
            observation(2, account: 2, at: "2026-12-02T08:00:00+00:00", 1000),
            observation(3, account: 1, at: "2026-12-03T08:00:00+00:00", 50),
        ]
        // The second one is first seen on day 2: its balance is carried back to day 1 (#170).
        #expect(nets(daily(rows, now: "2026-12-03T09:00:00+00:00")["EUR"]) == [1100, 1100, 1050])
    }

    @Test("a disabled account leaves the totals from the day it is disabled, and comes back when enabled again")
    func disabledAccounts() {
        let rows = [
            observation(1, account: 1, at: "2026-12-01T08:00:00+00:00", 100),
            observation(2, account: 2, at: "2026-12-01T08:00:00+00:00", 1000),
            observation(3, account: 2, at: "2026-12-02T08:00:00+00:00", 1000, disabled: true),
            observation(4, account: 2, at: "2026-12-04T08:00:00+00:00", 1200),
        ]
        #expect(nets(daily(rows, now: "2026-12-04T09:00:00+00:00")["EUR"]) == [1100, 100, 100, 1300])
    }

    @Test(
        "an account without a balance adds nothing; one without a currency is counted under \"?\", as the backend does")
    func nullColumns() {
        let rows = [
            observation(1, account: 1, at: "2026-12-01T08:00:00+00:00", 100),
            observation(2, account: 2, at: "2026-12-01T08:00:00+00:00", nil),
            observation(3, account: 3, at: "2026-12-01T08:00:00+00:00", 7, currency: nil),
        ]
        let series = daily(rows, now: "2026-12-01T09:00:00+00:00")
        #expect(nets(series["EUR"]) == [100])
        #expect(nets(series["?"]) == [7])
        #expect(series.keys.sorted() == ["?", "EUR"])
    }

    @Test("one series per currency, all from the first day; an account that changes currency moves with its balance")
    func currencies() {
        let rows = [
            observation(1, account: 1, at: "2026-12-01T08:00:00+00:00", 100),
            observation(2, account: 2, at: "2026-12-02T08:00:00+00:00", 40, currency: "USD"),
            observation(3, account: 1, at: "2026-12-03T08:00:00+00:00", 110, currency: "USD"),
        ]
        let series = daily(rows, now: "2026-12-03T09:00:00+00:00")
        #expect(nets(series["EUR"]) == [100, 100, 0])
        #expect(days(series["USD"]) == ["2026-12-01", "2026-12-02", "2026-12-03"])
        #expect(nets(series["USD"]) == [40, 40, 150], "account 1 was known in euros: it is not carried back")
    }

    @Test("a row whose time cannot be read is left out; no readable row, no series")
    func unreadableTime() {
        let rows = [
            observation(1, at: "not a date", 999),
            observation(2, at: "2026-12-01T08:00:00+00:00", 100),
        ]
        #expect(nets(daily(rows, now: "2026-12-01T09:00:00+00:00")["EUR"]) == [100])
        #expect(daily([rows[0]], now: "2026-12-01T09:00:00+00:00").isEmpty)
        #expect(daily([], now: "2026-12-01T09:00:00+00:00").isEmpty)
    }

    @Test("a phone clock behind the last observation still shows that observation")
    func clockBehind() {
        let rows = [observation(1, at: "2026-12-03T08:00:00+00:00", 100)]
        #expect(days(daily(rows, now: "2026-12-01T09:00:00+00:00")["EUR"]) == ["2026-12-03"])
    }
}

@Suite("Assets, liabilities, liquid: split by Powens account type")
struct SplitTests {
    @Test("every account type of the Powens documentation is classified by name")
    func documentedTypes() {
        // docs.powens.com/api-reference/products/data-aggregation/bank-account-types#accounttypename-values,
        // read 2026-12-08: 29 values.
        let documented: Set<String> = [
            "article83", "capitalisation", "card", "cat", "cel", "checking", "consumercredit", "crowdlending", "csl",
            "deposit", "joint", "ldds", "lifeinsurance", "livret_a", "livret_b", "loan", "madelin", "market", "pea",
            "pee", "per", "perco", "perp", "pel", "real_estate", "revolvingcredit", "rsp", "savings", "unknown",
        ]
        #expect(documented.count == 29)
        #expect(
            AccountKind.liabilityTypes.union(AccountKind.liquidTypes).union(AccountKind.investedTypes) == documented)
        #expect(AccountKind.liabilityTypes.isDisjoint(with: AccountKind.liquidTypes))
        #expect(AccountKind.investedTypes.isDisjoint(with: AccountKind.liabilityTypes.union(AccountKind.liquidTypes)))
    }

    @Test("loans and credits are the liabilities, and nothing else (docs/DECISIONS.md, networth.liabilities)")
    func liabilities() {
        #expect(AccountKind.liabilityTypes == ["loan", "consumercredit", "revolvingcredit"])
        for type in ["loan", "consumercredit", "revolvingcredit"] {
            #expect(AccountKind(powensType: type) == .liability)
        }
    }

    @Test("a card is neither liquid nor a liability: an asset account, as in the Current envelope of issue #25")
    func card() {
        #expect(AccountKind(powensType: "card") == .invested)
    }

    @Test("the type name is read as issue #25 reads it: surrounding spaces and case do not count")
    func typeNameAsWritten() {
        #expect(AccountKind(powensType: " Livret_A ") == .liquid)
        #expect(AccountKind(powensType: "LOAN") == .liability)
        #expect(AccountKind(powensType: "Checking\n") == .liquid)
        #expect(AccountKind(powensType: "") == .invested)
    }

    @Test("the ten liquid types of the operator's decision, and no other (docs/DECISIONS.md, networth.liquid)")
    func liquid() {
        let decided: Set<String> = [
            "checking", "deposit", "savings", "livret_a", "livret_b", "ldds", "csl", "cel", "pel", "cat",
        ]
        #expect(AccountKind.liquidTypes == decided)
        for type in decided {
            #expect(AccountKind(powensType: type) == .liquid)
        }
    }

    @Test("the rest is an asset that is not liquid; `joint` is to classify, as in issue #25")
    func invested() {
        for type in [
            "market", "pea", "lifeinsurance", "per", "real_estate", "crowdlending", "joint", "unknown", "card",
        ] {
            #expect(AccountKind(powensType: type) == .invested)
        }
    }

    @Test("no type or a type Powens adds later counts as an asset that is not liquid")
    func fallback() {
        #expect(AccountKind(powensType: nil) == .invested)
        #expect(AccountKind(powensType: "some_future_type") == .invested)
    }

    @Test("assets, liabilities as a positive debt, liquid assets; liquid net worth is the liquid assets alone")
    func split() throws {
        let at = "2026-12-01T08:00:00+00:00"
        let rows = [
            observation(1, account: 1, at: at, 1000, type: "checking"),
            observation(2, account: 2, at: at, 5000, type: "livret_a"),
            observation(3, account: 3, at: at, 20000, type: "pea"),
            observation(4, account: 4, at: at, -150_000, type: "loan"),
            observation(5, account: 5, at: at, -300, type: "card"),
            observation(6, account: 6, at: at, -700, type: "revolvingcredit"),
        ]
        let point = try #require(daily(rows, now: "2026-12-01T09:00:00+00:00")["EUR"]?.first)
        #expect(point.assets == 25700)
        #expect(point.liabilities == 150_700)
        #expect(point.liquidAssets == 6000)
        #expect(point.netWorth == -125_000)
        #expect(point.liquidNetWorth == 6000)
        #expect(point.debtToAssets == Decimal(150_700) / Decimal(25700))
    }

    @Test(
        "a loan counts at its absolute value, whatever the sign Powens gives its balance",
        arguments: ["loan", "consumercredit", "revolvingcredit"])
    func liabilitiesAtAbsoluteValue(_ type: String) throws {
        let at = "2026-12-01T08:00:00+00:00"
        for (first, second) in [(Decimal(-150_000), Decimal(-300)), (150_000, 300), (-150_000, 300), (150_000, -300)] {
            let rows = [
                observation(1, account: 1, at: at, 1000, type: "checking"),
                observation(2, account: 2, at: at, first, type: type),
                observation(3, account: 3, at: at, second, type: "loan"),
            ]
            let point = try #require(daily(rows, now: at)["EUR"]?.first)
            #expect(point.liabilities == 150_300)
            #expect(point.assets == 1000 && point.liquidAssets == 1000)
            #expect(point.netWorth == -149_300)
        }
    }

    @Test("a card counts with the sign of its balance, in the assets and out of the liquid part")
    func cardBalance() throws {
        let at = "2026-12-01T08:00:00+00:00"
        for (card, assets) in [(Decimal(-300), Decimal(700)), (300, 1300), (0, 1000)] {
            let rows = [
                observation(1, account: 1, at: at, 1000, type: "checking"),
                observation(2, account: 2, at: at, card, type: "card"),
            ]
            let point = try #require(daily(rows, now: at)["EUR"]?.first)
            #expect(point.assets == assets && point.liabilities == 0)
            #expect(point.liquidAssets == 1000 && point.liquidNetWorth == 1000)
            // The same figure as the summary's plain sum of the balances.
            #expect(point.netWorth == 1000 + card)
        }
    }

    @Test("an overdrawn asset account lowers the assets; it is not moved to the liabilities")
    func overdrawnAsset() throws {
        let at = "2026-12-01T08:00:00+00:00"
        let rows = [
            observation(1, account: 1, at: at, -200, type: "checking"),
            observation(2, account: 2, at: at, 5000, type: "pel"),
        ]
        let point = try #require(daily(rows, now: at)["EUR"]?.first)
        #expect(point.assets == 4800 && point.liquidAssets == 4800 && point.liabilities == 0)
    }

    @Test("debt-to-assets has no value without assets")
    func ratioWithoutAssets() throws {
        let at = "2026-12-01T08:00:00+00:00"
        let onlyDebt = [observation(1, at: at, -500, type: "loan")]
        #expect(try #require(daily(onlyDebt, now: at)["EUR"]?.first).debtToAssets == nil)
        let overdrawn = [
            observation(1, at: at, -20, type: "checking"), observation(2, account: 2, at: at, -500, type: "loan"),
        ]
        #expect(try #require(daily(overdrawn, now: at)["EUR"]?.first).debtToAssets == nil)
        let noDebt = [observation(1, at: at, 100, type: "checking")]
        #expect(try #require(daily(noDebt, now: at)["EUR"]?.first).debtToAssets == 0)
    }
}

@Suite("Range: 1M, 3M, 1Y, all")
struct RangeTests {
    private let now = "2026-12-08T12:00:00+00:00"

    private func history(_ rows: [BalanceObservation], _ range: HistoryRange) -> NetWorthHistory {
        let series = daily(rows, now: now)["EUR"] ?? []
        return NetWorthHistory(
            currency: "EUR", series: series, range: range, now: historyInstant(now), timeZone: utc,
            locale: Locale(identifier: "en_US"))
    }

    private let rows = [
        observation(1, at: "2026-09-01T08:00:00+00:00", 1000),
        observation(2, at: "2026-11-08T08:00:00+00:00", 2000),
        observation(3, at: "2026-11-20T08:00:00+00:00", 2500),
        observation(4, at: "2026-12-08T08:00:00+00:00", 3000),
    ]

    @Test("all: from the first observation to today")
    func all() {
        let h = history(rows, .all)
        #expect(h.points.count == 99)
        #expect(h.points.first?.day.text == "2026-09-01" && h.points.last?.day.text == "2026-12-08")
        #expect(h.latest?.netWorth == 3000)
        #expect(h.change == 2000 && h.changeFraction == 2)
    }

    @Test("1M starts one calendar month before today, that day included")
    func month() {
        let h = history(rows, .month)
        #expect(h.points.first?.day.text == "2026-11-08" && h.points.count == 31)
        #expect(h.change == 1000 && h.changeFraction == Decimal(string: "0.5"))
    }

    @Test("3M starts from the value carried into its first day")
    func quarter() {
        let h = history(rows, .quarter)
        #expect(h.points.first?.day.text == "2026-09-08" && h.points.first?.netWorth == 1000)
        #expect(h.change == 2000)
    }

    @Test("a range longer than the history starts at the first observation")
    func year() {
        #expect(history(rows, .year).points == history(rows, .all).points)
    }

    @Test("the percentage is relative to the size of the starting value, so a shrinking debt reads as a gain")
    func negativeStart() {
        let debt = [
            observation(1, at: "2026-12-01T08:00:00+00:00", -1000),
            observation(2, at: "2026-12-08T08:00:00+00:00", -500),
        ]
        let h = history(debt, .all)
        #expect(h.change == 500 && h.changeFraction == Decimal(string: "0.5"))
    }

    @Test("no percentage from a starting value of zero")
    func zeroStart() {
        let fromZero = [
            observation(1, at: "2026-12-01T08:00:00+00:00", 0),
            observation(2, at: "2026-12-08T08:00:00+00:00", 500),
        ]
        let h = history(fromZero, .all)
        #expect(h.change == 500 && h.changeFraction == nil)
    }

    @Test("fewer than 2 points: no chart and no change, the current values stay")
    func startsToday() {
        let today = [observation(1, at: "2026-12-08T08:00:00+00:00", 3000)]
        for range in HistoryRange.allCases {
            let h = history(today, range)
            #expect(!h.hasChart && h.change == nil && h.changeFraction == nil)
            #expect(h.latest?.netWorth == 3000)
        }
        let empty = history([], .all)
        #expect(!empty.hasChart && empty.latest == nil)
    }

    @Test("two days are enough for a chart")
    func twoDays() {
        let two = [observation(1, at: "2026-12-07T08:00:00+00:00", 3000)]
        #expect(history(two, .month).hasChart)
    }

    @Test("the change is captioned with the range only when the history reaches back that far")
    func captions() {
        // History from 2026-09-01, today 2026-12-08.
        #expect(history(rows, .month).changeCaption == "in 1 month")
        #expect(history(rows, .quarter).changeCaption == "in 3 months")
        #expect(history(rows, .year).changeCaption == "since Sep 1, 2026")
        #expect(history(rows, .all).changeCaption == "since the start")
        // A history that starts exactly on the first day of the range covers it.
        let sinceQuarterStart = [observation(1, at: "2026-09-08T08:00:00+00:00", 1000)]
        #expect(history(sinceQuarterStart, .quarter).changeCaption == "in 3 months")
        #expect(history(sinceQuarterStart, .year).changeCaption == "since Sep 8, 2026")
    }

    @Test("#170 criterion 3: the axis spans the range even with 3 weeks of data; All spans the known history")
    func domain() {
        let threeWeeks = [observation(1, at: "2026-11-17T08:00:00+00:00", 1000)]
        let today = historyInstant("2026-12-08T00:00:00+00:00")
        for (range, start) in [
            (HistoryRange.month, "2026-11-08"), (.quarter, "2026-09-08"), (.year, "2025-12-08"), (.all, "2026-11-17"),
        ] {
            let h = history(threeWeeks, range)
            #expect(h.domain == historyInstant("\(start)T00:00:00+00:00")...today, "\(range)")
            #expect(h.points.last?.date == today && h.points.count == 22)
        }
        #expect(history(threeWeeks, .quarter).changeCaption == "since Nov 17, 2026")
    }

    @Test("range labels")
    func labels() {
        #expect(HistoryRange.allCases.map(\.label) == ["1M", "3M", "1Y", "All"])
    }
}

@Suite("Amounts and percentages as text")
struct HistoryFormatTests {
    private let us = Locale(identifier: "en_US")

    @Test("amounts in their currency; the unknown currency \"?\" is a plain number")
    func amounts() {
        #expect(HistoryFormat.amount(Decimal(string: "1234.5")!, currency: "EUR", locale: us) == "€1,234.50")
        #expect(HistoryFormat.amount(-125_000, currency: "USD", locale: us) == "-$125,000.00")
        #expect(HistoryFormat.amount(Decimal(string: "1234.5")!, currency: "?", locale: us) == "1,234.50")
    }

    @Test("a change always carries its sign")
    func changes() {
        #expect(HistoryFormat.change(1000, currency: "EUR", locale: us) == "+€1,000.00")
        #expect(HistoryFormat.change(-1000, currency: "EUR", locale: us) == "-€1,000.00")
        #expect(HistoryFormat.change(12, currency: "?", locale: us) == "+12.00")
    }

    @Test("percentages with one decimal; signed for a change, plain for a ratio")
    func percentages() {
        #expect(HistoryFormat.percent(Decimal(string: "0.5")!, signed: true, locale: us) == "+50.0%")
        #expect(HistoryFormat.percent(Decimal(string: "-0.1234")!, signed: true, locale: us) == "-12.3%")
        #expect(HistoryFormat.percent(Decimal(150_700) / Decimal(25700), signed: false, locale: us) == "586.4%")
    }
}

@Suite("An account first seen later (#170)")
struct LateAccountTests {
    private let us = Locale(identifier: "en_US")

    private func at(_ day: Int) -> String { "2026-12-\(day < 10 ? "0" : "")\(day)T08:00:00+00:00" }

    private func history(_ rows: [BalanceObservation], _ currency: String = "EUR") -> NetWorthHistory {
        let now = "2026-12-12T09:00:00+00:00"
        return NetWorthHistory(
            currency: currency, series: daily(rows, now: now)[currency] ?? [], range: .month, now: historyInstant(now),
            timeZone: utc, locale: us)
    }

    @Test("criteria 1, 2: a loan first seen on day 9 makes no loss; days 1 to 8 are estimated and the screen says so")
    func lateLoan() {
        let h = history([
            observation(1, account: 1, at: at(1), 50_000), observation(2, account: 2, at: at(9), -20_000, type: "loan"),
        ])
        #expect(nets(h.points) == Array(repeating: 30_000, count: 12))
        #expect(h.change == 0 && h.changeFraction == 0)
        #expect(h.points.map(\.isEstimated) == Array(repeating: true, count: 8) + Array(repeating: false, count: 4))
        #expect(h.points.first?.liabilities == 20_000 && h.points.first?.assets == 50_000)
        #expect(
            h.estimatedNotice
                == "Dashed until Dec 9, 2026: an account first seen later counts at its first known balance.")
    }

    @Test("a late asset makes no gain, whatever the order of the rows")
    func lateAsset() {
        let rows = [
            observation(2, account: 2, at: at(5), 1000, type: "livret_a"), observation(1, account: 1, at: at(1), 100),
        ]
        for rows in [rows, rows.reversed()] {
            #expect(nets(history(rows).points) == Array(repeating: 1100, count: 12))
            #expect(history(rows).points.first?.liquidAssets == 1100)
        }
    }

    @Test("criterion 4: a real change still shows on its day, before and after the late account is seen")
    func realChange() {
        let h = history([
            observation(1, account: 1, at: at(1), 100), observation(2, account: 1, at: at(3), 150),
            observation(3, account: 2, at: at(5), -40, type: "loan"),
            observation(4, account: 2, at: at(10), -30, type: "loan"),
        ])
        #expect(nets(h.points) == [60, 60] + Array(repeating: 110, count: 7) + [120, 120, 120])
        #expect(h.change == 60)
    }

    @Test("an account listed as disabled or without a balance before it is enabled counts from the start too")
    func enabledLater() {
        let h = history([
            observation(1, account: 1, at: at(1), 100), observation(2, account: 2, at: at(3), nil),
            observation(3, account: 2, at: at(4), 900, disabled: true), observation(4, account: 2, at: at(6), 1000),
        ])
        #expect(nets(h.points) == Array(repeating: 1100, count: 12))
        #expect(h.points.prefix { $0.isEstimated }.count == 5)
    }

    @Test("an account never enabled counts nowhere; one that leaves still leaves on its day")
    func neverEnabledOrLeaves() {
        let h = history([
            observation(1, account: 1, at: at(1), 100), observation(2, account: 2, at: at(4), 900, disabled: true),
            observation(3, account: 3, at: at(1), 10), observation(4, account: 3, at: at(11), 10, disabled: true),
        ])
        #expect(nets(h.points) == Array(repeating: 110, count: 10) + [100, 100])
        #expect(h.points.allSatisfy { !$0.isEstimated } && h.estimatedNotice == nil)
    }

    @Test("currencies: only the one with the late account is estimated, and both start on the first day")
    func currencies() {
        let rows = [
            observation(1, account: 1, at: at(1), 100),
            observation(2, account: 2, at: at(7), 40, currency: "USD"),
        ]
        #expect(history(rows).estimatedNotice == nil)
        #expect(nets(history(rows, "USD").points) == Array(repeating: 40, count: 12))
        #expect(history(rows, "USD").points.prefix { $0.isEstimated }.count == 6)
    }

    @Test("the range starts after the late account was seen: nothing in it is estimated")
    func outOfRange() {
        let h = NetWorthHistory(
            currency: "EUR",
            series: daily(
                [observation(1, account: 1, at: at(1), 1), observation(2, account: 2, at: at(2), 1)],
                now: "2027-02-01T09:00:00+00:00")["EUR"] ?? [],
            range: .month, now: historyInstant("2027-02-01T09:00:00+00:00"), timeZone: utc, locale: us)
        #expect(h.estimatedNotice == nil && h.changeCaption == "in 1 month")
    }

    @Test("the carry-back is one switch: off, an account counts from the day it is seen")
    func switchedOff() {
        let rows = [observation(1, account: 1, at: at(1), 100), observation(2, account: 2, at: at(3), 1)]
        let series = NetWorthSeries.daily(
            rows, through: historyInstant(at(3)), timeZone: utc, carryingFirstBalanceBack: false)
        #expect(nets(series["EUR"]) == [100, 100, 101])
    }
}
