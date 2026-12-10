import Foundation
import Testing

@testable import WealthCore

private func account(_ id: Int, _ balance: String?, currency: String? = "EUR", disabled: Bool = false) -> Account {
    var json = "{\"id\": \(id), \"disabled\": \(disabled)"
    if let balance { json += ", \"balance\": \(balance)" }
    if let currency { json += ", \"currency\": \"\(currency)\"" }
    return try! JSONDecoder().decode(Account.self, from: Data((json + "}").utf8))
}

private func rows(_ json: String) throws -> [UserDataRow] {
    try JSONDecoder().decode(UserDataPage.self, from: Data(json.utf8)).rows
}

private func assignments(_ pairs: [Int: AccountAssignment]) -> AccountAssignments {
    AccountAssignments(pairs)
}

@Suite("Household views (#8): me, partner, household")
struct HouseholdViewsTests {
    // MARK: Assignment

    @Test("an assignment is coherent or it is not one: me 100, partner 0, joint strictly between")
    func coherence() {
        #expect(AccountAssignment(owner: .me, share: 100) == .me)
        #expect(AccountAssignment(owner: .partner, share: 0) == .partner)
        #expect(AccountAssignment(owner: .joint, share: 50) == .joint())
        #expect(AccountAssignment.joint()?.share == 50)
        #expect(AccountAssignment.joint(share: 70)?.share == 70)
        #expect(AccountAssignment(owner: .joint, share: Decimal(string: "33.5")!) != nil)
        for (owner, share) in [
            (Owner.me, 99), (.me, 0), (.partner, 1), (.partner, 100), (.joint, 0), (.joint, 100), (.joint, -5),
            (.joint, 120),
        ] as [(Owner, Decimal)] {
            #expect(AccountAssignment(owner: owner, share: share) == nil, "\(owner) \(share)")
        }
    }

    // MARK: Totals

    @Test("me and partner split a joint account by its share; the household counts all of it")
    func jointShare() {
        let accounts = [account(1, "1000"), account(2, "400"), account(3, "600.10"), account(4, "200")]
        let totals = HouseholdViews.totals(
            accounts: accounts,
            assignments: assignments([1: .me, 2: .partner, 3: .joint()!, 4: .joint(share: 70)!]))
        #expect(totals.viewsAvailable)
        #expect(totals[.me] == ["EUR": Decimal(string: "1440.05")!])  // 1000 + 300.05 + 140
        #expect(totals[.partner] == ["EUR": Decimal(string: "760.05")!])  // 400 + 300.05 + 60
        #expect(totals[.household] == ["EUR": Decimal(string: "2200.10")!])
        #expect(totals.toLabel == [])
    }

    @Test("the two personal views always add up to the household when every account is labelled")
    func partsAddUp() {
        // A share that does not divide the balance evenly: the partner's part is the rest, to the last digit.
        let accounts = [account(1, "100.01"), account(2, "-0.07")]
        let third = AccountAssignment(owner: .joint, share: Decimal(string: "33.33")!)!
        let totals = HouseholdViews.totals(accounts: accounts, assignments: assignments([1: third, 2: third]))
        let me = totals[.me]["EUR"] ?? 0
        let partner = totals[.partner]["EUR"] ?? 0
        #expect(me + partner == totals[.household]["EUR"])
        #expect(me == Decimal(string: "33.310002")!)
    }

    @Test("an unassigned account counts in the household only and is listed to label")
    func unassigned() {
        let accounts = [account(1, "1000"), account(2, "250"), account(3, "50")]
        let totals = HouseholdViews.totals(accounts: accounts, assignments: assignments([1: .me]))
        #expect(totals[.me] == ["EUR": 1000])
        #expect(totals[.partner] == [:])
        #expect(totals[.household] == ["EUR": 1300])
        #expect(totals.toLabel == [2, 3])
        // An assignment for an account that no longer exists changes nothing.
        let stale = HouseholdViews.totals(
            accounts: [account(1, "10")], assignments: assignments([1: .me, 9: .partner]))
        #expect(stale[.partner] == [:])
        #expect(stale.toLabel == [])
    }

    @Test("a debt lowers the views it belongs to; totals are per currency")
    func debtsAndCurrencies() {
        let accounts = [
            account(1, "1000"), account(2, "-300"), account(3, "80", currency: "USD"), account(4, "5", currency: nil),
        ]
        let totals = HouseholdViews.totals(
            accounts: accounts, assignments: assignments([1: .me, 2: .joint()!, 3: .partner, 4: .me]))
        #expect(totals[.me] == ["EUR": 850, "?": 5])
        #expect(totals[.partner] == ["EUR": -150, "USD": 80])
        #expect(totals[.household] == ["EUR": 700, "USD": 80, "?": 5])
    }

    @Test("a disabled account is out of every view and never to label; an account without a balance adds nothing")
    func disabledAndNoBalance() {
        let accounts = [account(1, "100"), account(2, "999", disabled: true), account(3, nil)]
        let totals = HouseholdViews.totals(accounts: accounts, assignments: assignments([1: .me]))
        #expect(totals[.household] == ["EUR": 100])
        #expect(totals.toLabel == [3])
    }

    @Test("backend without owner support: views hidden, everything counted as me")
    func olderBackend() {
        let accounts = [account(1, "1000"), account(2, "250"), account(3, "9", disabled: true)]
        let totals = HouseholdViews.totals(accounts: accounts, assignments: nil)
        #expect(!totals.viewsAvailable)
        #expect(totals[.me] == ["EUR": 1250])
        #expect(totals[.household] == ["EUR": 1250])
        #expect(totals[.partner] == [:])
        #expect(totals.toLabel == [])
    }

