import Foundation
import Testing

@testable import WealthCore

private func day(_ iso: String) -> LocalDay {
    LocalDay(iso: iso)!
}

private func decimal(_ text: String) -> Decimal {
    Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))!
}

private let today = day("2026-12-09")

private func item(
    type: ManualItem.Kind = .liability, label: String = "Home loan", currency: String = "EUR",
    value: String = "100000", owner: ManualItem.Owner = .me, share: String = "100", asOf: String = "2026-01-15",
    mortgage: Mortgage? = nil
) -> ManualItem {
    ManualItem(
        type: type, label: label, currency: currency, value: decimal(value), owner: owner, share: decimal(share),
        asOf: day(asOf), mortgage: mortgage)
}

private func mortgage(rate: String = "8", payment: String = "733.76", end: String = "2056-01-15") -> Mortgage {
    Mortgage(rate: decimal(rate), monthlyPayment: decimal(payment), endDate: day(end))
}

@Suite("Manual items: the backend's manual.data contract and its validation")
struct ManualItemTests {
    @Test("decodes the value the backend stores, unknown fields ignored")
    func decoding() throws {
        let json = """
            {"type": "liability", "label": "Home loan", "currency": "EUR", "value": 181234.56, "owner": "joint",
             "share": 62.5, "as_of": "2026-11-30", "later_field": [1],
             "mortgage": {"rate": 1.35, "monthly_payment": 912.4, "end_date": "2041-06-05", "later": true}}
            """
        let decoded = try JSONDecoder().decode(ManualItem.self, from: Data(json.utf8))
        #expect(
            decoded
                == item(
                    value: "181234.56", owner: .joint, share: "62.5", asOf: "2026-11-30",
                    mortgage: mortgage(rate: "1.35", payment: "912.4", end: "2041-06-05")))
        let asset = try JSONDecoder().decode(
            ManualItem.self,
            from: Data(
                #"{"type":"asset","label":"Car","currency":"EUR","value":9000,"owner":"me","share":100,"as_of":"2026-01-02"}"#
                    .utf8))
        #expect(asset.mortgage == nil)
        #expect(asset.type == .asset)
    }

    @Test(
        "refuses a value that is not a manual item",
        arguments: [
            #"{"type":"asset","label":"Car","currency":"EUR","value":1,"owner":"me","share":100,"as_of":"2026-02-30"}"#,
            #"{"type":"asset","label":"Car","currency":"EUR","value":1,"owner":"me","share":100}"#,
        ])
    func refusesMalformed(json: String) {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ManualItem.self, from: Data(json.utf8)) }
    }

    @Test("an unknown kind or owner of a later backend still decodes, is kept as sent and cannot be sent back")
    func unknownKindAndOwner() throws {
        let json = """
            [{"type":"crypto","label":"Coins","currency":"EUR","value":1,"owner":"me","share":100,"as_of":"2026-01-02"},
             {"type":"asset","label":"Car","currency":"EUR","value":9,"owner":"trust","share":100,"as_of":"2026-01-02"},
             {"type":"asset","label":"Bike","currency":"EUR","value":5,"owner":"me","share":100,"as_of":"2026-01-02"}]
            """
        let items = try JSONDecoder().decode([ManualItem].self, from: Data(json.utf8))
        #expect(items.count == 3)
        #expect(items[0].type == .unknown("crypto"))
        #expect(items[1].owner == .unknown("trust"))
        #expect(items[2].type == .asset)
        let today = day("2026-06-01")
        #expect(items[0].problems(todayUTC: today) == [.type])
        #expect(items[1].problems(todayUTC: today) == [.owner])
        #expect(items[2].problems(todayUTC: today).isEmpty)
        let back = String(decoding: try JSONEncoder().encode(items[0]), as: UTF8.self)
        #expect(back.contains(#""type":"crypto""#))
        #expect(items[0].estimatedValue(on: today) == 1)
    }

    @Test("encodes exactly the contract's keys, written whole, numbers as written")
    func encoding() throws {
        let full = item(
            value: "181234.56", owner: .joint, share: "62.5", asOf: "2026-11-30",
            mortgage: mortgage(rate: "1.35", payment: "912.4", end: "2041-06-05"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let text = String(decoding: try encoder.encode(full), as: UTF8.self)
        #expect(
            text
                == #"{"as_of":"2026-11-30","currency":"EUR","label":"Home loan","mortgage":{"end_date":"2041-06-05","monthly_payment":912.4,"rate":1.35},"owner":"joint","share":62.5,"type":"liability","value":181234.56}"#
        )
        #expect(try JSONDecoder().decode(ManualItem.self, from: Data(text.utf8)) == full)
        // no mortgage: the key is absent, not null (the backend refuses a null mortgage)
        let plain = String(decoding: try encoder.encode(item(type: .asset, label: "Car")), as: UTF8.self)
        #expect(!plain.contains("mortgage"))
    }

    @Test("a coherent item has no problem")
    func valid() {
        #expect(item().problems(todayUTC: today).isEmpty)
        #expect(item(mortgage: mortgage()).problems(todayUTC: today).isEmpty)
        #expect(item(type: .asset, value: "0").problems(todayUTC: today).isEmpty)
        #expect(item(value: "1000000000000", mortgage: mortgage(rate: "0")).problems(todayUTC: today).isEmpty)
        #expect(item(mortgage: mortgage(rate: "100", payment: "1000000000000")).problems(todayUTC: today).isEmpty)
        #expect(item(owner: .partner, share: "0").problems(todayUTC: today).isEmpty)
        #expect(item(owner: .joint, share: "0.5").problems(todayUTC: today).isEmpty)
        #expect(item(owner: .joint, share: "99.5").problems(todayUTC: today).isEmpty)
    }

    @Test("label: 1 to 100 characters as stored, at least one visible")
    func label() {
        func problems(_ label: String) -> [ManualItem.Problem] { item(label: label).problems(todayUTC: today) }
        #expect(problems("") == [.label])
        #expect(problems("   ") == [.label])
        #expect(problems("\u{200B}\t\u{00A0}") == [.label])  // format, control and space characters only
        #expect(problems(" a ").isEmpty)
        #expect(problems(String(repeating: "a", count: 100)).isEmpty)
        #expect(problems(String(repeating: "a", count: 101)) == [.label])
        // the backend counts code points: "e" + combining accent is 2, so 50 of them fit and 51 do not
        #expect(problems(String(repeating: "e\u{0301}", count: 50)).isEmpty)
        #expect(problems(String(repeating: "e\u{0301}", count: 51)) == [.label])
    }

    @Test(
        "currency: three ASCII capitals", arguments: ["", "eur", "EU", "EURO", "E1R", "EUR ", "ÉUR", "ＥＵＲ"])
    func currency(code: String) {
        #expect(item(currency: code).problems(todayUTC: today) == [.currency])
    }

    @Test("value: 0 to 10^12")
    func value() {
        #expect(item(value: "-0.01").problems(todayUTC: today) == [.value])
        #expect(item(value: "1000000000000.01").problems(todayUTC: today) == [.value])
        var notANumber = item()
        notANumber.value = .nan
        #expect(notANumber.problems(todayUTC: today) == [.value])
    }

    @Test("as of: at most one day ahead of the UTC day")
    func asOf() {
        #expect(item(asOf: "2026-12-10").problems(todayUTC: today).isEmpty)
        #expect(item(asOf: "2026-12-11").problems(todayUTC: today) == [.asOfInFuture])
    }

    @Test("owner and share go together: me 100, partner 0, joint strictly between")
    func assignment() {
        func problems(_ owner: ManualItem.Owner, _ share: String) -> [ManualItem.Problem] {
            item(owner: owner, share: share).problems(todayUTC: today)
        }
        #expect(problems(.me, "99") == [.shareDoesNotMatchOwner])
        #expect(problems(.partner, "1") == [.shareDoesNotMatchOwner])
        #expect(problems(.joint, "0") == [.shareDoesNotMatchOwner])
        #expect(problems(.joint, "100") == [.shareDoesNotMatchOwner])
        #expect(problems(.joint, "-1") == [.share])
        #expect(problems(.me, "100.5") == [.share])
    }

    @Test("mortgage: only on a liability, rate 0 to 100, payment above 0, end after the value's day")
    func mortgageRules() {
        func problems(_ mortgage: Mortgage, type: ManualItem.Kind = .liability) -> [ManualItem.Problem] {
            item(type: type, mortgage: mortgage).problems(todayUTC: today)
        }
        #expect(problems(mortgage(), type: .asset) == [.mortgageOnAsset])
        #expect(problems(mortgage(rate: "-0.1")) == [.mortgageRate])
        #expect(problems(mortgage(rate: "100.1")) == [.mortgageRate])
        #expect(problems(mortgage(payment: "0")) == [.mortgagePayment])
        #expect(problems(mortgage(payment: "-5")) == [.mortgagePayment])
        #expect(problems(mortgage(payment: "1000000000000.01")) == [.mortgagePayment])
        #expect(problems(mortgage(end: "2026-01-15")) == [.mortgageEndNotAfterAsOf])
        #expect(problems(mortgage(end: "2026-01-16")).isEmpty)
    }

    @Test("every problem is reported, in the order of the form")
    func several() {
        let bad = item(
            type: .asset, label: "", currency: "eur", value: "-1", owner: .me, share: "50", asOf: "2027-01-01",
            mortgage: mortgage(rate: "101", payment: "0", end: "2026-01-01"))
        #expect(
            bad.problems(todayUTC: today) == [
                .label, .currency, .value, .asOfInFuture, .shareDoesNotMatchOwner, .mortgageOnAsset, .mortgageRate,
                .mortgagePayment, .mortgageEndNotAfterAsOf,
            ])
    }

    @Test("a value older than 12 months is to update")
    func toUpdate() {
        #expect(!item(asOf: "2025-12-09").isToUpdate(today: today))
        #expect(item(asOf: "2025-12-08").isToUpdate(today: today))
        #expect(!item(asOf: "2026-12-09").isToUpdate(today: today))
    }
}

