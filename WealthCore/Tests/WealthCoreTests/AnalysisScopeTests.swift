import Foundation
import Testing

@testable import WealthCore

private func account(
    _ id: Int, type: String? = "checking", connection: Int? = 1, connector: String? = "Bank A",
    name: String? = nil, disabled: Bool = false
) -> Account {
    var fields: [String: Any] = ["id": id, "disabled": disabled]
    fields["type"] = type
    fields["id_connection"] = connection
    fields["connector"] = connector
    fields["name"] = name ?? "Account \(id)"
    return try! JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: fields))
}

private func tx(_ id: Int, _ account: Int?, _ date: String?, _ value: Decimal = -10) -> BankTransaction {
    BankTransaction(id: id, idAccount: account, date: date, value: value, wording: nil)
}

private func month(_ text: String) -> MonthKey {
    MonthKey(iso: text)!
}

private func day(_ text: String) -> LocalDay {
    LocalDay(iso: text)!
}

private func decoded(_ json: String) throws -> AnalysisScope {
    try JSONDecoder().decode(AnalysisScope.self, from: Data(json.utf8))
}

/// 1 and 2: checking at bank A; 3: livret A at bank A; 4: PEA at bank B; 5: loan at bank B.
private let household = [
    account(1), account(2), account(3, type: "livret_a"),
    account(4, type: "pea", connection: 2, connector: "Bank B"),
    account(5, type: "loan", connection: 2, connector: "Bank B"),
]

private let today = day("2026-12-09")

@Suite("Analysis scope (#37): period, account categories, accounts")
struct AnalysisScopeTests {
    // MARK: Period

    @Test("each preset gives whole calendar months that end with the current one")
    func presets() {
        func range(_ period: AnalysisScope.Period, _ on: String = "2026-12-09") -> String {
            let months = period.months(today: day(on))
            return "\(months.lowerBound)...\(months.upperBound)"
        }
        #expect(range(.currentMonth) == "2026-12...2026-12")
        #expect(range(.lastMonths(3)) == "2026-10...2026-12")
        #expect(range(.lastMonths(6)) == "2026-07...2026-12")
        #expect(range(.lastMonths(12)) == "2026-01...2026-12")
        #expect(range(.thisYear) == "2026-01...2026-12")
        #expect(range(.custom(from: month("2025-03"), through: month("2025-08"))) == "2025-03...2025-08")
    }

    @Test("a preset crosses the year and does not depend on the day of the month")
    func monthEdges() {
        for on in ["2026-02-01", "2026-02-28"] {
            let months = AnalysisScope.Period.lastMonths(3).months(today: day(on))
            #expect(months == month("2025-12")...month("2026-02"), "\(on)")
            #expect(AnalysisScope.Period.thisYear.months(today: day(on)) == month("2026-01")...month("2026-02"))
        }
        #expect(AnalysisScope.Period.lastMonths(12).months(today: day("2026-01-31")).lowerBound == month("2025-02"))
        // 31 March minus one month is February, never skipped (no day arithmetic on a 31).
        #expect(AnalysisScope.Period.lastMonths(2).months(today: day("2026-03-31")).lowerBound == month("2026-02"))
    }

