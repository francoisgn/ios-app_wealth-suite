import Foundation
import Testing

@testable import WealthCore

private func dec(_ text: String) -> Decimal {
    Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))!
}

/// Inputs where nothing moves unless a test sets it: return equal to inflation (zero real return), no savings,
/// no spending.
private func inputs(
    start: Decimal = 0, age: Int = 40, retire: Int = 65, horizon: Int = 100, savings: Decimal = 0,
    increase: Decimal = 0, basis: RetirementInputs.SavingsIncreaseBasis = .aboveInflation, spending: Decimal = 0,
    inflation: String = "0.02", expected: String = "0.02", weaker: String? = nil, stronger: String? = nil
) -> RetirementInputs {
    RetirementInputs(
        startingBalance: start, currentAge: age, retirementAge: retire, horizonAge: horizon, monthlySavings: savings,
        yearlySavingsIncrease: increase, savingsIncreaseBasis: basis, monthlySpending: spending,
        inflation: dec(inflation), expectedReturn: dec(expected), weakerReturn: dec(weaker ?? expected),
        strongerReturn: dec(stronger ?? expected))
}

private func project(_ inputs: RetirementInputs) -> RetirementProjectionReport {
    try! RetirementProjection.project(inputs)
}

@Suite("Retirement projection (#17): today's euros, monthly steps, one point per year")
struct RetirementProjectionTests {
    // Reference by hand: with a return equal to inflation the real return is zero, so the balance in today's
    // euros is plain arithmetic. 10 000 + 24 × 500 = 22 000 at 42; then 1 000 a month: 10 000 left at 43, the
    // next 10 months take it to exactly 0, the 11th cannot be paid.
    @Test("zero real return: savings add up, spending takes them down, to the month")
    func zeroRealReturn() {
        let report = project(inputs(start: 10_000, age: 40, retire: 42, horizon: 46, savings: 500, spending: 1_000))
        #expect(report.ages == [40, 41, 42, 43, 44, 45, 46])
        #expect(report.expected.balances == [10_000, 16_000, 22_000, 10_000, 0, 0, 0])
        #expect(report.expected.balanceAtRetirement == 22_000)
        #expect(report.expected.lastsUntil == RetirementAge(years: 43, months: 10))
        #expect(report.expected.realYearlyReturn == 0)
        #expect(report.retirementIndex == 2)
    }

    // Reference: real yearly factor F = (1 + return) / (1 + inflation), the Fisher relation
    // (https://en.wikipedia.org/wiki/Fisher_equation, exact form). Without flows the balance after n years is
    // B × F^n: 100 000 × (1.05 / 1.02)^10 = 133 626.0937… (computed apart with Python's decimal, 60 digits).
    @Test("growth alone compounds the real return: B × ((1+r)/(1+i))^n")
    func growthAlone() {
        let report = project(inputs(start: 100_000, age: 40, retire: 60, horizon: 60, expected: "0.05"))
        #expect(report.expected.balances[10] == dec("133626.09"))
        #expect(report.expected.balances[1] == dec("102941.18"))
        #expect(report.expected.lastsUntil == nil)
    }

    // Reference: future value of an ordinary annuity (payment at the end of each period),
    // FV = s × ((1 + m)^k − 1) / m, https://en.wikipedia.org/wiki/Time_value_of_money#Future_value_of_an_annuity,
    // with the monthly rate m = F^(1/12) − 1 so that twelve months compound to the yearly factor F exactly.
    // F = 1.05 / 1.02, m = 0.00241854805298601965…
    // 12 months of 1 000: 1 000 × (F − 1) / m = 12 160.918…
    // 24 months of 1 000 on top of 20 000: 20 000 × F² + 1 000 × (F² − 1) / m = 45 873.281…
    @Test("monthly savings are paid at the end of each month: ordinary annuity")
    func annuity() {
        let one = project(inputs(age: 40, retire: 41, horizon: 41, savings: 1_000, expected: "0.05"))
        #expect(one.expected.balances == [0, dec("12160.92")])
        let two = project(inputs(start: 20_000, age: 40, retire: 42, horizon: 42, savings: 1_000, expected: "0.05"))
        #expect(two.expected.balances[2] == dec("45873.28"))
    }

    // Reference: same annuity formula for withdrawals at the end of each month. 300 000 at retirement, 2 000 a
    // month, F = 1.05 / 1.02: after 12 months 300 000 × F − 2 000 × (F − 1) / m = 284 501.693…; the balance stays
    // positive while F^(n/12) ≤ w / (w − B × m), that is n ≤ 186.55: 186 months are paid, 15 years and 6 months.
    @Test("in retirement the spending is withdrawn each month until a month cannot be paid")
    func drawdown() {
        let report = project(
            inputs(start: 300_000, age: 65, retire: 65, horizon: 100, spending: 2_000, expected: "0.05"))
        #expect(report.expected.balances[1] == dec("284501.69"))
        #expect(report.expected.lastsUntil == RetirementAge(years: 80, months: 6))
        #expect(report.expected.balances[15] > 0)
        #expect(report.expected.balances[16] == 0)
        #expect(report.expected.balances.last == 0)
        #expect(report.expected.balanceAtRetirement == 300_000)
    }