@Suite("Mortgage: remaining capital estimated between two manual values")
struct MortgageEstimateTests {
    // Reference loan: 100,000 at 8 % a year over 30 years, 733.76 a month (figure cited in Mortgage.swift).
    private let loan = item(mortgage: mortgage(end: "2057-01-15"))  // end pushed back to read the 360th payment

    @Test("nothing is repaid before the first monthly date")
    func beforeFirstPayment() {
        #expect(loan.estimatedValue(on: day("2026-01-15")) == 100_000)
        #expect(loan.estimatedValue(on: day("2026-02-14")) == 100_000)
        #expect(loan.estimatedValue(on: day("2025-06-01")) == 100_000)  // a day before the value: the value
    }

    @Test("each month: interest on what is left, the rest of the payment repays capital")
    func firstMonths() {
        // month 1: interest 100,000 × 0.08 / 12 = 666.67, capital 67.09, left 99,932.91
        #expect(loan.estimatedValue(on: day("2026-02-15")) == decimal("99932.91"))
        #expect(loan.estimatedValue(on: day("2026-03-14")) == decimal("99932.91"))
        // month 2: interest 99,932.9067 × 0.08 / 12 = 666.2194, capital 67.5406, left 99,865.37
        #expect(loan.estimatedValue(on: day("2026-03-15")) == decimal("99865.37"))
    }

