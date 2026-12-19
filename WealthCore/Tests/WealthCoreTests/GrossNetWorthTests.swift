import Foundation
import Testing

@testable import WealthCore

private struct List: Decodable { let accounts: [Account] }

private func accounts(_ rows: String) throws -> [Account] {
    try JSONDecoder().decode(List.self, from: Data(#"{"accounts": [\#(rows)]}"#.utf8)).accounts
}

private func summary() throws -> Summary {
    try Summary.decode(
        Data(#"{"net_worth": {"EUR": 1}, "accounts": 1, "last_webhook_at": null, "connections": []}"#.utf8))
}

private let en = Locale(identifier: "en_US")

/// Assets 300 000 (checking 20 000 + life insurance 280 000), a mortgage of −180 000, a consumer credit of −10 000.
private let household = """
    {"id": 1, "type": "checking", "balance": 20000, "currency": "EUR"},
    {"id": 2, "type": "lifeinsurance", "balance": 280000, "currency": "EUR"},
    {"id": 3, "type": "loan", "balance": -180000, "currency": "EUR", "loan": {"type": "mortgage", "rate": 1.2}},
    {"id": 4, "type": "consumercredit", "balance": -10000, "currency": "EUR", "loan": {"type": "consumercredit"}}
    """

@Suite("Gross worth and net worth excl. mortgage (#132)")
struct GrossNetWorthTests {
    @Test("the loan type is read from the nested loan object, leniently")
    func loanType() throws {
        let rows = try accounts(
            """
            {"id": 1, "type": "loan", "loan": {"type": "mortgage"}},
            {"id": 2, "type": "loan", "loan": null},
            {"id": 3, "type": "loan", "loan": {"type": 7}},
            {"id": 4, "type": "loan", "loan": "garbage"},
            {"id": 5, "type": "checking"}
            """)
        #expect(rows.map(\.loanType) == ["mortgage", nil, nil, nil, nil])
    }

    @Test("the loan type survives the summary cache: a launch from the cache still knows the mortgage")
    func cacheRoundTrip() throws {
        let rows = try accounts(household)
        let again = try JSONDecoder().decode([Account].self, from: JSONEncoder().encode(rows))
        #expect(again == rows)
        #expect(again.map(\.loanType) == [nil, nil, "mortgage", "consumercredit"])
    }

    @Test("criterion 1: gross 300 000, net excl. mortgage 290 000")
    func household1() throws {
        let totals = AccountTotals(try accounts(household))
        #expect(totals.gross == ["EUR": 300_000])
        #expect(totals.netExcludingMortgage == ["EUR": 290_000])
        #expect(!totals.hasCreditOfUnknownType)
        #expect(totals.netWorth == ["EUR": 110_000], "the backend-comparable plain sum is unchanged")
    }

    @Test("criterion 2: a loan with no loan object or no type is deducted, and flagged")
    func unknownLoanType() throws {
        let totals = AccountTotals(
            try accounts(household + #", {"id": 5, "type": "loan", "balance": -5000, "currency": "EUR", "loan": null}"#)
        )
        #expect(totals.netExcludingMortgage == ["EUR": 285_000])
        #expect(totals.hasCreditOfUnknownType)
    }

    @Test("decision 2026-12-19: a generic or unlisted loan type is deducted, and flagged too")
    func genericOrUnlistedLoanType() throws {
        for row in [
            #"{"id": 1, "type": "loan", "balance": -50, "currency": "EUR", "loan": {"type": "loan"}}"#,
            #"{"id": 1, "type": "loan", "balance": -50, "currency": "EUR", "loan": {"type": "bridgeloan"}}"#,
            #"{"id": 1, "type": "consumercredit", "balance": -50, "currency": "EUR", "loan": {"type": "other"}}"#,
        ] {
            let totals = AccountTotals(try accounts(row))
            #expect(totals.netExcludingMortgage == ["EUR": -50], "\(row)")
            #expect(totals.hasCreditOfUnknownType, "\(row)")
        }
        for row in [
            #"{"id": 1, "type": "loan", "balance": -50, "currency": "EUR", "loan": {"type": "consumercredit"}}"#,
            #"{"id": 1, "type": "revolvingcredit", "balance": -50, "currency": "EUR", "loan": {"type": "revolvingcredit"}}"#,
        ] {
            #expect(!AccountTotals(try accounts(row)).hasCreditOfUnknownType, "\(row)")
        }
    }

    @Test("a loan's sign is not trusted: a debt reported above zero is still deducted (networth.liabilities)")
    func positiveLoan() throws {
        let totals = AccountTotals(
            try accounts(
                #"{"id": 1, "type": "checking", "balance": 100, "currency": "EUR"}, {"id": 2, "type": "revolvingcredit", "balance": 30, "currency": "EUR"}"#
            ))
        #expect(totals.gross == ["EUR": 100] && totals.netExcludingMortgage == ["EUR": 70])
    }

    @Test("an overdraft lowers the gross; disabled accounts count nowhere; currencies stay apart")
    func edges() throws {
        let totals = AccountTotals(
            try accounts(
                """
                {"id": 1, "type": "checking", "balance": -50, "currency": "EUR"},
                {"id": 2, "type": "savings", "balance": 1000, "currency": "EUR"},
                {"id": 3, "type": "savings", "balance": 999, "currency": "EUR", "disabled": true},
                {"id": 4, "type": "consumercredit", "balance": -20, "currency": "USD"}
                """))
        #expect(totals.gross == ["EUR": 950, "USD": 0])
        #expect(totals.netExcludingMortgage == ["EUR": 950, "USD": -20])
    }

    @Test("only mortgages: gross and net are equal, both shown")
    func onlyMortgage() throws {
        let totals = AccountTotals(
            try accounts(
                #"{"id": 1, "type": "checking", "balance": 10, "currency": "EUR"}, {"id": 2, "type": "loan", "balance": -9, "currency": "EUR", "loan": {"type": "mortgage"}}"#
            ))
        #expect(totals.gross == totals.netExcludingMortgage)
        let p = SummaryPresentation(try summary(), totals: totals, locale: en)
        #expect(p.worth.count == 1)
    }

    @Test("the presentation pairs gross and net per currency, known currencies first, with the unknown-type line")
    func presentation() throws {
        let totals = AccountTotals(
            try accounts(
                household
                    + #", {"id": 5, "type": "loan", "balance": -5, "currency": "EUR"}, {"id": 6, "type": "checking", "balance": 7}"#
            ))
        let p = SummaryPresentation(try summary(), totals: totals, locale: en)
        #expect(p.worth.map(\.id) == ["EUR", "?"])
        #expect(p.worth[0].gross.amount == 300_000 && p.worth[0].net.amount == 289_995)
        #expect(p.worth[0].gross.amountText == "€300,000.00")
        #expect(p.unknownCreditNotice == "A credit of unknown type is deducted from the net worth.")
        #expect(p.canSwapWorth)
    }

    @Test("criterion 5: summary only (accounts unavailable): no pair, no swap, the backend total and its notice")
    func fallback() throws {
        let p = SummaryPresentation(accountsUnavailable: try summary(), locale: en)
        #expect(p.worth.isEmpty && !p.canSwapWorth && p.unknownCreditNotice == nil)
        #expect(p.totals.map(\.amount) == [1] && p.totalsNotice != nil)
    }

    @Test("criteria 3, 4: the swap choice is kept, default gross first")
    func preference() throws {
        let suite = "test.worth.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = WorthTilePreference(defaults: defaults)
        #expect(!preference.netFirst)
        preference.set(netFirst: true)
        #expect(WorthTilePreference(defaults: defaults).netFirst)
        preference.set(netFirst: true)
        #expect(WorthTilePreference(defaults: defaults).netFirst, "the state is written as given, not flipped")
        preference.set(netFirst: false)
        #expect(!WorthTilePreference(defaults: defaults).netFirst)
    }

    @Test("the loan type is normalised: case and spaces ignored, empty is no type")
    func loanTypeNormalised() throws {
        let rows = try accounts(
            """
            {"id": 1, "type": "loan", "balance": -100, "currency": "EUR", "loan": {"type": "Mortgage"}},
            {"id": 2, "type": "loan", "balance": -100, "currency": "EUR", "loan": {"type": " mortgage "}},
            {"id": 3, "type": "loan", "balance": -100, "currency": "EUR", "loan": {"type": ""}}
            """)
        #expect(rows.map(\.loanType) == ["mortgage", "mortgage", nil])
        let totals = AccountTotals(rows)
        #expect(totals.netExcludingMortgage == ["EUR": -100], "both mortgages skipped, the untyped loan deducted")
        #expect(totals.hasCreditOfUnknownType, "an empty loan type is an unknown type")
    }

    @Test("the unknown-type flag: only for a loan account, its type read leniently")
    func unknownTypeFlagScope() throws {
        let credit = AccountTotals(
            try accounts(#"{"id": 1, "type": "consumercredit", "balance": -50, "currency": "EUR", "loan": null}"#))
        #expect(credit.netExcludingMortgage == ["EUR": -50])
        #expect(!credit.hasCreditOfUnknownType, "a consumer credit is no mortgage whatever its loan object")
        let loan = AccountTotals(
            try accounts(#"{"id": 1, "type": " Loan ", "balance": -50, "currency": "EUR", "loan": null}"#))
        #expect(loan.hasCreditOfUnknownType)
    }

    @Test("every field survives the summary cache, and a file of the previous version still reads")
    func cacheEveryField() throws {
        let full = try accounts(
            """
            {"id": 9, "id_connection": 4, "name": "Home", "type": "loan", "balance": -1.5, "currency": "EUR",
             "iban": "FR00", "disabled": true, "display": false, "last_update": "2026-12-18 10:00:00",
             "connector": "Bank", "loan": {"type": "mortgage"}}
            """)
        let again = try JSONDecoder().decode([Account].self, from: JSONEncoder().encode(full))
        #expect(again == full)
        let a = try #require(again.first)
        #expect(a.idConnection == 4 && a.name == "Home" && a.iban == "FR00" && a.disabled && a.display == false)
        #expect(a.lastUpdate == "2026-12-18 10:00:00" && a.connector == "Bank" && a.loanType == "mortgage")
        let previous = Data(
            #"[{"id": 9, "id_connection": 4, "name": "Home", "type": "loan", "balance": -1.5, "currency": "EUR", "iban": "FR00", "disabled": false, "display": true, "last_update": "x", "connector": "Bank"}]"#
                .utf8)
        let old = try #require(try JSONDecoder().decode([Account].self, from: previous).first)
        #expect(old.loanType == nil && old.display == true && old.iban == "FR00")
    }
}