    @Test("savings that outlast the horizon have no depletion age")
    func neverDepleted() {
        let report = project(inputs(start: 1_000_000, age: 60, retire: 60, horizon: 62, spending: 1_000))
        #expect(report.expected.lastsUntil == nil)
        #expect(report.expected.balances == [1_000_000, 988_000, 976_000])
    }

    // Reference: 50 000 × (1.01 / 1.03)^5 = 45 330.525…; real return 1.01 / 1.03 − 1 = −0.0194174757…
    @Test("a return below inflation shrinks the savings in real terms, without an error")
    func returnBelowInflation() {
        let report = project(
            inputs(start: 50_000, age: 40, retire: 45, horizon: 45, inflation: "0.03", expected: "0.01"))
        #expect(report.expected.balances[5] == dec("45330.53"))
        #expect(report.expected.realYearlyReturn < 0)
        #expect(report.expected.shrinksInRealTerms)
        #expect(zip(report.expected.balances, report.expected.balances.dropFirst()).allSatisfy { $0 > $1 })
        #expect(!project(inputs(start: 50_000)).expected.shrinksInRealTerms)
    }

    // By hand, zero real return: year 1 pays 12 × 1 000, year 2 pays 12 × 1 100, year 3 pays 12 × 1 210.
    @Test("the yearly increase of savings applies every twelve months, above inflation")
    func savingsIncreaseAboveInflation() {
        let report = project(inputs(age: 40, retire: 43, horizon: 43, savings: 1_000, increase: dec("0.10")))
        #expect(report.expected.balances == [0, 12_000, 25_200, 39_720])
    }

    // A nominal increase equal to inflation keeps the savings flat in today's euros; a nominal increase of zero
    // loses inflation each year: year 2 pays 12 × 1 000 / 1.02 = 11 764.705…
    @Test("a nominal yearly increase of savings is deflated by inflation")
    func savingsIncreaseNominal() {
        let flat = project(
            inputs(age: 40, retire: 42, horizon: 42, savings: 1_000, increase: dec("0.02"), basis: .nominal))
        #expect(flat.expected.balances == [0, 12_000, 24_000])
        let eroded = project(inputs(age: 40, retire: 42, horizon: 42, savings: 1_000, increase: 0, basis: .nominal))
        #expect(eroded.expected.balances == [0, 12_000, dec("23764.71")])
    }

    @Test("the weaker and stronger paths are the same projection with their own return")
    func bands() {
        let all = inputs(
            start: 50_000, age: 40, retire: 65, horizon: 100, savings: 800, increase: dec("0.01"), spending: 2_500,
            expected: "0.05", weaker: "0.03", stronger: "0.07")
        let report = project(all)
        for (path, rate) in [(report.weaker, "0.03"), (report.stronger, "0.07")] {
            let alone = project(
                inputs(
                    start: 50_000, age: 40, retire: 65, horizon: 100, savings: 800, increase: dec("0.01"),
                    spending: 2_500, expected: rate))
            #expect(path == alone.expected)
        }
        for index in report.ages.indices {
            #expect(report.weaker.balances[index] <= report.expected.balances[index])
            #expect(report.expected.balances[index] <= report.stronger.balances[index])
        }
        #expect(report.weaker.balances[25] < report.expected.balances[25])
        #expect(report.weaker.lastsUntil! < report.expected.lastsUntil!)
        #expect(report.expected.lastsUntil! < (report.stronger.lastsUntil ?? RetirementAge(years: 999, months: 0)))
    }

    @Test("the same inputs always give the same report")
    func deterministic() {
        let all = inputs(
            start: 12_345, savings: 678, spending: 2_000, expected: "0.047", weaker: "0.02", stronger: "0.07")
        #expect(project(all) == project(all))
    }