    @Test("matches the closed form of the annuity at any month")
    func closedForm() {
        let rate = 0.08 / 12
        for months in [1, 12, 60, 120, 240, 300, 359] {
            let growth = pow(1 + rate, Double(months))
            let expected = 100_000 * growth - 733.76 * (growth - 1) / rate
            let estimate = loan.estimatedValue(on: day("2026-01-15").adding(months: months))
            #expect(abs(NSDecimalNumber(decimal: estimate).doubleValue - expected) < 0.01, "month \(months)")
        }
    }

    @Test("the published payment repays the loan in 360 months, to the cent it is rounded to")
    func publishedPayment() {
        let last = day("2026-01-15").adding(months: 360)
        // 733.76 is the exact payment (733.7646) rounded down: a few units are left; one cent more overpays
        let left = loan.estimatedValue(on: last)
        #expect(left > 0 && left < 10)
        let oneCentMore = item(mortgage: mortgage(payment: "733.77", end: "2057-01-15"))
        #expect(oneCentMore.estimatedValue(on: last) == 0)
        #expect(oneCentMore.estimatedValue(on: last.adding(months: -1)) > 700)
    }

    @Test("from the end date on: 0, and never negative")
    func pastEnd() {
        let loan = item(mortgage: mortgage(end: "2030-01-15"))
        #expect(loan.estimatedValue(on: day("2030-01-14")) > 0)
        #expect(loan.estimatedValue(on: day("2030-01-15")) == 0)
        #expect(loan.estimatedValue(on: day("2090-01-01")) == 0)
        let overpaid = item(value: "1000", mortgage: mortgage(payment: "600"))
        #expect(overpaid.estimatedValue(on: day("2026-02-15")) == decimal("406.67"))
        #expect(overpaid.estimatedValue(on: day("2026-03-15")) == 0)
        #expect(overpaid.estimatedValue(on: day("2026-09-15")) == 0)
    }

