import Foundation
import Testing

@testable import WealthCore

// Synthetic series only. Amounts are written as integers or strings: a `Decimal` float literal goes through `Double`.

private func day(_ iso: String) -> LocalDay {
    LocalDay(iso: iso)!
}

private func dec(_ text: String) -> Decimal {
    Decimal(string: text)!
}

/// Half-up rounding to `scale` decimals, as a printed textbook figure.
private func rounded(_ value: Decimal?, _ scale: Int) -> Decimal? {
    guard var input = value else { return nil }
    var output = Decimal()
    NSDecimalRound(&output, &input, scale, .plain)
    return output
}

private func account(
    _ id: Int, _ values: [(String, Decimal)], flows: [(String, Decimal, String?)] = [("1990-01-01", 0, "deposit")],
    currency: String? = "EUR", excludedOn: Set<String> = []
) -> AccountHistory {
    AccountHistory(
        id: id, currency: currency,
        values: values.map { DatedValue(day: day($0.0), value: $0.1, excluded: excludedOn.contains($0.0)) },
        transactions: flows.map { DatedTransaction(day: day($0.0), value: $0.1, type: $0.2) })
}

private func position(_ id: Int, currency: String?, _ snapshots: [PositionSnapshot]) -> PositionHistory {
    PositionHistory(id: id, currency: currency, snapshots: snapshots)
}

private func snapshot(_ iso: String, q: Decimal?, u: Decimal?, v: Decimal?) -> PositionSnapshot {
    PositionSnapshot(day: day(iso), quantity: q, unitValue: u, valuation: v)
}

@Suite("Which transactions are external cash flows")
struct ExternalFlowTests {
    @Test(
        "performance, not money in or out",
        arguments: ["profit", "market_order", "market_fee", "fee", "bank", "arbitrage"])
    func performanceTypes(type: String) {
        #expect(!ExternalFlow.isExternalFlow(type: type))
    }

    @Test(
        "money in or out",
        arguments: [
            "deposit", "withdrawal", "transfer", "order", "check", "payback", "loan_repayment", "card", "deferred_card",
            "summary_card", "unknown", "refund", "payout", "payment",
        ])
    func flowTypes(type: String) {
        #expect(ExternalFlow.isExternalFlow(type: type))
    }

    @Test("a type the table does not know, or no type at all, is a flow")
    func unknownIsFlow() {
        #expect(ExternalFlow.isExternalFlow(type: "crypto_swap"))
        #expect(ExternalFlow.isExternalFlow(type: nil))
        #expect(ExternalFlow.isExternalFlow(type: ""))
        #expect(ExternalFlow.isExternalFlow(type: "profits"))
    }

    @Test("the type is compared without case or surrounding spaces")
    func normalisesType() {
        #expect(!ExternalFlow.isExternalFlow(type: " Profit "))
        #expect(!ExternalFlow.isExternalFlow(type: "MARKET_ORDER\n"))
    }

    @Test("the table is exactly the six types of the issue")
    func tableContent() {
        #expect(
            ExternalFlow.performanceTypes == ["profit", "market_order", "market_fee", "fee", "bank", "arbitrage"])
    }
}

@Suite("Time-weighted return of accounts")
struct AccountReturnTests {
    // GIPS Handbook, 3rd edition (CFA Institute, 2012), section 3-2 "Calculation Methodology", Q&A 2, pages 112 to
    // 114, "Solution: Valuation and Calculation at Time of Large Cash Flows", "Assume cash flows occur at the end of
    // the day": https://www.gipsstandards.org/wp-content/uploads/2021/03/gips-handbook-3rd-edition.pdf
    //
    //   Date       Value (EUR)   External cash flow   Value post external cash flow
    //   12/31/97   200,000
    //   1/31/98    208,000
    //   2/16/98    217,000       +40,000              257,000
    //   2/28/98    263,000
    //   3/22/98    270,000       -30,000              240,000
    //   3/31/98    245,000
    //
    // The closing value of a day is the value after that day's flow, which is what a bank reports.
    private var textbook: ReturnReport {
        TimeWeightedReturn.accounts(
            [
                account(
                    1,
                    [
                        ("1997-12-31", 200_000), ("1998-01-31", 208_000), ("1998-02-16", 257_000),
                        ("1998-02-28", 263_000), ("1998-03-22", 240_000), ("1998-03-31", 245_000),
                    ],
                    flows: [("1998-02-16", 40_000, "deposit"), ("1998-03-22", -30_000, "withdrawal")])
            ], asOf: day("1998-03-31"))
    }

    @Test(
        "GIPS Handbook example: each sub-period and linked return as printed",
        arguments: [
            ("1997-12-31", "1998-01-31", "0.0400"),  // RJan = 4.00%
            ("1998-01-31", "1998-02-16", "0.0433"),  // RFeb1-15 = 4.33%
            ("1998-02-16", "1998-02-28", "0.0233"),  // RFeb16-28 = 2.33%
            ("1998-01-31", "1998-02-28", "0.0676"),  // RFeb1-28 = 6.76%
            ("1998-02-28", "1998-03-22", "0.0266"),  // RMar1-21 = 2.66%
            ("1998-03-22", "1998-03-31", "0.0208"),  // RMar22-31 = 2.08%
            ("1998-02-28", "1998-03-31", "0.0480"),  // RMar1-31 = 4.80%
            ("1997-12-31", "1998-03-31", "0.1636"),  // RQT1 = 16.36%
        ])
    func textbookSubPeriods(from: String, through: String, printed: String) {
        let value = textbook.cumulativeReturn(from: day(from), through: day(through))
        #expect(rounded(value, 4) == dec(printed))
    }

    @Test("GIPS Handbook example: the quarter is exact, to the cent on the 200,000 of the start")
    func textbookToTheCent() throws {
        let report = textbook
        let quarter = try #require(report[.yearToDate].value)
        // (217,000 / 200,000) x (270,000 / 257,000) x (245,000 / 240,000) - 1, the handbook's chain without rounding.
        let chain = Decimal(217_000) / 200_000 * (Decimal(270_000) / 257_000) * (Decimal(245_000) / 240_000) - 1
        #expect(rounded(quarter, 20) == rounded(chain, 20))
        #expect(rounded(200_000 * (1 + quarter), 2) == dec("232726.17"))
        #expect(report[.sinceOrigin].value == quarter)
        #expect(report[.sinceOrigin].start == day("1997-12-31"))
        #expect(report[.sinceOrigin].annualised == nil)
        #expect(report[.yearToDate].skippedDays.isEmpty)
        #expect(!report.isApproximate)
    }

