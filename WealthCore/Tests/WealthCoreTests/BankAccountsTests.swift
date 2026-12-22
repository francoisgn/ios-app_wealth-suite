import Foundation
import Testing

@testable import WealthCore

private let en = Locale(identifier: "en_US")

/// Two banks (connections 7 and 8) in the shape of `GET /api/accounts`, values invented.
private func twoBanks() throws -> [Account] {
    [
        try makeAccount(1, "Zeta", type: "checking", balance: "10", connection: 7),
        try makeAccount(2, "Alpha", type: "checking", balance: "20", connection: 8),
        try makeAccount(3, "Livret", type: "livret_a", balance: "30", connection: 7),
        try makeAccount(4, "Beta", type: "checking", balance: "40", connection: 7),
        try makeAccount(5, "Orphan", type: "checking", balance: "50", connection: nil),
    ]
}

private func ids(_ presentation: AccountsPresentation?) -> [Int] {
    presentation?.rows(for: .all).map(\.id) ?? []
}

@Suite struct BankAccountsPresentationTests {
    @Test func theFilterKeepsOnlyTheAccountsOfTheConnection() throws {
        let bank7 = AccountsPresentation(accounts: try twoBanks(), order: AccountOrder(), locale: en, connection: 7)
        #expect(Set(ids(bank7)) == [1, 3, 4])
        let bank8 = AccountsPresentation(accounts: try twoBanks(), order: AccountOrder(), locale: en, connection: 8)
        #expect(ids(bank8) == [2])
    }

    @Test func anAccountWithNoConnectionBelongsToNoBank() throws {
        let other = AccountsPresentation(accounts: try twoBanks(), order: AccountOrder(), locale: en, connection: 99)
        #expect(ids(other).isEmpty)
    }

    @Test func noFilterKeepsEveryAccountAsBefore() throws {
        let all = AccountsPresentation(accounts: try twoBanks(), order: AccountOrder(), locale: en)
        #expect(Set(ids(all)) == [1, 2, 3, 4, 5])
    }

    @Test func theOrderIsTheAccountsScreensOrder() throws {
        let order = AccountOrder(groups: ["savings"], accounts: ["current": [4, 1]])
        let accounts = try twoBanks()
        let all = AccountsPresentation(accounts: accounts, order: order, locale: en)
        let bank = AccountsPresentation(accounts: accounts, order: order, locale: en, connection: 7)
        // Savings first, then the user's order inside Current: the Accounts screen's order, restricted to the bank.
        #expect(ids(bank) == [3, 4, 1])
        #expect(ids(bank) == ids(all).filter { [1, 3, 4].contains($0) })
        #expect(bank.groups.map(\.group) == [.savings, .current])
    }

    @Test func theDefaultOrderIsByNameThenId() throws {
        let bank = AccountsPresentation(accounts: try twoBanks(), order: AccountOrder(), locale: en, connection: 7)
        #expect(bank.rows(for: .group(.current)).map(\.name) == ["Beta", "Zeta"])
    }