    @Test("the amount of one account in a view, for the account list")
    func perAccount() {
        let joint = account(1, "200")
        let known = assignments([1: .joint(share: 70)!])
        #expect(HouseholdViews.amount(of: joint, in: .me, assignments: known) == 140)
        #expect(HouseholdViews.amount(of: joint, in: .partner, assignments: known) == 60)
        #expect(HouseholdViews.amount(of: joint, in: .household, assignments: known) == 200)
        let nobody = assignments([:])
        #expect(HouseholdViews.amount(of: joint, in: .me, assignments: nobody) == 0)
        #expect(HouseholdViews.amount(of: joint, in: .household, assignments: nobody) == 200)
        #expect(HouseholdViews.amount(of: joint, in: .me, assignments: nil) == 200)
        #expect(HouseholdViews.amount(of: joint, in: .partner, assignments: nil) == 0)
        #expect(HouseholdViews.amount(of: account(2, nil), in: .household, assignments: nil) == nil)
    }

    // MARK: Decoding `GET /api/user-data`

    @Test("assignments are read from the user-data rows, pinned from the phone or given by a rule")
    func decodesRows() throws {
        let page = """
            {"rows": [
              {"seq": 1, "kind": "account", "item": 11, "field": "assignment", "value": {"owner": "me", "share": 100},
               "source": "iphone", "updated_at": "2026-12-09T10:00:00Z"},
              {"seq": 2, "kind": "account", "item": 12, "field": "assignment",
               "value": {"owner": "joint", "share": 62.5}, "source": "rule", "updated_at": "2026-12-09T10:00:01Z"},
              {"seq": 3, "kind": "manual", "item": "house-1", "field": "data",
               "value": {"type": "real_estate", "owner": "partner", "share": 0}, "source": "iphone"},
              {"seq": 4, "kind": "rule", "item": "r1", "field": "data",
               "value": {"match": {"name": "joint"}, "owner": "joint", "share": 50}, "source": "iphone"}
            ], "next": 4, "more": false, "latest": 4}
            """
        var known = AccountAssignments()
        known.apply(try rows(page))
        #expect(known[11] == .me)
        #expect(known[12] == AccountAssignment(owner: .joint, share: Decimal(string: "62.5")!))
        #expect(known.count == 2)
        #expect(known.source(of: 11) == "iphone")
        #expect(known.source(of: 12) == "rule")
    }

    @Test("a row of another kind is ignored even with the field `assignment` and an integer item")
    func otherKindsIgnored() throws {
        let page = """
            {"rows": [
              {"seq": 1, "kind": "account", "item": 11, "field": "assignment", "value": {"owner": "me", "share": 100},
               "source": "iphone"},
              {"seq": 2, "kind": "rule", "item": 11, "field": "assignment", "value": {"owner": "partner", "share": 0},
               "source": "rule"},
              {"seq": 3, "kind": "manual", "item": 12, "field": "assignment", "value": {"owner": "me", "share": 100},
               "source": "iphone"}
            ]}
            """
        var known = AccountAssignments()
        known.apply(try rows(page))
        #expect(known[11] == .me)
        #expect(known[12] == nil)
        #expect(known.count == 1)
        #expect(known.source(of: 11) == "iphone")
    }

    @Test("a later row replaces an earlier one; a cleared value makes the account unassigned again")
    func laterRowsWin() throws {
        var known = AccountAssignments([11: .me, 12: .partner])
        known.apply(
            try rows(
                """
                {"rows": [
                  {"seq": 7, "kind": "account", "item": 11, "field": "assignment", "value": {"owner": "partner", "share": 0}},
                  {"seq": 8, "kind": "account", "item": 12, "field": "assignment", "value": null},
                  {"seq": 9, "kind": "account", "item": 11, "field": "assignment", "value": {"owner": "joint", "share": 40}}
                ]}
                """))
        #expect(known[11] == .joint(share: 40))
        #expect(known[12] == nil)
    }

    @Test(
        "tolerant decoding: an owner the app does not know, an incoherent or missing value leaves the account to label")
    func tolerantRows() throws {
        var known = AccountAssignments([1: .me, 2: .me, 3: .me, 4: .me, 5: .me])
        known.apply(
            try rows(
                """
                {"rows": [
                  {"seq": 1, "kind": "account", "item": 1, "field": "assignment", "value": {"owner": "child", "share": 10}},
                  {"seq": 2, "kind": "account", "item": 2, "field": "assignment", "value": {"owner": "joint", "share": 100}},
                  {"seq": 3, "kind": "account", "item": 3, "field": "assignment", "value": {"share": 50}},
                  {"seq": 4, "kind": "account", "item": 4, "field": "assignment"},
                  {"seq": 5, "kind": "account", "item": "five", "field": "assignment", "value": {"owner": "partner", "share": 0}},
                  {"seq": 6, "kind": "account", "item": 6, "field": "nickname", "value": "x"},
                  {"seq": 7, "kind": "account", "item": 7, "field": "assignment",
                   "value": {"owner": "me", "share": 100, "since": "2026"}, "extra": true},
                  {"kind": "account", "item": 8, "field": "assignment", "value": {"owner": "me", "share": "100"}}
                ], "unknown": 1}
                """))
        #expect(known[1] == nil)
        #expect(known[2] == nil)
        #expect(known[3] == nil)
        #expect(known[4] == nil)
        #expect(known[5] == .me)  // a row that names no account id touches nothing
        #expect(known[6] == nil)
        #expect(known[7] == .me)  // unknown fields are ignored
        #expect(known[8] == nil)
        #expect(try rows("{}").isEmpty)
    }
}