    @Test("the month is the user's local month, not the UTC one")
    func localDay() throws {
        // 2026-11-30 23:30 UTC is already 1 December in Paris.
        let instant = Date(timeIntervalSince1970: 1_796_081_400)
        let paris = LocalDay(instant, in: try #require(TimeZone(identifier: "Europe/Paris")))
        let utc = LocalDay(instant, in: try #require(TimeZone(identifier: "UTC")))
        #expect(AnalysisScope.Period.currentMonth.months(today: paris).upperBound == month("2026-12"))
        #expect(AnalysisScope.Period.currentMonth.months(today: utc).upperBound == month("2026-11"))
    }

    @Test("a preset never leaves the calendar, and a count below one is one month")
    func periodLimits() {
        #expect(
            AnalysisScope.Period.lastMonths(12).months(today: day("0001-03-05")) == month("0001-01")...month("0001-03"))
        #expect(AnalysisScope.Period.lastMonths(0).months(today: today) == month("2026-12")...month("2026-12"))
        #expect(AnalysisScope.Period.lastMonths(-4).months(today: today) == month("2026-12")...month("2026-12"))
    }

    @Test("a custom range that ends before it starts is refused, and resolves to its start month only")
    func customRange() {
        let backwards = AnalysisScope(period: .custom(from: month("2026-06"), through: month("2026-03")))
        #expect(backwards.problem == .endBeforeStart)
        #expect(backwards.period.months(today: today) == month("2026-06")...month("2026-06"))
        let oneMonth = AnalysisScope(period: .custom(from: month("2026-06"), through: month("2026-06")))
        #expect(oneMonth.problem == nil)
    }

    // MARK: Accounts

    @Test("all accounts: every enabled account")
    func allAccounts() {
        let accounts = household + [account(6, disabled: true)]
        #expect(AnalysisScope().accountIDs(among: accounts) == [1, 2, 3, 4, 5])
    }

    @Test("categories: the accounts whose category is chosen")
    func byCategory() {
        #expect(AnalysisScope(accounts: .categories([.current])).accountIDs(among: household) == [1, 2])
        #expect(AnalysisScope(accounts: .categories([.pea, .debts])).accountIDs(among: household) == [4, 5])
    }

    @Test("categories follow the caller's own classification when it gives one")
    func categoryOverride() {
        let scope = AnalysisScope(accounts: .categories([.retirement]))
        let ids = scope.accountIDs(among: household) { $0.id == 3 ? .retirement : Envelope(powensType: $0.type) }
        #expect(ids == [3])
    }

    @Test("one by one: the chosen accounts that still exist")
    func oneByOne() {
        #expect(AnalysisScope(accounts: .accounts([2, 4])).accountIDs(among: household) == [2, 4])
        // 9 was removed since: dropped silently.
        #expect(AnalysisScope(accounts: .accounts([2, 9])).accountIDs(among: household) == [2])
        // A disabled account is no longer offered.
        let accounts = household + [account(6, disabled: true)]
        #expect(AnalysisScope(accounts: .accounts([2, 6])).accountIDs(among: accounts) == [2])
    }

    @Test("a scope emptied by removed accounts falls back to all; it never becomes empty because of it")
    func fallbackToAll() {
        #expect(AnalysisScope(accounts: .accounts([8, 9])).accountIDs(among: household) == [1, 2, 3, 4, 5])
        #expect(AnalysisScope(accounts: .accounts([8, 9])).problem == nil)
        #expect(AnalysisScope().accountIDs(among: []) == [])
    }

    @Test("a category with no enabled account shows no data and says so; it never falls back to other accounts")
    func emptyCategory() {
        // `analysis.empty-category` (docs/DECISIONS.md).
        let scope = AnalysisScope(accounts: .categories([.crowdlending]))
        #expect(scope.accountIDs(among: household) == [])
        #expect(scope.empty(among: household) == .noAccountInCategory)
        #expect(scope.problem == nil)
        #expect(AnalysisScope.Empty.noAccountInCategory.message == "No account in this category.")
        let resolved = scope.resolved(accounts: household, today: day("2026-12-10"))
        #expect(resolved.accounts == [])
        #expect(resolved.empty == .noAccountInCategory)
        // Transactions of the other accounts are not shown either.
        #expect(resolved.transactions([tx(1, 1, "2026-12-01")]) == [])

        // A category whose only accounts are disabled holds no enabled account.
        let disabledOnly = household + [account(6, type: "crowdlending", disabled: true)]
        #expect(scope.accountIDs(among: disabledOnly) == [])
        #expect(scope.empty(among: disabledOnly) == .noAccountInCategory)

        // A category that has accounts is not empty.
        let current = AnalysisScope(accounts: .categories([.current]))
        #expect(current.empty(among: household) == nil)
        #expect(AnalysisScope().empty(among: household) == nil)
        #expect(AnalysisScope(accounts: .accounts([8, 9])).empty(among: household) == nil)
    }

    @Test("no account selected is refused, and resolves to no account")
    func nothingSelected() {
        for selection in [AnalysisScope.Selection.accounts([]), .categories([])] {
            let scope = AnalysisScope(accounts: selection)
            #expect(scope.problem == .noAccount)
            #expect(scope.accountIDs(among: household) == [])
        }
        #expect(AnalysisScope().problem == nil)
    }

    @Test("switching one account off from all, then back on, comes back to all")
    func toggles() {
        var scope = AnalysisScope()
        scope.setAccount(3, included: false, among: household)
        #expect(scope.accounts == .accounts([1, 2, 4, 5]))
        scope.setAccount(3, included: true, among: household)
        #expect(scope.accounts == .all)

        var byCategory = AnalysisScope(accounts: .categories([.current]))
        byCategory.setAccount(4, included: true, among: household)
        #expect(byCategory.accounts == .accounts([1, 2, 4]))

        var last = AnalysisScope(accounts: .accounts([1]))
        last.setAccount(1, included: false, among: household)
        #expect(last.accounts == .accounts([]))
        #expect(last.problem == .noAccount)

        // An account that does not exist changes nothing.
        var unknown = AnalysisScope(accounts: .accounts([1]))
        unknown.setAccount(42, included: true, among: household)
        #expect(unknown.accounts == .accounts([1]))
    }

    @Test("accounts are offered grouped by bank, enabled ones only")
    func banks() {
        let accounts = [
            account(4, connection: 2, connector: "Bank B", name: "b"),
            account(2, name: "Zed"), account(1, name: "alpha"), account(7, disabled: true),
            account(8, connection: nil, connector: nil),
        ]
        let groups = AnalysisScope.banks(accounts)
        #expect(groups.map(\.idConnection) == [1, 2, nil])
        #expect(groups.map(\.connector) == ["Bank A", "Bank B", nil])
        #expect(groups.map { $0.accounts.map(\.id) } == [[1, 2], [4], [8]])
    }

    // MARK: Resolution

    @Test("the resolved scope is what the monthly balance takes")
    func feedsMonthlyBalance() {
        let scope = AnalysisScope(period: .lastMonths(3), accounts: .categories([.current]))
        let resolved = scope.resolved(accounts: household, today: today)
        #expect(resolved.accounts == [1, 2])
        #expect(resolved.from == month("2026-10"))
        #expect(resolved.through == month("2026-12"))

        let transactions = [
            tx(1, 1, "2026-11-05", -40), tx(2, 3, "2026-11-06", -500), tx(3, 2, "2026-09-30", -7),
            tx(4, 1, "2026-10-01", 100),
        ]
        let report = MonthlyBalance.report(
            transactions: transactions, accounts: resolved.accounts, from: resolved.from, through: resolved.through,
            today: today)
        #expect(report.months.map(\.month) == [month("2026-10"), month("2026-11"), month("2026-12")])
        #expect(report.months.map(\.spending) == [0, -40, 0])
        #expect(report.months.map(\.income) == [100, 0, 0])
    }

    @Test("filtering keeps the transactions of the scope's accounts inside its months")
    func filtersTransactions() {
        let resolved = AnalysisScope(period: .lastMonths(2), accounts: .accounts([1, 2]))
            .resolved(accounts: household, today: today)
        let transactions = [
            tx(1, 1, "2026-11-01"), tx(2, 2, "2026-12-09"), tx(3, 1, "2026-10-31"), tx(4, 3, "2026-11-15"),
            tx(5, nil, "2026-11-15"), tx(6, 1, nil), tx(7, 1, "15/11/2026"), tx(8, 2, "2027-01-01"),
            tx(9, 2, "2026-11-30"),
        ]
        #expect(resolved.transactions(transactions).map(\.id) == [1, 2, 9])
    }

    // MARK: Persistence

    @Test("a stored scope comes back as it was")
    func roundTrip() throws {
        let scopes = [
            AnalysisScope(),
            AnalysisScope(period: .currentMonth, accounts: .categories([.pea, .current])),
            AnalysisScope(period: .lastMonths(6), accounts: .accounts([3, 1])),
            AnalysisScope(period: .thisYear),
            AnalysisScope(period: .custom(from: month("2025-11"), through: month("2026-02"))),
        ]
        for scope in scopes {
            let data = try JSONEncoder().encode(scope)
            #expect(try JSONDecoder().decode(AnalysisScope.self, from: data) == scope)
        }
    }

    @Test("the stored form is the one published: version 1 is read by every later version")
    func storedForm() throws {
        let stored = """
            {"version": 1, "period": {"kind": "custom", "from": "2025-11", "through": "2026-02"},
             "accounts": {"kind": "categories", "categories": ["pea", "current"]}}
            """
        #expect(
            try decoded(stored)
                == AnalysisScope(
                    period: .custom(from: month("2025-11"), through: month("2026-02")),
                    accounts: .categories([.pea, .current])))
        #expect(
            try decoded(
                #"{"version":1,"period":{"kind":"lastMonths","count":6},"accounts":{"kind":"accounts","ids":[3,1]}}"#)
                == AnalysisScope(period: .lastMonths(6), accounts: .accounts([1, 3])))
        #expect(
            try decoded(#"{"version":1,"period":{"kind":"currentMonth"},"accounts":{"kind":"all"}}"#)
                == AnalysisScope(period: .currentMonth))
        #expect(try decoded(#"{"version":1,"period":{"kind":"thisYear"}}"#) == AnalysisScope(period: .thisYear))

        let written =
            try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(AnalysisScope(period: .lastMonths(3), accounts: .accounts([2]))))
            as? NSDictionary
        let expected: NSDictionary = [
            "version": 1, "period": ["kind": "lastMonths", "count": 3], "accounts": ["kind": "accounts", "ids": [2]],
        ]
        #expect(written == expected)
    }

    @Test("what a later version wrote, or a damaged part, falls back to the default for that part only")
    func tolerantDecoding() throws {
        let fallback = AnalysisScope()
        #expect(try decoded("{}") == fallback)
        // Unknown fields and a later version are read.
        #expect(
            try decoded(#"{"version":2,"period":{"kind":"thisYear","extra":1},"owner":"me"}"#)
                == AnalysisScope(period: .thisYear))
        // Unknown period kind: default period, accounts kept.
        #expect(
            try decoded(#"{"period":{"kind":"lastWeeks","count":2},"accounts":{"kind":"accounts","ids":[4]}}"#)
                == AnalysisScope(accounts: .accounts([4])))
        // Unknown account selection: all, period kept.
        #expect(
            try decoded(#"{"period":{"kind":"currentMonth"},"accounts":{"kind":"owners","owners":["me"]}}"#)
                == AnalysisScope(period: .currentMonth))
        // A category a later version added is dropped; none left: all.
        #expect(
            try decoded(#"{"accounts":{"kind":"categories","categories":["pea","crypto"]}}"#)
                == AnalysisScope(accounts: .categories([.pea])))
        #expect(try decoded(#"{"accounts":{"kind":"categories","categories":["crypto"]}}"#) == fallback)
        // Damaged values.
        for damaged in [
            #"{"period":{"kind":"custom","from":"2026-13","through":"2026-02"}}"#,
            #"{"period":{"kind":"custom","from":"2026-06","through":"2026-02"}}"#,
            #"{"period":{"kind":"custom","from":"2026-06"}}"#,
            #"{"period":{"kind":"lastMonths"}}"#,
            #"{"period":{"kind":"lastMonths","count":0}}"#,
            #"{"period":{"kind":"lastMonths","count":"six"}}"#,
            #"{"period":"thisYear","accounts":[1,2]}"#,
            #"{"accounts":{"kind":"accounts","ids":"1,2"}}"#,
            #"{"accounts":{"kind":"accounts"}}"#,
        ] {
            #expect(try decoded(damaged) == fallback, "\(damaged)")
        }
        // An explicit empty selection is not damage... but it is never stored (the sheet refuses it): all.
        #expect(try decoded(#"{"accounts":{"kind":"accounts","ids":[]}}"#) == fallback)
    }

    // MARK: The default of the Spending screen, with exceptions (#37)

    private func accountsOfTypes(_ rows: [(Int, String)]) -> [Account] {
        rows.map { id, type in
            // swift-format-ignore: NeverUseForceTry
            try! JSONDecoder().decode(
                Account.self, from: Data(#"{"id": \#(id), "type": "\#(type)", "disabled": false}"#.utf8))
        }
    }

    @Test("investments are the envelopes of the Investments group, whatever the Powens type")
    func investmentEnvelopes() {
        for type in Envelope.powensTypes.keys {
            #expect(
                Envelope(powensType: type).isInvestment == (AccountGroup(powensType: type) == .investments), "\(type)")
        }
        #expect(!Envelope.toClassify.isInvestment)
    }

    @Test("without investments: the default, also for an account that appears later; each exception stays")
    func withoutInvestments() {
        var scope = AnalysisScope(accounts: .withoutInvestments())
        let first = accountsOfTypes([(1, "checking"), (2, "livret_a"), (3, "pea"), (4, "strange")])
        #expect(scope.accountIDs(among: first) == [1, 2, 4])
        scope.setAccount(3, included: true, among: first)
        scope.setAccount(2, included: false, among: first)
        #expect(scope.accounts == .withoutInvestments(included: [3], excluded: [2]))
        let later = first + accountsOfTypes([(5, "checking"), (6, "lifeinsurance")])
        #expect(scope.accountIDs(among: later) == [1, 3, 4, 5])
        // back to what the default says: no exception is kept
        scope.setAccount(3, included: false, among: later)
        scope.setAccount(2, included: true, among: later)
        #expect(scope.accounts == .withoutInvestments())
        // the user's own classification decides, not the Powens type
        #expect(scope.accountIDs(among: first) { $0.id == 1 ? .pea : .current } == [2, 3, 4])
        // only investments: nothing, never a fall back to all
        #expect(scope.accountIDs(among: accountsOfTypes([(3, "pea")])).isEmpty && scope.problem == nil)
    }

    @Test("without investments: written and read back, a damaged list is empty")
    func withoutInvestmentsStored() throws {
        let scope = AnalysisScope(accounts: .withoutInvestments(included: [3], excluded: [2, 7]))
        #expect(try JSONDecoder().decode(AnalysisScope.self, from: JSONEncoder().encode(scope)) == scope)
        #expect(
            try decoded(#"{"accounts":{"kind":"withoutInvestments","included":"3","excluded":[2]}}"#)
                == AnalysisScope(accounts: .withoutInvestments(excluded: [2])))
    }
}