    @Test("without flows the return is the change of value; days without a value carry the last one forward")
    func carryForward() {
        let report = TimeWeightedReturn.accounts(
            [account(1, [("2026-11-01", 1000), ("2026-11-20", 1100)])], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(report[.sinceOrigin].end == day("2026-12-08"))
        // Between two observations the value of the 1st is still the value: nothing is earned before the 20th.
        #expect(report.cumulativeReturn(from: day("2026-11-01"), through: day("2026-11-19")) == 0)
        #expect(report.cumulativeReturn(from: day("2026-11-19"), through: day("2026-11-20")) == dec("0.1"))
        #expect(report.cumulativeReturn(from: day("2026-11-25"), through: day("2026-12-08")) == 0)
    }

    @Test("a flow belongs to the day it is dated: on the start day it is in the base, on the end day it is neutralised")
    func flowsAtDayBoundaries() {
        let report = TimeWeightedReturn.accounts(
            [
                account(
                    1,
                    [("2026-11-07", 1000), ("2026-11-08", 1500), ("2026-12-07", 1650), ("2026-12-08", 1950)],
                    flows: [("2026-11-08", 500, "deposit"), ("2026-12-08", 300, "deposit")])
            ], asOf: day("2026-12-08"))
        #expect(report[.oneMonth].start == day("2026-11-08"))
        #expect(report[.oneMonth].value == dec("0.1"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
    }

    @Test("a withdrawal is neutralised like a deposit")
    func withdrawal() {
        let report = TimeWeightedReturn.accounts(
            [
                account(
                    1, [("2026-12-01", 1000), ("2026-12-02", 600), ("2026-12-03", 660)],
                    flows: [("2026-12-02", -400, "withdrawal")])
            ], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
    }

    @Test(
        "a transfer between two accounts of the group cancels out, dated the same day or a day apart",
        arguments: ["2026-12-05", "2026-12-06"])
    func transferInsideTheGroup(creditDay: String) {
        let source = account(
            1, [("2026-12-01", 10_000), ("2026-12-05", 7000), ("2026-12-08", 7700)],
            flows: [("2026-12-05", -3000, "transfer")])
        let target = account(
            2, [("2026-12-01", 2000), (creditDay, 5000)], flows: [(creditDay, 3000, "transfer")])
        let group = TimeWeightedReturn.accounts([source, target], asOf: day("2026-12-08"))
        // The only gain is 700 on the 12,000 of the group.
        #expect(rounded(group[.sinceOrigin].value, 20) == rounded(Decimal(700) / 12_000, 20))
        #expect(TimeWeightedReturn.accounts([source], asOf: day("2026-12-08"))[.sinceOrigin].value == dec("0.1"))
        #expect(TimeWeightedReturn.accounts([target], asOf: day("2026-12-08"))[.sinceOrigin].value == 0)
    }

    @Test(
        "interest, dividends, orders and fees are performance",
        arguments: ["profit", "market_order", "market_fee", "fee", "bank", "arbitrage"])
    func performanceTransactionIsNotAFlow(type: String) {
        let report = TimeWeightedReturn.accounts(
            [account(1, [("2026-12-01", 1000), ("2026-12-02", 1010)], flows: [("2026-12-02", 10, type)])],
            asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.01"))
    }

    @Test("a transaction of an unknown type, or without a type, is a flow", arguments: ["crypto_swap", nil])
    func unknownTransactionTypeIsAFlow(type: String?) {
        let report = TimeWeightedReturn.accounts(
            [account(1, [("2026-12-01", 1000), ("2026-12-02", 1010)], flows: [("2026-12-02", 10, type)])],
            asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == 0)
    }

    @Test("several flows of a day add up; several values of a day: the last given wins")
    func sameDayInputs() {
        let report = TimeWeightedReturn.accounts(
            [
                account(
                    1, [("2026-12-01", 1000), ("2026-12-02", 9999), ("2026-12-02", 1300)],
                    flows: [("2026-12-02", 500, "deposit"), ("2026-12-02", -300, "withdrawal")])
            ], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
    }

    @Test("an account that joins later brings its value in as a flow, its entry-day transactions are not counted twice")
    func accountJoiningLater() {
        let first = account(1, [("2026-12-01", 1000), ("2026-12-06", 1100)])
        let late = account(
            2, [("2026-12-03", 5000)], flows: [("2026-12-02", 4000, "deposit"), ("2026-12-03", 1000, "deposit")])
        let group = TimeWeightedReturn.accounts([first, late], asOf: day("2026-12-08"))
        #expect(group.historyStart == day("2026-12-01"))
        #expect(rounded(group[.sinceOrigin].value, 20) == rounded(Decimal(100) / 6000, 20))
        #expect(group[.sinceOrigin].skippedDays.isEmpty)
    }

    @Test("values and transactions after the as-of day are ignored")
    func ignoresTheFuture() {
        let report = TimeWeightedReturn.accounts(
            [
                account(
                    1, [("2026-12-01", 1000), ("2026-12-04", 1100), ("2026-12-09", 5000)],
                    flows: [("2026-12-10", 700, "deposit")])
            ], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(report.asOf == day("2026-12-08"))
        #expect(report.cumulativeReturn(from: day("2026-12-01"), through: day("2026-12-09")) == nil)
        // Nothing of the future is kept: the report is the one of the same account without it.
        let withoutFuture = TimeWeightedReturn.accounts(
            [account(1, [("2026-12-01", 1000), ("2026-12-04", 1100)], flows: [("2026-11-01", 0, "deposit")])],
            asOf: day("2026-12-08"))
        #expect(report == withoutFuture)
    }

    @Test("the inputs may come in any order")
    func unorderedInputs() {
        let report = TimeWeightedReturn.accounts(
            [
                account(
                    1, [("2026-12-03", 1650), ("2026-12-01", 1000), ("2026-12-02", 1500)],
                    flows: [("2026-12-02", 500, "deposit")])
            ], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
    }
}

@Suite("Time-weighted return: periods")
struct ReturnPeriodTests {
    private static let asOf = "2026-12-08"

    @Test(
        "a period starts at the close of its anchor day",
        arguments: [
            (ReturnPeriod.oneMonth, "2026-11-08"), (.threeMonths, "2026-09-08"), (.yearToDate, "2025-12-31"),
            (.oneYear, "2025-12-08"),
        ])
    func anchors(period: ReturnPeriod, anchor: String) {
        #expect(period.start(asOf: day(Self.asOf)) == day(anchor))
        let before = day(anchor).adding(days: -10).description
        let after = day(anchor).adding(days: 1).description
        // What is earned up to and on the anchor day belongs to the time before the period.
        let report = TimeWeightedReturn.accounts(
            [account(1, [(before, 100), (anchor, 200), (after, 220)])], asOf: day(Self.asOf))
        let result = report[period]
        #expect(result.period == period)
        #expect(result.value == dec("0.1"))
        #expect(result.start == day(anchor))
        #expect(result.end == day(Self.asOf))
        #expect(!result.hasInsufficientHistory)
        #expect(result.annualised == nil)
    }

    @Test(
        "history that starts on the anchor day is enough",
        arguments: [
            (ReturnPeriod.oneMonth, "2026-11-08"), (.threeMonths, "2026-09-08"), (.yearToDate, "2025-12-31"),
            (.oneYear, "2025-12-08"),
        ])
    func historyFromTheAnchor(period: ReturnPeriod, anchor: String) {
        let report = TimeWeightedReturn.accounts(
            [account(1, [(anchor, 1000), (Self.asOf, 1100)])], asOf: day(Self.asOf))
        #expect(report[period].value == dec("0.1"))
        #expect(!report[period].hasInsufficientHistory)
    }

    @Test(
        "history that starts one day after the anchor gives no figure, and says when it starts",
        arguments: [
            (ReturnPeriod.oneMonth, "2026-11-08"), (.threeMonths, "2026-09-08"), (.yearToDate, "2025-12-31"),
            (.oneYear, "2025-12-08"),
        ])
    func historyTooShort(period: ReturnPeriod, anchor: String) {
        let first = day(anchor).adding(days: 1)
        let report = TimeWeightedReturn.accounts(
            [account(1, [(first.description, 1000), (Self.asOf, 1100)])], asOf: day(Self.asOf))
        let result = report[period]
        #expect(result.value == nil)
        #expect(result.hasInsufficientHistory)
        #expect(result.historyStart == first)
        #expect(result.start == day(anchor))
        // Since origin still has its figure, from the first day of the history.
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(report[.sinceOrigin].start == first)
        #expect(report[.sinceOrigin].historyStart == first)
    }

    @Test("one month before the 31st of March is the last day of February")
    func monthEndAnchor() {
        #expect(ReturnPeriod.oneMonth.start(asOf: day("2026-03-31")) == day("2026-02-28"))
        #expect(ReturnPeriod.threeMonths.start(asOf: day("2026-05-31")) == day("2026-02-28"))
        #expect(ReturnPeriod.oneYear.start(asOf: day("2024-02-29")) == day("2023-02-28"))
        #expect(ReturnPeriod.yearToDate.start(asOf: day("2026-01-01")) == day("2025-12-31"))
        #expect(ReturnPeriod.yearToDate.start(asOf: day("2026-12-31")) == day("2025-12-31"))
        #expect(ReturnPeriod.sinceOrigin.start(asOf: day("2026-12-31")) == nil)
    }

    @Test("no data: no figure for any period, no history start")
    func noData() {
        let empty = TimeWeightedReturn.accounts([], asOf: day(Self.asOf))
        let noValue = TimeWeightedReturn.accounts(
            [AccountHistory(id: 1, currency: "EUR", values: [], transactions: [])], asOf: day(Self.asOf))
        for report in [empty, noValue] {
            #expect(report.historyStart == nil)
            for period in ReturnPeriod.allCases {
                #expect(report[period].value == nil)
                #expect(report[period].hasInsufficientHistory)
                #expect(report[period].historyStart == nil)
            }
        }
    }

    @Test("history that starts on the as-of day has no sub-period yet: no figure since origin")
    func historyStartsToday() {
        let report = TimeWeightedReturn.accounts([account(1, [(Self.asOf, 1000)])], asOf: day(Self.asOf))
        #expect(report.historyStart == day(Self.asOf))
        #expect(report[.sinceOrigin].value == nil)
        #expect(report[.sinceOrigin].hasInsufficientHistory)
        #expect(report[.sinceOrigin].historyStart == day(Self.asOf))
    }

    // GIPS Handbook, 3rd edition, section 3-5, provision 5.B.2.d, page 203: "Annualized Return (%) =
    // {[(1 + R)^(1/n)] - 1} x 100", "a portfolio's cumulative return for a five-year period is 150.0%. It has a
    // five-year [...] annualized return, of 20.11%"; "If the 150% is earned over 12.5 years, its [...] annualized
    // return, is [...] 7.61%".
    @Test(
        "GIPS Handbook example: 150 % since origin is 20.11 % a year over 5 years, 7.61 % over 12 years and 182 days",
        arguments: [("2021-12-08", "0.2011"), ("2014-06-09", "0.0761")])
    func annualisedSinceOrigin(origin: String, printed: String) {
        let report = TimeWeightedReturn.accounts(
            [account(1, [(origin, 100), ("2025-01-15", 250)])], asOf: day(Self.asOf))
        #expect(report[.sinceOrigin].value == dec("1.5"))
        #expect(rounded(report[.sinceOrigin].annualised, 4) == dec(printed))
        #expect(report[.oneYear].annualised == nil)
    }

    @Test("since origin is annualised only past one year")
    func annualisedOnlyPastOneYear() {
        let exactlyOneYear = TimeWeightedReturn.accounts(
            [account(1, [("2025-12-08", 100), (Self.asOf, 110)])], asOf: day(Self.asOf))
        #expect(exactlyOneYear[.sinceOrigin].value == dec("0.1"))
        #expect(exactlyOneYear[.sinceOrigin].annualised == nil)
        let oneDayMore = TimeWeightedReturn.accounts(
            [account(1, [("2025-12-07", 100), (Self.asOf, 110)])], asOf: day(Self.asOf))
        #expect(rounded(oneDayMore[.sinceOrigin].annualised, 3) == dec("0.100"))
        #expect(oneDayMore[.sinceOrigin].annualised != dec("0.1"))
    }

    @Test("two years at 21 % in total are 10 % a year")
    func annualisedTwoYears() {
        let report = TimeWeightedReturn.accounts(
            [account(1, [("2024-12-08", 100), (Self.asOf, 121)])], asOf: day(Self.asOf))
        #expect(report[.sinceOrigin].annualised == dec("0.1"))
    }

    @Test("a chain that ends at or below zero has no annualised figure")
    func annualisedOfANonsenseChain() {
        // Inconsistent data: more is said to have come in than the account is worth.
        let report = TimeWeightedReturn.accounts(
            [account(1, [("2024-12-08", 1000), ("2025-01-10", 100)], flows: [("2025-01-10", 500, "deposit")])],
            asOf: day(Self.asOf))
        #expect(report[.sinceOrigin].value == dec("-1.4"))
        #expect(report[.sinceOrigin].annualised == nil)
    }
}

@Suite("Time-weighted return: flags")
struct ReturnFlagTests {
    @Test("a gain on a zero starting value: the day is skipped and reported, the chain goes on")
    func zeroStartingValue() {
        let report = TimeWeightedReturn.accounts(
            [
                account(
                    1, [("2026-12-01", 0), ("2026-12-02", 1050), ("2026-12-03", 1155)],
                    flows: [("2026-12-02", 1000, "deposit")])
            ], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(report[.sinceOrigin].skippedDays == [day("2026-12-02")])
        #expect(report.skippedDays == [day("2026-12-02")])
    }

    @Test("a gain on a negative starting value: the day is skipped and reported")
    func negativeStartingValue() {
        let report = TimeWeightedReturn.accounts(
            [
                account(
                    1, [("2026-12-01", -100), ("2026-12-02", -50), ("2026-12-03", 1000), ("2026-12-04", 1100)],
                    flows: [("2026-12-03", 1050, "deposit")])
            ], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(report[.sinceOrigin].skippedDays == [day("2026-12-02")])
    }

    @Test("an empty account that is funded earns nothing that day: nothing to skip, nothing reported")
    func emptyThenFunded() {
        let report = TimeWeightedReturn.accounts(
            [
                account(
                    1, [("2026-12-01", 0), ("2026-12-05", 1000), ("2026-12-06", 1100)],
                    flows: [("2026-12-05", 1000, "deposit")])
            ], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(report.skippedDays.isEmpty)
    }

    @Test("a period reports only the skipped days it contains")
    func skippedDaysPerPeriod() {
        let report = TimeWeightedReturn.accounts(
            [
                account(
                    1,
                    [
                        ("2026-01-01", 0), ("2026-01-02", 10), ("2026-06-01", 0), ("2026-12-01", 5),
                        ("2026-12-02", 100), ("2026-12-03", 110),
                    ],
                    flows: [("2026-06-01", -10, "withdrawal"), ("2026-12-02", 95, "deposit")])
            ], asOf: day("2026-12-08"))
        #expect(report.skippedDays == [day("2026-01-02"), day("2026-12-01")])
        #expect(report[.oneMonth].skippedDays == [day("2026-12-01")])
        #expect(report[.oneMonth].value == dec("0.1"))
        #expect(report[.sinceOrigin].skippedDays == [day("2026-01-02"), day("2026-12-01")])
    }

    @Test("a day skipped on the anchor day of a period belongs to the time before it")
    func skippedDayOnTheAnchor() {
        // 8 November is the anchor of one month to 8 December: a gain on a zero value that very day.
        let report = TimeWeightedReturn.accounts(
            [account(1, [("2026-11-07", 0), ("2026-11-08", 10), ("2026-11-20", 11)])], asOf: day("2026-12-08"))
        #expect(report[.oneMonth].start == day("2026-11-08"))
        #expect(report[.oneMonth].value == dec("0.1"))
        #expect(report[.oneMonth].skippedDays.isEmpty)
        #expect(report[.sinceOrigin].skippedDays == [day("2026-11-08")])
    }

    @Test("an account without any transaction makes the return approximate")
    func missingFlows() {
        let known = account(1, [("2026-12-01", 1000), ("2026-12-02", 1100)])
        let unknown = AccountHistory(
            id: 7, currency: "EUR", values: [DatedValue(day: day("2026-12-01"), value: 500)], transactions: [])
        let alsoUnknown = AccountHistory(
            id: 3, currency: "EUR", values: [DatedValue(day: day("2026-12-01"), value: 500)], transactions: [])
        let precise = TimeWeightedReturn.accounts([known], asOf: day("2026-12-08"))
        #expect(!precise.isApproximate)
        #expect(precise.approximateAccounts.isEmpty)
        let approximate = TimeWeightedReturn.accounts([unknown, known, alsoUnknown], asOf: day("2026-12-08"))
        #expect(approximate.isApproximate)
        #expect(approximate.approximateAccounts == [3, 7])
        // The figure is still computed: the change of value of such an account counts as performance.
        #expect(approximate[.sinceOrigin].value == dec("0.05"))
    }

    @Test("an account without a value in the range does not make the return approximate")
    func accountWithoutValueIsNotCounted() {
        let known = account(1, [("2026-12-01", 1000), ("2026-12-02", 1100)])
        let later = AccountHistory(
            id: 2, currency: "EUR", values: [DatedValue(day: day("2026-12-20"), value: 500)], transactions: [])
        let report = TimeWeightedReturn.accounts([known, later], asOf: day("2026-12-08"))
        #expect(!report.isApproximate)
    }
}

@Suite("Time-weighted return: an account that leaves the group")
struct AccountExitTests {
    private let steady = account(1, [("2026-11-01", 1000), ("2026-11-25", 1100)])

    @Test(
        "an account that is disabled or whose connection is deleted leaves as a flow, not as a loss",
        arguments: [0, 1000] as [Decimal])
    func exitIsAFlow(valueOnTheExitRow: Decimal) {
        // Review round 1 probe: A = 1,000, B = 1,000, B gone on 15 November without a transaction.
        let leaving = account(
            2, [("2026-11-01", 1000), ("2026-11-15", valueOnTheExitRow)], excludedOn: ["2026-11-15"])
        let group = TimeWeightedReturn.accounts([steady, leaving], asOf: day("2026-12-08"))
        #expect(group.cumulativeReturn(from: day("2026-11-01"), through: day("2026-11-20")) == 0)
        // After the exit only the 1,000 of the first account are invested: 100 on 1,000.
        #expect(group[.sinceOrigin].value == dec("0.1"))
        #expect(group.skippedDays.isEmpty)
        #expect(!group.isApproximate)
        let alone = TimeWeightedReturn.accounts([leaving], asOf: day("2026-12-08"))
        #expect(alone[.sinceOrigin].value == 0)
        #expect(alone.skippedDays.isEmpty)
    }

    @Test("transactions dated on the exit day or while the account is out are not counted on top of the exit")
    func transactionsAroundTheExit() {
        let leaving = account(
            2, [("2026-11-01", 1000), ("2026-11-15", 0)],
            flows: [("2026-11-15", -1000, "withdrawal"), ("2026-11-18", 300, "deposit"), ("2026-11-19", 5, "profit")],
            excludedOn: ["2026-11-15"])
        let group = TimeWeightedReturn.accounts([steady, leaving], asOf: day("2026-12-08"))
        #expect(group[.sinceOrigin].value == dec("0.1"))
        #expect(group.skippedDays.isEmpty)
    }

    // Review round 2 probes: A = 1,000 steady, B out on 10 October and back on 20 October.
    @Test("a deposit dated while the account is out is not read: the account is worth nothing to the group then")
    func depositWhileOut() {
        let flat = account(1, [("2026-10-01", 1000)])
        let returning = account(
            2, [("2026-10-01", 1000), ("2026-10-10", 0), ("2026-10-20", 1000)],
            flows: [("2026-10-15", 500, "deposit")], excludedOn: ["2026-10-10"])
        let group = TimeWeightedReturn.accounts([flat, returning], asOf: day("2026-12-08"))
        #expect(group[.sinceOrigin].value == 0)
        #expect(group.skippedDays.isEmpty)
    }

    @Test("a deposit dated after the account is back is a flow again")
    func depositAfterReEntry() {
        let flat = account(1, [("2026-10-01", 1000)])
        let returning = account(
            2, [("2026-10-01", 1000), ("2026-10-10", 0), ("2026-10-20", 1000), ("2026-11-01", 1500)],
            flows: [("2026-11-01", 500, "deposit")], excludedOn: ["2026-10-10"])
        let group = TimeWeightedReturn.accounts([flat, returning], asOf: day("2026-12-08"))
        #expect(group[.sinceOrigin].value == 0)
        #expect(group.skippedDays.isEmpty)
    }

    @Test("an account that comes back enters again as a flow, and earns from the next day")
    func reEntry() {
        let returning = account(
            2,
            [
                ("2026-11-01", 1000), ("2026-11-10", 0), ("2026-11-12", 0), ("2026-11-20", 3000),
                ("2026-11-25", 3300),
            ],
            flows: [("2026-11-20", 500, "deposit")], excludedOn: ["2026-11-10", "2026-11-12"])
        let group = TimeWeightedReturn.accounts([steady, returning], asOf: day("2026-12-08"))
        // 20 Nov: 3,000 come back, no gain. 25 Nov: 100 + 300 on 1,000 + 3,000.
        #expect(group.cumulativeReturn(from: day("2026-11-01"), through: day("2026-11-24")) == 0)
        #expect(group[.sinceOrigin].value == dec("0.1"))
        #expect(group.skippedDays.isEmpty)
    }

    @Test("an account is not in the group before its first value that counts")
    func excludedFromTheStart() {
        let lateStart = account(
            2, [("2026-10-01", 700), ("2026-10-15", 800), ("2026-11-05", 2000), ("2026-11-25", 2200)],
            excludedOn: ["2026-10-01", "2026-10-15"])
        let group = TimeWeightedReturn.accounts([steady, lateStart], asOf: day("2026-12-08"))
        #expect(group.historyStart == day("2026-11-01"))
        #expect(group[.sinceOrigin].value == dec("0.1"))
        let neverIn = AccountHistory(
            id: 3, currency: "USD", values: [DatedValue(day: day("2026-11-01"), value: 50, excluded: true)],
            transactions: [])
        let alone = TimeWeightedReturn.accounts([neverIn], asOf: day("2026-12-08"))
        #expect(alone.historyStart == nil)
        #expect(!alone.isApproximate)
        // It does not count, so neither do its missing transactions nor its currency.
        let with = TimeWeightedReturn.accounts([steady, neverIn], asOf: day("2026-12-08"))
        #expect(with == TimeWeightedReturn.accounts([steady], asOf: day("2026-12-08")))
    }

    @Test("an account counted as a line of a class leaves the class the same way")
    func exitFromAClass() {
        let leaving = account(2, [("2026-11-01", 1000), ("2026-11-15", 0)], excludedOn: ["2026-11-15"])
        let report = TimeWeightedReturn.assetClass(
            positions: [], accounts: [steady, leaving], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
    }

    @Test("a position whose first rows are deleted starts at its first live snapshot")
    func positionDeletedFromTheStart() {
        let line = position(
            1, currency: "EUR",
            [
                PositionSnapshot(day: day("2026-10-01"), quantity: 1, unitValue: 5, valuation: 5, deleted: true),
                snapshot("2026-11-01", q: 10, u: 100, v: 1000), snapshot("2026-11-02", q: 10, u: 110, v: 1100),
            ])
        let report = TimeWeightedReturn.assetClass(positions: [line], accounts: [], asOf: day("2026-12-08"))
        #expect(report.historyStart == day("2026-11-01"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
        let onlyDeleted = position(
            2, currency: "USD",
            [PositionSnapshot(day: day("2026-10-01"), quantity: 1, unitValue: 5, valuation: 5, deleted: true)])
        let alone = TimeWeightedReturn.assetClass(positions: [onlyDeleted], accounts: [], asOf: day("2026-12-08"))
        #expect(alone.historyStart == nil)
        #expect(alone.currencies.isEmpty)
    }
}

@Suite("Time-weighted return: one currency per figure")
struct CurrencyTests {
    private let euros = account(1, [("2026-12-01", 1000), ("2026-12-02", 1100)])
    private let dollars = account(2, [("2026-12-01", 1000), ("2026-12-02", 1000)], currency: "USD")

    private func expectRefused(_ report: ReturnReport, currencies: [String]) {
        #expect(report.hasMixedCurrencies)
        #expect(report.currencies == currencies)
        #expect(report.historyStart == nil)
        for period in ReturnPeriod.allCases {
            #expect(report[period].value == nil)
        }
        #expect(report.cumulativeReturn(from: day("2026-12-01"), through: day("2026-12-02")) == nil)
        #expect(report.skippedDays.isEmpty)
    }

    @Test("accounts in two currencies are never added up: no figure, and the currencies found")
    func mixedAccounts() {
        expectRefused(
            TimeWeightedReturn.accounts([euros, dollars], asOf: day("2026-12-08")), currencies: ["EUR", "USD"])
        expectRefused(
            TimeWeightedReturn.accounts([dollars, euros], asOf: day("2026-12-08")), currencies: ["EUR", "USD"])
    }

    @Test("one currency: the report names it")
    func singleCurrency() {
        let report = TimeWeightedReturn.accounts([euros], asOf: day("2026-12-08"))
        #expect(report.currencies == ["EUR"])
        #expect(!report.hasMixedCurrencies)
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(TimeWeightedReturn.accounts([], asOf: day("2026-12-08")).currencies.isEmpty)
    }

    @Test("a currency code is compared without case or surrounding spaces")
    func normalisedCode() {
        let lower = account(3, [("2026-12-01", 1000), ("2026-12-02", 1100)], currency: " eur\n")
        let report = TimeWeightedReturn.accounts([euros, lower], asOf: day("2026-12-08"))
        #expect(report.currencies == ["EUR"])
        #expect(report[.sinceOrigin].value == dec("0.1"))
    }

    @Test("no currency is a currency of its own, \"?\" as in the backend's summary", arguments: [nil, "", "  "])
    func unknownCurrency(code: String?) {
        let unknown = account(3, [("2026-12-01", 1000), ("2026-12-02", 1100)], currency: code)
        let other = account(4, [("2026-12-01", 1000), ("2026-12-02", 1100)], currency: nil)
        let together = TimeWeightedReturn.accounts([unknown, other], asOf: day("2026-12-08"))
        #expect(together.currencies == ["?"])
        #expect(together[.sinceOrigin].value == dec("0.1"))
        let mixed = TimeWeightedReturn.accounts([euros, unknown], asOf: day("2026-12-08"))
        expectRefused(mixed, currencies: ["?", "EUR"])
    }

    @Test("a member without a value up to the as-of day does not bring its currency in")
    func uncountedMember() {
        let later = account(5, [("2026-12-20", 1000)], currency: "USD")
        let report = TimeWeightedReturn.accounts([euros, later], asOf: day("2026-12-08"))
        #expect(report.currencies == ["EUR"])
        #expect(report[.sinceOrigin].value == dec("0.1"))
    }

    @Test("a class with a position and an account in two currencies has no figure")
    func mixedClass() {
        let fund = position(
            1, currency: "USD",
            [snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-02", q: 10, u: 110, v: 1100)])
        expectRefused(
            TimeWeightedReturn.assetClass(positions: [fund], accounts: [euros], asOf: day("2026-12-08")),
            currencies: ["EUR", "USD"])
        let twoFunds = TimeWeightedReturn.assetClass(
            positions: [fund, position(2, currency: "CHF", [snapshot("2026-12-01", q: 1, u: 1, v: 1)])], accounts: [],
            asOf: day("2026-12-08"))
        expectRefused(twoFunds, currencies: ["CHF", "USD"])
    }

    @Test("a line is in its own currency")
    func lineCurrency() {
        let fund = position(
            1, currency: "usd",
            [snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-02", q: 10, u: 110, v: 1100)])
        let report = TimeWeightedReturn.line(fund, asOf: day("2026-12-08"))
        #expect(report.currencies == ["USD"])
        #expect(report[.sinceOrigin].value == dec("0.1"))
    }

    @Test("a portfolio in two currencies: no global figure, each account and line keeps its own")
    func mixedPortfolio() {
        let fund = position(
            1, currency: "USD",
            [snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-02", q: 10, u: 110, v: 1100)])
        let returns = TimeWeightedReturn.portfolio(
            accounts: [
                PortfolioAccount(history: euros, inScope: true, lineOfClass: "cash"),
                PortfolioAccount(history: dollars, inScope: true, lineOfClass: "cash"),
            ],
            positions: [PortfolioPosition(history: fund, assetClass: "equities")], asOf: day("2026-12-08"))
        expectRefused(returns.global, currencies: ["EUR", "USD"])
        expectRefused(returns.perClass["cash"]!, currencies: ["EUR", "USD"])
        #expect(returns.perClass["equities"]?[.sinceOrigin].value == dec("0.1"))
        #expect(returns.perAccount[1]?[.sinceOrigin].value == dec("0.1"))
        #expect(returns.perAccount[2]?.currencies == ["USD"])
        #expect(returns.perLine[1]?[.sinceOrigin].value == dec("0.1"))
        // Out of scope, the other currency does not touch the global figure.
        let scoped = TimeWeightedReturn.portfolio(
            accounts: [
                PortfolioAccount(history: euros, inScope: true, lineOfClass: String?.none),
                PortfolioAccount(history: dollars, inScope: false, lineOfClass: nil),
            ], positions: [], asOf: day("2026-12-08"))
        #expect(scoped.global[.sinceOrigin].value == dec("0.1"))
    }
}

@Suite("Time-weighted return of a line (unit value)")
struct LineReturnTests {
    @Test("the return of a line is the chain of its unit values, whatever is bought or sold")
    func unitValueChain() {
        let line = PositionHistory(
            id: 501, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-03", q: 20, u: 110, v: 2200),
                snapshot("2026-12-05", q: 5, u: 99, v: 495),
            ])
        let report = TimeWeightedReturn.line(line, asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("-0.01"))
        #expect(report.cumulativeReturn(from: day("2026-12-01"), through: day("2026-12-04")) == dec("0.1"))
        #expect(report.historyStart == day("2026-12-01"))
        #expect(!report.isApproximate)
    }

    @Test("snapshots without a unit value are ignored; the history starts at the first unit value")
    func missingUnitValues() {
        let line = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-11-30", q: 10, u: nil, v: 900), snapshot("2026-12-01", q: 10, u: 100, v: 1000),
                snapshot("2026-12-02", q: 10, u: nil, v: 5000), snapshot("2026-12-03", q: 10, u: 105, v: 1050),
            ])
        let report = TimeWeightedReturn.line(line, asOf: day("2026-12-08"))
        #expect(report.historyStart == day("2026-12-01"))
        #expect(report[.sinceOrigin].value == dec("0.05"))
    }

    @Test("a zero unit value: the next day is skipped and reported, no division by zero")
    func zeroUnitValue() {
        let line = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 1, u: 0, v: 0), snapshot("2026-12-02", q: 1, u: 50, v: 50),
                snapshot("2026-12-03", q: 1, u: 55, v: 55),
            ])
        let report = TimeWeightedReturn.line(line, asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(report[.sinceOrigin].skippedDays == [day("2026-12-02")])
    }

    @Test("the unit value of a deleted row is not a price: the chain stops at the last one before it")
    func deletedRowHasNoPrice() {
        let line = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-02", q: 10, u: 110, v: 1100),
                PositionSnapshot(day: day("2026-12-03"), quantity: 0, unitValue: 0, valuation: 0, deleted: true),
            ])
        let report = TimeWeightedReturn.line(line, asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(report.skippedDays.isEmpty)
    }

    @Test("a line without any unit value has no figure")
    func noUnitValue() {
        let line = PositionHistory(id: 1, currency: "EUR", snapshots: [snapshot("2026-12-01", q: nil, u: nil, v: 1000)])
        let report = TimeWeightedReturn.line(line, asOf: day("2026-12-08"))
        #expect(report.historyStart == nil)
        #expect(report[.sinceOrigin].value == nil)
    }
}

@Suite("Time-weighted return of an asset class")
struct ClassReturnTests {
    @Test("a purchase, a new line and a full sale are flows; the class earns what its lines of the day before earn")
    func quantityChangesAreFlows() {
        let first = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: 1000),
                snapshot("2026-12-02", q: 20, u: 110, v: 2200),  // 10 more bought at 110: flow +1,100, gain 100
            ])
        let second = PositionHistory(
            id: 2, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 5, u: 200, v: 1000),
                snapshot("2026-12-04", q: 0, u: 210, v: 0),  // all sold at 210: flow -1,050, gain 50
            ])
        let third = PositionHistory(
            id: 3, currency: "EUR",
            snapshots: [
                snapshot("2026-12-03", q: 1, u: 500, v: 500),  // new line: its value comes in as a flow
                snapshot("2026-12-04", q: 1, u: 550, v: 550),  // gain 50
            ])
        let report = TimeWeightedReturn.assetClass(
            positions: [first, second, third], accounts: [], asOf: day("2026-12-08"))
        // 2 Dec: 100 on 2,000. 4 Dec: 100 on 2,200 + 1,000 + 500.
        let expected = (1 + Decimal(100) / 2000) * (1 + Decimal(100) / 3700) - 1
        #expect(rounded(report[.sinceOrigin].value, 20) == rounded(expected, 20))
        #expect(report.cumulativeReturn(from: day("2026-12-01"), through: day("2026-12-03")) == dec("0.05"))
        #expect(!report.isApproximate)
        #expect(report[.sinceOrigin].skippedDays.isEmpty)
    }

    @Test("without a valuation the value is quantity times unit value")
    func valuationFromQuantityAndUnitValue() {
        let line = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: nil), snapshot("2026-12-02", q: 10, u: 110, v: nil),
            ])
        let report = TimeWeightedReturn.assetClass(positions: [line], accounts: [], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
    }

    @Test("an unchanged quantity needs no unit value: the change of valuation is the gain")
    func sameQuantityWithoutUnitValue() {
        let line = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: nil, v: 1000), snapshot("2026-12-02", q: 10, u: nil, v: 1100),
            ])
        let report = TimeWeightedReturn.assetClass(positions: [line], accounts: [], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(!report.isApproximate)
    }

    @Test("a change that cannot be split into flow and gain counts as a flow and makes the class approximate")
    func unsplittableChange() {
        let noQuantity = PositionHistory(
            id: 9, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: nil, u: nil, v: 1000), snapshot("2026-12-02", q: nil, u: nil, v: 1100),
            ])
        let noUnitValue = PositionHistory(
            id: 4, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-02", q: 20, u: nil, v: 2100),
            ])
        let fine = PositionHistory(
            id: 5, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-02", q: 10, u: 110, v: 1100),
            ])
        let report = TimeWeightedReturn.assetClass(
            positions: [noQuantity, noUnitValue, fine], accounts: [], asOf: day("2026-12-08"))
        #expect(rounded(report[.sinceOrigin].value, 20) == rounded(Decimal(100) / 3000, 20))
        #expect(report.isApproximate)
        #expect(report.approximatePositions == [4, 9])
        #expect(report.approximateAccounts.isEmpty)
    }

    @Test("an account without positions is one line of its class, with its own flows")
    func accountAsALine() {
        let passbook = account(
            12, [("2026-12-01", 1000), ("2026-12-02", 1510)],
            flows: [("2026-12-02", 500, "deposit"), ("2026-12-02", 10, "profit")])
        let fund = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-02", q: 10, u: 103, v: 1030),
            ])
        let report = TimeWeightedReturn.assetClass(positions: [fund], accounts: [passbook], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.02"))
        #expect(!report.isApproximate)
    }

    // Backend contract (ios-app_wealth-suite_backend, draft PR #20 at 56cddb7, README): a `deleted` row of
    // `/api/investments/history` ends the position, valuation 0 from then on; the final change is a sale, not a loss.
    @Test("a deleted row ends the position: its value leaves as a flow, whatever the row still carries")
    func deletedPosition() {
        let sold = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: 1000),
                PositionSnapshot(day: day("2026-12-03"), quantity: 10, unitValue: 100, valuation: 1000, deleted: true),
            ])
        let soldWithoutFields = PositionHistory(
            id: 2, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: nil, u: nil, v: 1000),
                PositionSnapshot(day: day("2026-12-03"), quantity: nil, unitValue: nil, valuation: nil, deleted: true),
            ])
        let kept = PositionHistory(
            id: 3, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-02", q: 10, u: 110, v: 1100),
                snapshot("2026-12-04", q: 10, u: 121, v: 1210),
            ])
        let report = TimeWeightedReturn.assetClass(
            positions: [sold, soldWithoutFields, kept], accounts: [], asOf: day("2026-12-08"))
        // 2 Dec: 100 on 3,000. 3 Dec: 2,000 leave, no gain. 4 Dec: 110 on the 1,100 that remain.
        let expected = (1 + Decimal(100) / 3000) * (1 + Decimal(110) / 1100) - 1
        #expect(rounded(report[.sinceOrigin].value, 20) == rounded(expected, 20))
        #expect(!report.isApproximate)
        #expect(report.skippedDays.isEmpty)
    }

    @Test("a position bought again after a deleted row comes back in as a flow")
    func deletedThenBoughtAgain() {
        let line = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: 1000),
                PositionSnapshot(day: day("2026-12-02"), quantity: 10, unitValue: 100, valuation: 1000, deleted: true),
                snapshot("2026-12-04", q: 10, u: 120, v: 1200), snapshot("2026-12-05", q: 10, u: 132, v: 1320),
            ])
        let other = PositionHistory(
            id: 2, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 1, u: 1000, v: 1000), snapshot("2026-12-06", q: 1, u: 1100, v: 1100),
            ])
        let report = TimeWeightedReturn.assetClass(positions: [line, other], accounts: [], asOf: day("2026-12-08"))
        // The 1,200 of the 4th are a purchase, though the quantity equals the one of the deleted row. Then 120 on
        // 2,200 on the 5th and 100 on 2,320 on the 6th.
        let expected = (1 + Decimal(120) / 2200) * (1 + Decimal(100) / 2320) - 1
        #expect(rounded(report[.sinceOrigin].value, 20) == rounded(expected, 20))
        #expect(!report.isApproximate)
    }

    @Test("unit values of the Powens backfill (no quantity, no valuation) feed the line, not the class")
    func backfilledUnitValues() {
        let line = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-11-01", q: nil, u: 80, v: nil), snapshot("2026-11-15", q: nil, u: 90, v: nil),
                snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-02", q: 10, u: 110, v: 1100),
            ])
        let classReport = TimeWeightedReturn.assetClass(positions: [line], accounts: [], asOf: day("2026-12-08"))
        #expect(classReport.historyStart == day("2026-12-01"))
        #expect(classReport[.sinceOrigin].value == dec("0.1"))
        #expect(!classReport.isApproximate)
        let lineReport = TimeWeightedReturn.line(line, asOf: day("2026-12-08"))
        #expect(lineReport.historyStart == day("2026-11-01"))
        #expect(rounded(lineReport[.sinceOrigin].value, 20) == dec("0.375"))
    }

    @Test("a snapshot with nothing to value is ignored")
    func emptySnapshot() {
        let line = PositionHistory(
            id: 1, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 100, v: 1000), snapshot("2026-12-02", q: nil, u: nil, v: nil),
                snapshot("2026-12-03", q: 10, u: 110, v: 1100),
            ])
        let report = TimeWeightedReturn.assetClass(positions: [line], accounts: [], asOf: day("2026-12-08"))
        #expect(report[.sinceOrigin].value == dec("0.1"))
        #expect(!report.isApproximate)
    }
}

