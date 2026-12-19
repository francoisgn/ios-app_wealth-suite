import Foundation
import Testing

@testable import WealthCore

private struct List: Decodable { let accounts: [Account] }

private func accounts(_ rows: String) throws -> [Account] {
    try JSONDecoder().decode(List.self, from: Data(#"{"accounts": [\#(rows)]}"#.utf8)).accounts
}

private let en = Locale(identifier: "en_US")

private let summary = #"{"net_worth": {"EUR": 1}, "accounts": 1, "last_webhook_at": null, "connections": []}"#

@Suite("The summary's worth tile on the All tab of the accounts (#140)")
struct AccountsWorthTileTests {
    /// The All tab and the summary, built from the same accounts.
    private func both(_ rows: String) throws -> (AccountsPresentation, SummaryPresentation) {
        let list = try accounts(rows)
        let all = AccountsPresentation(accounts: list, order: AccountOrder(), locale: en)
        let home = SummaryPresentation(
            try Summary.decode(Data(summary.utf8)), totals: AccountTotals(list), locale: en)
        return (all, home)
    }

    @Test("criteria 1, 2: the household gives the summary's pair, gross 300 000, net excl. mortgage 290 000")
    func household() throws {
        let (all, home) = try both(
            """
            {"id": 1, "type": "checking", "balance": 20000, "currency": "EUR"},
            {"id": 2, "type": "lifeinsurance", "balance": 280000, "currency": "EUR"},
            {"id": 3, "type": "loan", "balance": -180000, "currency": "EUR", "loan": {"type": "mortgage"}},
            {"id": 4, "type": "consumercredit", "balance": -10000, "currency": "EUR", "loan": {"type": "consumercredit"}}
            """)
        #expect(all.worth.map(\.gross.amount) == [300_000])
        #expect(all.worth.map(\.net.amount) == [290_000])
        #expect(all.worth == home.worth)
        #expect(all.unknownCreditNotice == nil)
    }

    @Test("an untyped loan, several currencies, a disabled account: the same pairs and line as the summary")
    func edges() throws {
        let (all, home) = try both(
            """
            {"id": 1, "type": "checking", "balance": 100, "currency": "EUR"},
            {"id": 2, "type": "loan", "balance": -40, "currency": "EUR"},
            {"id": 3, "type": "checking", "balance": 9, "currency": "USD"},
            {"id": 4, "type": "checking", "balance": 5},
            {"id": 5, "type": "checking", "balance": 1000, "currency": "EUR", "disabled": true}
            """)
        #expect(all.worth.map(\.id) == ["EUR", "USD", "?"])
        #expect(all.worth == home.worth)
        #expect(all.unknownCreditNotice == home.unknownCreditNotice)
        #expect(all.unknownCreditNotice != nil)
    }

    @Test("no enabled account: no pair, the tab keeps its Total card")
    func none() throws {
        let (all, _) = try both(#"{"id": 1, "type": "checking", "balance": 5, "currency": "EUR", "disabled": true}"#)
        #expect(all.worth.isEmpty && all.unknownCreditNotice == nil)
    }

    @Test("a bank's presentation pairs only that bank's enabled accounts")
    func bankScoped() throws {
        let list = try accounts(
            """
            {"id": 1, "id_connection": 7, "type": "checking", "balance": 100, "currency": "EUR"},
            {"id": 2, "id_connection": 7, "type": "checking", "balance": 50, "currency": "EUR", "disabled": true},
            {"id": 3, "id_connection": 8, "type": "checking", "balance": 9, "currency": "EUR"}
            """)
        let bank = AccountsPresentation(accounts: list, order: AccountOrder(), locale: en, connection: 7)
        #expect(bank.worth.map(\.gross.amount) == [100])
    }
}