    @Test("rate 0: the payments alone")
    func zeroRate() {
        let loan = item(value: "12000", mortgage: mortgage(rate: "0", payment: "500"))
        #expect(loan.estimatedValue(on: day("2026-07-15")) == 9_000)
        #expect(loan.estimatedValue(on: day("2028-01-15")) == 0)
    }

    @Test("a payment that does not cover the interest never raises the estimate above the value")
    func paymentBelowInterest() {
        let loan = item(mortgage: mortgage(payment: "600"))  // interest alone is 666.67 a month
        #expect(loan.estimatedValue(on: day("2036-01-15")) == 100_000)
        let interestOnly = item(mortgage: mortgage(rate: "12", payment: "1000"))
        #expect(interestOnly.estimatedValue(on: day("2036-01-15")) == 100_000)
    }

    @Test("monthly dates follow the day of the value, the last day of a shorter month")
    func monthEnds() {
        let loan = item(asOf: "2026-01-31", mortgage: mortgage(end: "2057-01-15"))
        #expect(loan.estimatedValue(on: day("2026-02-27")) == 100_000)
        #expect(loan.estimatedValue(on: day("2026-02-28")) == decimal("99932.91"))
        #expect(loan.estimatedValue(on: day("2026-03-30")) == decimal("99932.91"))
        #expect(loan.estimatedValue(on: day("2026-03-31")) == decimal("99865.37"))
    }

    @Test("without a mortgage, or on an asset, the value is the value")
    func noMortgage() {
        #expect(item().estimatedValue(on: day("2030-01-01")) == 100_000)
        #expect(item(type: .asset, mortgage: mortgage()).estimatedValue(on: day("2030-01-01")) == 100_000)
    }

    @Test("an incoherent mortgage leaves the value as it is")
    func incoherent() {
        #expect(item(mortgage: mortgage(payment: "0")).estimatedValue(on: day("2030-01-01")) == 100_000)
        #expect(item(mortgage: mortgage(rate: "-1")).estimatedValue(on: day("2030-01-01")) == 100_000)
        #expect(item(value: "-5", mortgage: mortgage()).estimatedValue(on: day("2030-01-01")) == -5)
    }

    @Test("a very long loan is bounded work")
    func longLoan() {
        let loan = item(
            value: "1000000000000", mortgage: mortgage(rate: "100", payment: "1000000000000", end: "9999-12-31"))
        #expect(loan.estimatedValue(on: day("9999-12-30")) == 0)
        let slow = item(value: "1000000000000", mortgage: mortgage(rate: "0", payment: "0.01", end: "9999-12-31"))
        #expect(slow.estimatedValue(on: day("9999-12-30")) > 0)
    }
}