/// A caller's own class type: the engine only needs it to be `Hashable`.
private enum SyntheticClass: Hashable, Sendable {
    case cash
    case equities
}

@Suite("Time-weighted return of a portfolio (global, per class, per line)")
struct PortfolioReturnTests {
    private func portfolio<Class: Hashable & Sendable>(cash: Class, equities: Class) -> PortfolioReturns<Class> {
        let checking = AccountHistory(
            id: 11, currency: "EUR",
            values: [
                DatedValue(day: day("2026-12-01"), value: 500), DatedValue(day: day("2026-12-02"), value: 5000),
            ], transactions: [])
        let passbook = account(
            12, [("2026-12-01", 1000), ("2026-12-02", 1010)], flows: [("2026-12-02", 10, "profit")])
        let sharePlan = account(
            13, [("2026-12-01", 2000), ("2026-12-02", 2700)],
            flows: [("2026-12-02", 500, "deposit"), ("2026-12-02", -500, "market_order")])
        let etf = PositionHistory(
            id: 501, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 10, u: 150, v: 1500), snapshot("2026-12-02", q: 13, u: 165, v: 2145),
            ])
        let fund = PositionHistory(
            id: 502, currency: "EUR",
            snapshots: [
                snapshot("2026-12-01", q: 5, u: 100, v: 500), snapshot("2026-12-02", q: 5, u: 101, v: 505),
            ])
        return TimeWeightedReturn.portfolio(
            accounts: [
                PortfolioAccount(history: checking, inScope: false, lineOfClass: nil),
                PortfolioAccount(history: passbook, inScope: true, lineOfClass: cash),
                PortfolioAccount(history: sharePlan, inScope: true, lineOfClass: nil),
            ],
            positions: [
                PortfolioPosition(history: etf, assetClass: equities),
                PortfolioPosition(history: fund, assetClass: equities),
            ],
            asOf: day("2026-12-08"))
    }

    @Test("global over the accounts in scope, one report per class, per line and per account")
    func levels() {
        let returns = portfolio(cash: "cash", equities: "equities")
        // In scope: 10 of interest and 200 of market gain (700 minus the 500 deposited) on 3,000.
        #expect(returns.global[.sinceOrigin].value == dec("0.07"))
        #expect(!returns.global.isApproximate)
        #expect(Set(returns.perClass.keys) == ["cash", "equities"])
        #expect(returns.perClass["cash"]?[.sinceOrigin].value == dec("0.01"))
        // ETF: 3 bought at 165, gain 2,145 - 1,500 - 495 = 150; fund: gain 5; on 2,000.
        #expect(returns.perClass["equities"]?[.sinceOrigin].value == dec("0.0775"))
        #expect(Set(returns.perLine.keys) == [501, 502])
        #expect(returns.perLine[501]?[.sinceOrigin].value == dec("0.1"))
        #expect(returns.perLine[502]?[.sinceOrigin].value == dec("0.01"))
        #expect(Set(returns.perAccount.keys) == [11, 12, 13])
        #expect(returns.perAccount[13]?[.sinceOrigin].value == dec("0.1"))
        // Out of scope and without transactions: approximate on its own, without touching the global figure.
        #expect(returns.perAccount[11]?.isApproximate == true)
    }

    @Test("the class is any Hashable type of the caller")
    func opaqueClass() {
        let returns = portfolio(cash: SyntheticClass.cash, equities: SyntheticClass.equities)
        #expect(returns.perClass[.cash]?[.sinceOrigin].value == dec("0.01"))
        #expect(returns.perClass[.equities]?[.sinceOrigin].value == dec("0.0775"))
    }

    @Test("nothing in scope: no global figure")
    func nothingInScope() {
        let returns: PortfolioReturns<String> = TimeWeightedReturn.portfolio(
            accounts: [], positions: [], asOf: day("2026-12-08"))
        #expect(returns.global.historyStart == nil)
        #expect(returns.global[.sinceOrigin].value == nil)
        #expect(returns.perClass.isEmpty)
        #expect(returns.perLine.isEmpty)
    }
}
