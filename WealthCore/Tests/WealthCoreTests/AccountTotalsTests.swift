import Foundation
import Testing

@testable import WealthCore

private struct List: Decodable { let accounts: [Account] }

private func accounts(_ rows: String) throws -> [Account] {
    try JSONDecoder().decode(List.self, from: Data(#"{"accounts": [\#(rows)]}"#.utf8)).accounts
}

private func summary(_ json: String) throws -> Summary { try Summary.decode(Data(json.utf8)) }

// Exact comparisons use balances a binary double holds exactly, so they do not depend on how a Foundation version
// decodes a JSON number into a Decimal.
@Suite("Account totals")
struct AccountTotalsTests {
    @Test("the balances add up per currency")
    func perCurrency() throws {
        let t = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": 1000.5, "currency": "EUR"},
                {"id": 2, "balance": 234.25, "currency": "EUR"},
                {"id": 3, "balance": -50.25, "currency": "USD"}
                """))
        #expect(t.netWorth == ["EUR": Decimal(string: "1234.75")!, "USD": Decimal(string: "-50.25")!])
        #expect(t.accounts == 3)
    }

    @Test("a disabled account leaves the totals and the count")
    func disabledExcluded() throws {
        let t = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": 100, "currency": "EUR"},
                {"id": 2, "balance": 900, "currency": "EUR", "disabled": true},
                {"id": 3, "balance": 7, "currency": "GBP", "disabled": true}
                """))
        #expect(t.netWorth == ["EUR": 100])
        #expect(t.accounts == 1)
    }

    @Test("an account without a currency (null or empty) goes under \"?\"")
    func unknownCurrency() throws {
        let t = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": 3, "currency": null},
                {"id": 2, "balance": 4.5},
                {"id": 3, "balance": 1, "currency": ""},
                {"id": 4, "balance": 10, "currency": "EUR"}
                """))
        #expect(t.netWorth == ["?": Decimal(string: "8.5")!, "EUR": 10])
        #expect(t.accounts == 4)
    }

    @Test("an account without a balance counts, and adds nothing")
    func nullBalance() throws {
        let t = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": null, "currency": "EUR"},
                {"id": 2, "balance": 12, "currency": "EUR"},
                {"id": 3, "balance": null, "currency": "CHF"}
                """))
        #expect(t.netWorth == ["EUR": 12, "CHF": 0])
        #expect(t.accounts == 3)
    }

    @Test("no account: no total, zero accounts")
    func empty() {
        let t = AccountTotals([])
        #expect(t.netWorth.isEmpty && t.accounts == 0)
    }

    @Test("the Powens display flag is not read (#64 decides)")
    func displayIgnored() throws {
        let t = AccountTotals(try accounts(#"{"id": 1, "balance": 5, "currency": "EUR", "display": false}"#))
        #expect(t.netWorth == ["EUR": 5] && t.accounts == 1)
    }

    @Test("the fixture gives what the backend's /api/summary gives for the same rows")
    func fixtureParity() throws {
        let url = try #require(
            Bundle.module.url(forResource: "accounts", withExtension: "json", subdirectory: "Fixtures"))
        let t = AccountTotals(try JSONDecoder().decode(List.self, from: Data(contentsOf: url)).accounts)
        // store.py › summary: enabled accounts grouped by currency, null currency → "?", null balances → 0.
        let s = try summary(
            #"{"net_worth": {"EUR": 1234.57, "?": 0}, "accounts": 2, "last_webhook_at": null, "connections": []}"#)
        #expect(t.accounts == 2)
        #expect(t.matches(s))
    }

    @Test("consistency check: same totals to the cent and same count, else a difference")
    func matches() throws {
        let t = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": 0.1, "currency": "EUR"},
                {"id": 2, "balance": 0.2, "currency": "EUR"}
                """))
        let body = { (worth: String, n: Int) in
            #"{"net_worth": \#(worth), "accounts": \#(n), "last_webhook_at": null, "connections": []}"#
        }
        #expect(t.matches(try summary(body(#"{"EUR": 0.3}"#, 2))))
        #expect(!t.matches(try summary(body(#"{"EUR": 0.31}"#, 2))))
        #expect(!t.matches(try summary(body(#"{"EUR": 0.3}"#, 3))))
        #expect(!t.matches(try summary(body(#"{"EUR": 0.3, "USD": 0}"#, 2))))
        #expect(!t.matches(try summary(body(#"{"USD": 0.3}"#, 2))))
    }

    @Test("consistency check rounds the phone's exact sum to the cent, half away from zero, like the backend")
    func matchesRoundsSubCent() throws {
        let body = { (worth: String) in
            #"{"net_worth": \#(worth), "accounts": 2, "last_webhook_at": null, "connections": []}"#
        }
        // 0.004 + 0.004 = 0.008 → 0.01 (not truncated to 0.00, not left unrounded)
        let small = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": 0.004, "currency": "EUR"},
                {"id": 2, "balance": 0.004, "currency": "EUR"}
                """))
        #expect(small.matches(try summary(body(#"{"EUR": 0.01}"#))))
        #expect(!small.matches(try summary(body(#"{"EUR": 0.0}"#))))
        // negative (L01): -0.008 → -0.01
        let negative = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": -0.004, "currency": "EUR"},
                {"id": 2, "balance": -0.004, "currency": "EUR"}
                """))
        #expect(negative.matches(try summary(body(#"{"EUR": -0.01}"#))))
        #expect(!negative.matches(try summary(body(#"{"EUR": 0.0}"#))))
        // a tie (0.125, exact in binary) goes away from zero, not to even: 0.13 and -0.13
        let tie = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": 0.0625, "currency": "EUR"},
                {"id": 2, "balance": 0.0625, "currency": "EUR"}
                """))
        #expect(tie.matches(try summary(body(#"{"EUR": 0.13}"#))))
        let negativeTie = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": -0.0625, "currency": "EUR"},
                {"id": 2, "balance": -0.0625, "currency": "EUR"}
                """))
        #expect(negativeTie.matches(try summary(body(#"{"EUR": -0.13}"#))))
    }

    @Test(
        "null and empty currencies are summed under \"?\" here; the backend's dict comprehension overwrites one with the other"
    )
    func unknownCurrencyIsSummed() throws {
        // Not strict parity with store.py › summary: the phone is the more correct side (nothing is lost).
        let t = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": 1},
                {"id": 2, "balance": 2, "currency": ""}
                """))
        #expect(t.netWorth == ["?": 3])
    }

    @Test("the summary screen shows the phone's totals, with the backend's connections and webhook time")
    func presentation() throws {
        let s = try summary(
            """
            {"net_worth": {"EUR": 1}, "accounts": 9, "last_webhook_at": "2026-12-07T15:15:16+00:00",
             "connections": [{"id": 1, "connector": "Banque Test", "state": "SCARequired", "error": null}]}
            """)
        let t = AccountTotals(
            try accounts(
                """
                {"id": 1, "balance": 1234.57, "currency": "EUR"},
                {"id": 2, "balance": 10.5, "currency": "USD"},
                {"id": 3, "balance": 3}
                """))
        let p = SummaryPresentation(s, totals: t, locale: Locale(identifier: "en_US"))
        #expect(p.totals.map(\.text) == ["€1,234.57", "$10.50", "3.00 (unknown currency)"])
        #expect(p.accounts == 3)
        #expect(p.attention.map(\.id) == [1])
        #expect(p.lastWebhookAt != nil && !p.isWaitingFirstSync)
    }

    @Test(
        "same accounts on both sides: the screen is the one built from /api/summary alone, plus the gross / net pair (#132)"
    )
    func presentationUnchanged() throws {
        let today = try #require(LocalDay(year: 2026, month: 12, day: 9))
        let backend = SyntheticBackend(today: today, connectionNeedingAttention: true)
        let s = try Summary.decode(backend.reply(path: "/api/summary", query: [:]).body)
        let rows = try JSONDecoder().decode(List.self, from: backend.reply(path: "/api/accounts", query: [:]).body)
        let t = AccountTotals(rows.accounts)
        let locale = Locale(identifier: "fr_FR")
        #expect(t.matches(s))
        let fromAccounts = SummaryPresentation(s, totals: t, locale: locale)
        let fromSummary = SummaryPresentation(s, locale: locale)
        #expect(fromAccounts.totals == fromSummary.totals && fromAccounts.accounts == fromSummary.accounts)
        #expect(fromAccounts.problems == fromSummary.problems && fromAccounts.attention == fromSummary.attention)
        #expect(fromAccounts.lastWebhookAt == fromSummary.lastWebhookAt && fromAccounts.totalsNotice == nil)
        #expect(!fromAccounts.worth.isEmpty && fromSummary.worth.isEmpty)
    }
}