    @Test("nonsense inputs are refused with their reasons, for the form")
    func validation() {
        #expect(RetirementProjection.validate(inputs()).isEmpty)
        #expect(RetirementProjection.validate(inputs(age: 65, retire: 65)).isEmpty)
        #expect(RetirementProjection.validate(inputs(age: 66, retire: 65)) == [.retirementAgeBelowCurrentAge])
        #expect(RetirementProjection.validate(inputs(age: 40, retire: 65, horizon: 64)) == [.horizonBelowRetirementAge])
        #expect(RetirementProjection.validate(inputs(age: 65, retire: 65, horizon: 65)) == [.horizonNotAfterCurrentAge])
        #expect(RetirementProjection.validate(inputs(age: -1)) == [.ageOutOfRange])
        #expect(RetirementProjection.validate(inputs(horizon: 151)) == [.ageOutOfRange])
        #expect(RetirementProjection.validate(inputs(start: -1)) == [.negativeAmount(.startingBalance)])
        #expect(RetirementProjection.validate(inputs(savings: -1)) == [.negativeAmount(.monthlySavings)])
        #expect(RetirementProjection.validate(inputs(spending: -1)) == [.negativeAmount(.monthlySpending)])
        #expect(RetirementProjection.validate(inputs(inflation: "-1")) == [.rateOutOfRange(.inflation)])
        #expect(
            RetirementProjection.validate(inputs(expected: "1.01", stronger: "1.01")).contains(
                .rateOutOfRange(.expectedReturn)))
        #expect(
            RetirementProjection.validate(inputs(increase: dec("-1.5"))) == [.rateOutOfRange(.yearlySavingsIncrease)])
        #expect(
            RetirementProjection.validate(inputs(expected: "0.05", weaker: "0.06", stronger: "0.07")) == [
                .bandsOutOfOrder
            ])
        #expect(
            RetirementProjection.validate(inputs(expected: "0.05", weaker: "0.03", stronger: "0.04")) == [
                .bandsOutOfOrder
            ])
        #expect(RetirementProjection.validate(inputs(start: Decimal.nan)) == [.negativeAmount(.startingBalance)])
        // Several problems are all reported, and the projection refuses with the same list.
        let bad = inputs(start: -1, age: 70, retire: 65)
        #expect(
            RetirementProjection.validate(bad) == [.retirementAgeBelowCurrentAge, .negativeAmount(.startingBalance)])
        #expect(
            throws: RetirementInputError(issues: [.retirementAgeBelowCurrentAge, .negativeAmount(.startingBalance)])
        ) {
            try RetirementProjection.project(bad)
        }
    }

    @Test("inflation is bounded: a collapse to -90% would overflow Decimal into a silently wrong result")
    func inflationIsBounded() {
        let extreme = inputs(
            age: 0, retire: 150, horizon: 150, increase: 0, basis: .nominal, inflation: "-0.9", expected: "1.0",
            weaker: "1.0", stronger: "1.0")
        #expect(RetirementProjection.validate(extreme) == [.rateOutOfRange(.inflation)])
        #expect(throws: RetirementInputError(issues: [.rateOutOfRange(.inflation)])) {
            try RetirementProjection.project(extreme)
        }
        #expect(
            RetirementProjection.validate(inputs(inflation: "-0.21", expected: "0", weaker: "0", stronger: "0")) == [
                .rateOutOfRange(.inflation)
            ])
        #expect(
            RetirementProjection.validate(inputs(inflation: "1.01", expected: "0", weaker: "0", stronger: "0")) == [
                .rateOutOfRange(.inflation)
            ])
        #expect(
            RetirementProjection.validate(inputs(inflation: "-0.2", expected: "0", weaker: "0", stronger: "0")).isEmpty)
        #expect(
            RetirementProjection.validate(inputs(inflation: "1", expected: "0", weaker: "0", stronger: "0")).isEmpty)
    }

    @Test("amounts are capped: the largest accepted ones, with the extreme rates, stay finite")
    func amountsAreCapped() {
        let cap = RetirementProjection.maxAmount
        #expect(RetirementProjection.validate(inputs(start: cap)).isEmpty)
        #expect(RetirementProjection.validate(inputs(start: cap + 1)) == [.amountTooLarge(.startingBalance)])
        #expect(RetirementProjection.validate(inputs(savings: cap + 1)) == [.amountTooLarge(.monthlySavings)])
        #expect(RetirementProjection.validate(inputs(spending: cap + 1)) == [.amountTooLarge(.monthlySpending)])
        let worst = project(
            inputs(
                start: cap, age: 0, retire: 150, horizon: 150, savings: cap, increase: 1, basis: .nominal,
                inflation: "-0.2", expected: "1", weaker: "1", stronger: "1"))
        #expect(
            worst.expected.balances.allSatisfy {
                !$0.isNaN && $0 >= 0 && $0 < Decimal(sign: .plus, exponent: 120, significand: 1)
            })
    }

    @Test("the largest accepted inputs stay finite")
    func limits() {
        let report = project(
            inputs(
                start: 1_000_000_000, age: 0, retire: 150, horizon: 150, savings: 1_000_000, increase: 1,
                inflation: "0", expected: "1", weaker: "-0.99", stronger: "1"))
        #expect(report.ages.count == 151)
        #expect(report.expected.balances.allSatisfy { !$0.isNaN && $0 >= 0 })
        #expect(report.weaker.balances.allSatisfy { !$0.isNaN && $0 >= 0 })
    }

    // 2^(1/12) = 1.0594630943592952645618252949463… (the equal-tempered semitone, a known constant).
    @Test("the monthly factor compounds to the yearly one over twelve months")
    func twelfthRoot() {
        #expect(RetirementProjection.twelfthRoot(1) == 1)
        #expect(RetirementProjection.twelfthRoot(2) == dec("1.059463094359295264561825"))
        for value in ["0.01", "0.5", "0.98", "1.0294117647", "2"] {
            let root = RetirementProjection.twelfthRoot(dec(value))
            #expect(abs(pow(root, 12) - dec(value)) < dec("0.000000000000000001"), "\(value)")
        }
    }

    @Test("an age orders by years then months")
    func ageOrder() {
        #expect(RetirementAge(years: 80, months: 6) < RetirementAge(years: 81, months: 0))
        #expect(RetirementAge(years: 80, months: 6) < RetirementAge(years: 80, months: 7))
    }
}