    @Test func aDisabledAccountOfTheBankIsListedGreyedAndNotCounted() throws {
        let accounts = [
            try makeAccount(1, "Open", type: "checking", balance: "10", connection: 7),
            try makeAccount(2, "Closed", type: "checking", balance: "99", disabled: true, connection: 7),
        ]
        let bank = AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en, connection: 7)
        #expect(ids(bank) == [2, 1])
        #expect(bank.rows(for: .all).map(\.isGreyed) == [true, false])
        #expect(bank.totals.map(\.amount) == [10])
    }

    @Test func aHiddenAccountOfTheBankIsListedGreyedAndCounted() throws {
        let accounts = [
            try makeAccount(1, "Shown", type: "checking", balance: "10", connection: 7, display: true),
            try makeAccount(2, "Hidden", type: "checking", balance: "5", connection: 7, display: false),
            try makeAccount(3, "Unknown flag", type: "checking", balance: "1", connection: 7, display: nil),
        ]
        let bank = AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en, connection: 7)
        #expect(
            Dictionary(uniqueKeysWithValues: bank.rows(for: .all).map { ($0.id, $0.isGreyed) }) == [
                1: false, 2: true, 3: false,
            ])
        #expect(bank.totals.map(\.amount) == [16])
    }

    @Test func theAccountsScreenGreysAHiddenAccountToo() throws {
        let accounts = [try makeAccount(1, "Hidden", type: "checking", balance: "5", connection: 7, display: false)]
        let all = AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en)
        #expect(all.rows(for: .all).map(\.isGreyed) == [true])
    }

    @Test func theAccountsScreenStillLeavesDisabledAccountsOut() throws {
        let accounts = [try makeAccount(1, "Closed", type: "checking", balance: "5", disabled: true, connection: 7)]
        #expect(ids(AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en)).isEmpty)
    }

    @Test func displayIsDecodedAndOptional() throws {
        #expect(try makeAccount(1, "A", type: nil, balance: nil, display: false).display == false)
        #expect(try makeAccount(1, "A", type: nil, balance: nil, display: true).display == true)
        #expect(try makeAccount(1, "A", type: nil, balance: nil).display == nil)
        let bare = try JSONDecoder().decode(Account.self, from: Data(#"{"id": 1}"#.utf8))
        #expect(bare.display == nil)
    }
}

private func summary() throws -> Summary {
    try Summary.decode(
        Data(#"{"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": []}"#.utf8))
}

@MainActor
private func loaded(_ accounts: [Account]) throws -> AccountsModel {
    let model = AccountsModel(
        client: APIClient(
            baseURL: try BackendURL("https://wealth.example.com"), transport: Unreachable(), hasIdentity: { true }),
        store: MemoryOrderStore(), locale: en)
    model.apply(.success(accounts), summary: try summary())
    return model
}

private struct Unreachable: Transport {
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply { throw .unreachable }
}

private let firstSync = Connection(id: 9, connector: "New", state: nil, error: nil, lastUpdate: nil, syncing: true)
    .syncStatus
private let refresh = Connection(
    id: 9, connector: "New", state: nil, error: nil, lastUpdate: "2026-12-12", syncing: true
)
.syncStatus

@MainActor
@Suite struct BankAccountsModelTests {
    @Test func theBankScreenListsOnlyItsAccounts() throws {
        let model = try loaded(try twoBanks())
        let screen = model.bankAccounts(connectionID: 7, syncStatus: nil)
        #expect(Set(ids(screen.presentation)) == [1, 3, 4])
        #expect(screen.emptyText == nil)
    }

    @Test func aBankInItsFirstSyncWithNoAccountSaysSo() throws {
        let model = try loaded(try twoBanks())
        let screen = model.bankAccounts(connectionID: 9, syncStatus: firstSync)
        #expect(ids(screen.presentation).isEmpty)
        #expect(screen.emptyText == "First sync running: accounts appear when it ends.")
    }

    @Test func aBankWithNoAccountAndNoSyncSaysItHasNone() throws {
        let model = try loaded(try twoBanks())
        let screen = model.bankAccounts(connectionID: 9, syncStatus: nil)
        #expect(screen.emptyText == "No account for this bank.")
        #expect(model.bankAccounts(connectionID: 9, syncStatus: refresh).emptyText == "No account for this bank.")
    }

    @Test func aSyncingBankThatHasAccountsListsThemWithoutTheFirstSyncText() throws {
        let model = try loaded(try twoBanks())
        let screen = model.bankAccounts(connectionID: 7, syncStatus: firstSync)
        #expect(ids(screen.presentation).count == 3)
        #expect(screen.emptyText == nil)
    }

    @Test func nothingIsSaidBeforeTheAccountsLoaded() throws {
        let model = AccountsModel(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"), transport: Unreachable(), hasIdentity: { true }),
            store: MemoryOrderStore(), locale: en)
        let screen = model.bankAccounts(connectionID: 7, syncStatus: firstSync)
        #expect(screen.presentation == nil)
        #expect(screen.emptyText == nil)
    }

    @Test func aFailedReloadKeepsTheBanksLastAccountsAndReportsTheError() throws {
        let model = try loaded(try twoBanks())
        let before = model.bankAccounts(connectionID: 7, syncStatus: nil)
        model.apply(.failure(.unreachable), summary: try summary())
        let after = model.bankAccounts(connectionID: 7, syncStatus: nil)
        #expect(before.presentation != nil)
        #expect(after == before)
        #expect(model.error == .unreachable)
        #expect(model.bannerText(at: Date())?.hasPrefix(APIError.unreachable.userMessage) == true)
    }

    @Test func theBankScreenFollowsTheUsersOrder() async throws {
        let store = MemoryOrderStore(.stored(AccountOrder(accounts: ["current": [4, 1]])))
        let model = AccountsModel(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"), transport: Unreachable(), hasIdentity: { true }),
            store: store, locale: en)
        model.apply(.success(try twoBanks()), summary: try summary())
        #expect(ids(model.bankAccounts(connectionID: 7, syncStatus: nil).presentation) == [4, 1, 3])
    }
}

@Suite struct BankAccountsGroupTotalsTests {
    @Test func aDisabledAccountIsNotInTheGroupTotalOfTheBankScreen() throws {
        let accounts = [
            try makeAccount(1, "Open", type: "checking", balance: "10", connection: 7),
            try makeAccount(2, "Closed", type: "checking", balance: "99", disabled: true, connection: 7),
        ]
        let bank = AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en, connection: 7)
        #expect(bank.groups.first?.totals.map(\.amount) == [10])
        #expect(bank.groups.first?.rows.count == 2)
    }

    @Test func aHiddenAccountIsInTheGroupTotal() throws {
        let accounts = [
            try makeAccount(1, "Open", type: "checking", balance: "10", connection: 7),
            try makeAccount(2, "Hidden", type: "checking", balance: "5", connection: 7, display: false),
        ]
        let bank = AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en, connection: 7)
        #expect(bank.groups.first?.totals.map(\.amount) == [15])
    }

    @Test func aGroupOfOnlyDisabledAccountsTotalsNothing() throws {
        let accounts = [try makeAccount(2, "Closed", type: "checking", balance: "99", disabled: true, connection: 7)]
        let bank = AccountsPresentation(accounts: accounts, order: AccountOrder(), locale: en, connection: 7)
        #expect(bank.groups.first?.totals.isEmpty == true)
        #expect(bank.totals.isEmpty)
    }
}

/// Transport whose summary says whether the connection syncs; counts the accounts requests.
private final class SyncTransport: Transport, @unchecked Sendable {
    @Guarded var syncing = true
    @Guarded private(set) var accountsCalls = 0
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        switch request.url.path {
        case "/api/summary":
            let body = """
                {"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": [
                  {"id": 7, "connector": "Bank", "state": null, "last_update": null, "syncing": \(syncing)}]}
                """
            return HTTPReply(status: 200, body: Data(body.utf8))
        case "/api/accounts":
            accountsCalls += 1
            let body = #"{"accounts": [{"id": 1, "id_connection": 7, "name": "A", "type": "checking", "balance": 1}]}"#
            return HTTPReply(status: 200, body: Data(body.utf8))
        default: return HTTPReply(status: 404, body: Data())
        }
    }
}

