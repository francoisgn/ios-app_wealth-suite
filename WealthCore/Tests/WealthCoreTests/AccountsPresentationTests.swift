import Foundation
import Testing

@testable import WealthCore

/// Accounts built from the backend's JSON shape (`GET /api/accounts`), values invented.
func makeAccount(
    _ id: Int, _ name: String?, type: String?, balance: String?, currency: String? = "EUR",
    bank: String? = "Banque Exemple", disabled: Bool = false, connection: Int? = nil, display: Bool? = nil
) throws -> Account {
    func json(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
    let text = """
        {"id": \(id), "name": \(json(name)), "type": \(json(type)), "balance": \(balance ?? "null"),
         "currency": \(json(currency)), "connector": \(json(bank)), "disabled": \(disabled),
         "id_connection": \(connection.map(String.init) ?? "null"), "display": \(display.map(String.init) ?? "null")}
        """
    return try JSONDecoder().decode(Account.self, from: Data(text.utf8))
}

private let en = Locale(identifier: "en_US")

@Suite struct AccountGroupTests {
    @Test func powensTypesFallInTheirGroup() {
        #expect(AccountGroup(powensType: "checking") == .current)
        #expect(AccountGroup(powensType: "card") == .current)
        #expect(AccountGroup(powensType: "livret_a") == .savings)
        #expect(AccountGroup(powensType: "ldds") == .savings)
        #expect(AccountGroup(powensType: "pea") == .investments)
        #expect(AccountGroup(powensType: "lifeinsurance") == .investments)
        #expect(AccountGroup(powensType: "pee") == .investments)
        #expect(AccountGroup(powensType: "loan") == .credit)
        #expect(AccountGroup(powensType: "revolvingcredit") == .credit)
    }

    @Test func unknownMissingOrEmptyTypeIsToClassify() {
        #expect(AccountGroup(powensType: "some_new_type") == .toClassify)
        #expect(AccountGroup(powensType: "joint") == .toClassify)
        #expect(AccountGroup(powensType: "") == .toClassify)
        #expect(AccountGroup(powensType: nil) == .toClassify)
    }

    @Test func typeIsReadWithoutCaseOrSpaces() {
        #expect(AccountGroup(powensType: " Livret_A ") == .savings)
    }

    @Test func defaultOrderIsCurrentSavingsInvestmentsCreditOther() {
        #expect(AccountGroup.allCases == [.current, .savings, .investments, .credit, .toClassify])
    }
}

@Suite struct AccountsPresentationTests {
    private func household() throws -> [Account] {
        [
            try makeAccount(1, "Compte courant", type: "checking", balance: "1500.50"),
            try makeAccount(2, "Livret A", type: "livret_a", balance: "10000"),
            try makeAccount(3, "PEA", type: "pea", balance: "25000.25"),
            try makeAccount(4, "Pret", type: "loan", balance: "-18000"),
            try makeAccount(5, "Mystere", type: "weird", balance: "10"),
            try makeAccount(6, "Compte pro", type: "checking", balance: "-20.5"),
        ]
    }

    @Test func groupsFollowTheDefaultOrderAndEmptyOnesAreLeftOut() throws {
        let list = AccountsPresentation(accounts: Array(try household().prefix(4)), order: AccountOrder(), locale: en)
        #expect(list.groups.map(\.group) == [.current, .savings, .investments, .credit])
        let none = AccountsPresentation(accounts: [], order: AccountOrder(), locale: en)
        #expect(none.groups.isEmpty)
        #expect(none.totals.isEmpty)
        #expect(none.tabs == [.all])
    }

    @Test func tabsAreAllThenEveryNonEmptyGroup() throws {
        let list = AccountsPresentation(accounts: try household(), order: AccountOrder(), locale: en)
        #expect(
            list.tabs == [
                .all, .group(.current), .group(.savings), .group(.investments), .group(.credit), .group(.toClassify),
            ])
    }

    @Test func unknownTypeIsShownInToClassifyNeverHidden() throws {
        let list = AccountsPresentation(accounts: try household(), order: AccountOrder(), locale: en)
        #expect(list.groups.last?.group == .toClassify)
        #expect(list.groups.last?.rows.map(\.id) == [5])
    }

    @Test func totalsPerGroupAndOverall() throws {
        let list = AccountsPresentation(accounts: try household(), order: AccountOrder(), locale: en)
        let current = try #require(list.groups.first { $0.group == .current })
        #expect(current.totals.map(\.amount) == [Decimal(string: "1480")!])
        #expect(current.totals.map(\.amountText) == ["€1,480.00"])
        #expect(list.totals.map(\.amount) == [Decimal(string: "18490.25")!])
    }

    @Test func totalsStaySeparatePerCurrencyAndUnknownCurrencyComesLast() throws {
        let accounts = [
            try makeAccount(1, "EUR 1", type: "checking", balance: "100"),
            try makeAccount(2, "USD 1", type: "checking", balance: "50", currency: "USD"),
            try makeAccount(3, "No currency", type: "checking", balance: "7", currency: nil),
            try makeAccount(4, "EUR 2", type: "checking", balance: "1"),
        ]
        let list = AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en)
        #expect(list.totals.map(\.currency) == ["EUR", "USD", "?"])
        #expect(list.totals.map(\.amount) == [101, 50, 7])
        #expect(list.groups[0].totals == list.totals)
    }

    @Test func rowCarriesNameBankBalanceAndNegativeFlag() throws {
        let list = AccountsPresentation(accounts: try household(), order: AccountOrder(), locale: en)
        let credit = try #require(list.groups.first { $0.group == .credit }?.rows.first)
        #expect(credit.name == "Pret")
        #expect(credit.bank == "Banque Exemple")
        #expect(credit.isNegative)
        #expect(credit.amountText == "-€18,000.00")
        let positive = try #require(list.groups.first { $0.group == .savings }?.rows.first)
        #expect(!positive.isNegative)
    }

    @Test func accountWithoutBalanceOrNameStillShowsAndAddsNothing() throws {
        let accounts = [
            try makeAccount(9, nil, type: "checking", balance: nil, bank: nil),
            try makeAccount(1, "Compte", type: "checking", balance: "5"),
        ]
        let list = AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en)
        let row = try #require(list.groups[0].rows.first { $0.id == 9 })
        #expect(row.name == "Account 9")
        #expect(row.amountText == nil)
        #expect(!row.isNegative)
        #expect(row.bank == nil)
        #expect(list.totals.map(\.amount) == [5])
    }

    @Test func disabledAccountsAreLeftOut() throws {
        let accounts = [
            try makeAccount(1, "A", type: "checking", balance: "5"),
            try makeAccount(2, "B", type: "checking", balance: "7", disabled: true),
        ]
        let list = AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en)
        #expect(list.groups[0].rows.map(\.id) == [1])
        #expect(list.totals.map(\.amount) == [5])
    }

    @Test func defaultOrderInsideAGroupIsByNameThenId() throws {
        let accounts = [
            try makeAccount(3, "Zeta", type: "checking", balance: "1"),
            try makeAccount(2, "alpha", type: "checking", balance: "1"),
            try makeAccount(1, "alpha", type: "checking", balance: "1"),
        ]
        let list = AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en)
        #expect(list.groups[0].rows.map(\.id) == [1, 2, 3])
    }

    // MARK: custom order

    @Test func savedGroupOrderWinsAndMissingGroupsFollowInDefaultOrder() throws {
        let order = AccountOrder(groups: ["credit", "investments"])
        let list = AccountsPresentation(accounts: try household(), order: order, locale: en)
        #expect(list.groups.map(\.group) == [.credit, .investments, .current, .savings, .toClassify])
    }

    @Test func savedGroupOrderIgnoresUnknownAndRepeatedEntries() throws {
        let order = AccountOrder(groups: ["future_group", "savings", "savings"])
        let list = AccountsPresentation(accounts: try household(), order: order, locale: en)
        #expect(list.groups.map(\.group) == [.savings, .current, .investments, .credit, .toClassify])
    }

    @Test func savedAccountOrderWinsInsideTheGroup() throws {
        let accounts = [
            try makeAccount(1, "A", type: "checking", balance: "1"),
            try makeAccount(2, "B", type: "checking", balance: "1"),
            try makeAccount(3, "C", type: "checking", balance: "1"),
        ]
        let order = AccountOrder(accounts: ["current": [3, 1, 2]])
        let list = AccountsPresentation(accounts: accounts, order: order, locale: en)
        #expect(list.groups[0].rows.map(\.id) == [3, 1, 2])
    }

    @Test func accountThatDisappearedLeavesTheRestInPlace() throws {
        let accounts = [
            try makeAccount(1, "A", type: "checking", balance: "1"),
            try makeAccount(3, "C", type: "checking", balance: "1"),
        ]
        let order = AccountOrder(accounts: ["current": [3, 2, 1]])
        let list = AccountsPresentation(accounts: accounts, order: order, locale: en)
        #expect(list.groups[0].rows.map(\.id) == [3, 1])
    }

    @Test func newAccountGoesAfterTheOrderedOnesInDefaultOrder() throws {
        let accounts = [
            try makeAccount(1, "A", type: "checking", balance: "1"),
            try makeAccount(2, "B", type: "checking", balance: "1"),
            try makeAccount(7, "Y", type: "checking", balance: "1"),
            try makeAccount(8, "X", type: "checking", balance: "1"),
        ]
        let order = AccountOrder(accounts: ["current": [2, 1]])
        let list = AccountsPresentation(accounts: accounts, order: order, locale: en)
        #expect(list.groups[0].rows.map(\.id) == [2, 1, 8, 7])
    }

    @Test func accountWhoseTypeChangedUsesTheOrderOfItsNewGroup() throws {
        let accounts = [
            try makeAccount(1, "A", type: "livret_a", balance: "1"),
            try makeAccount(2, "B", type: "livret_a", balance: "1"),
        ]
        // 1 used to be a current account: that entry is ignored, group "savings" has its own.
        let order = AccountOrder(accounts: ["current": [1], "savings": [2, 1]])
        let list = AccountsPresentation(accounts: accounts, order: order, locale: en)
        #expect(list.groups[0].rows.map(\.id) == [2, 1])
    }

    @Test func allTabOrderIsGroupsThenAccountsOfEach() throws {
        let order = AccountOrder(groups: ["savings"])
        let list = AccountsPresentation(accounts: try household(), order: order, locale: en)
        #expect(list.rows(for: .all).map(\.id) == [2, 1, 6, 3, 4, 5])
        #expect(list.rows(for: .group(.current)).map(\.id) == [1, 6])
        #expect(list.rows(for: .group(.credit)).map(\.id) == [4])
    }
}