private final class PauseCounter: @unchecked Sendable {
    var count = 0
}

@MainActor
@Suite struct BankAccountsModelWatchTests {
    /// `onPause` runs at each poll wait: where a test makes the backend finish its sync.
    private func make(
        _ t: SyncTransport, maxPolls: Int = 5, counter: PauseCounter = PauseCounter(),
        onPause: @escaping @Sendable () -> Void = {}
    ) throws -> (BankAccountsModel, AccountsModel, BankConnectionsModel) {
        let client = APIClient(
            baseURL: try BackendURL("https://wealth.example.com"), transport: t, hasIdentity: { true })
        let accounts = AccountsModel(client: client, store: MemoryOrderStore(), locale: en)
        let banks = BankConnectionsModel(
            client: client, pollInterval: .seconds(4), maxPolls: maxPolls,
            pause: { _ in
                counter.count += 1
                onPause()
            })
        return (BankAccountsModel(connectionID: 7, accounts: accounts, banks: banks), accounts, banks)
    }

    @Test func theAccountsReloadWhenTheConnectionStopsSyncing() async throws {
        let t = SyncTransport()
        let (model, accounts, banks) = try make(t, onPause: { t.syncing = false })
        await banks.load()
        #expect(banks.connections.first?.syncing == true)
        model.appear()
        await banks.finishPolling()
        await model.finishReload()
        // One load on appear, one when the sync ended.
        #expect(t.accountsCalls == 2)
        #expect(accounts.bankAccounts(connectionID: 7, syncStatus: nil).presentation?.rows(for: .all).map(\.id) == [1])
        model.disappear()
    }

    @Test func aConnectionThatWasNotSyncingDoesNotReloadAgain() async throws {
        let t = SyncTransport()
        t.syncing = false
        let (model, _, banks) = try make(t)
        await banks.load()
        model.appear()
        await banks.finishPolling()
        await model.finishReload()
        #expect(t.accountsCalls == 1)
        model.disappear()
    }

    @Test func aSyncThatNeverEndsPollsOnlyUpToTheBoundAndReloadsOnce() async throws {
        let t = SyncTransport()
        let counter = PauseCounter()
        let (model, _, banks) = try make(t, maxPolls: 3, counter: counter)
        await banks.load()
        model.appear()
        await banks.finishPolling()
        await model.finishReload()
        #expect(counter.count == 3)
        #expect(t.accountsCalls == 1)
        model.disappear()
    }

    @Test func afterDisappearingAnEndedSyncReloadsNothing() async throws {
        let t = SyncTransport()
        let (model, _, banks) = try make(t)
        await banks.load()
        model.appear()
        model.disappear()
        await model.finishReload()
        let before = t.accountsCalls
        t.syncing = false
        await banks.load()
        await model.finishReload()
        #expect(t.accountsCalls == before)
    }
}
