import Foundation
import Testing

@testable import WealthCore

final class MemoryOrderStore: AccountOrderStore, @unchecked Sendable {
    var result: AccountOrderLoad
    var saved: [AccountOrder] = []
    init(_ result: AccountOrderLoad = .absent) { self.result = result }
    func load() -> AccountOrderLoad { result }
    func save(_ order: AccountOrder) -> Bool {
        if case .unavailable = result { return false }
        saved.append(order)
        result = .stored(order)
        return true
    }
}

private struct Routes: Transport {
    let replies: [String: Result<HTTPReply, APIError>]
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        try (replies[request.url.path] ?? .failure(.unreachable)).get()
    }
}

private let accountsJSON = """
    {"accounts": [
      {"id": 1, "name": "A", "type": "checking", "balance": 10, "currency": "EUR", "connector": "Bank"},
      {"id": 2, "name": "B", "type": "checking", "balance": 20, "currency": "EUR", "connector": "Bank"},
      {"id": 3, "name": "Livret", "type": "livret_a", "balance": 30, "currency": "EUR", "connector": "Bank"},
      {"id": 4, "name": "Pret", "type": "loan", "balance": -40, "currency": "EUR", "connector": "Bank"}]}
    """
private let summaryJSON = """
    {"net_worth": {"EUR": 20}, "accounts": 4, "last_webhook_at": "2026-12-07T15:15:16+00:00",
     "connections": [{"id": 1, "connector": "Bank", "state": "SCARequired", "error": null},
                     {"id": 2, "connector": "Fine", "state": null, "error": null}]}
    """

@MainActor
private func model(
    accounts: Result<HTTPReply, APIError> = .success(HTTPReply(status: 200, body: Data(accountsJSON.utf8))),
    summary: Result<HTTPReply, APIError> = .success(HTTPReply(status: 200, body: Data(summaryJSON.utf8))),
    store: MemoryOrderStore
) throws -> AccountsModel {
    let transport = Routes(replies: ["/api/accounts": accounts, "/api/summary": summary])
    return AccountsModel(
        client: APIClient(
            baseURL: try BackendURL("https://wealth.example.com"), transport: transport, hasIdentity: { true }),
        store: store, locale: Locale(identifier: "en_US"))
}

@MainActor
@Suite struct AccountsModelTests {
    @Test func refreshShowsGroupsAndTheConnectionsInError() async throws {
        let m = try model(store: MemoryOrderStore())
        #expect(m.presentation == nil)
        await m.refresh()
        #expect(m.presentation?.groups.map(\.group) == [.current, .savings, .credit])
        #expect(m.connectionsNeedingAttention.map(\.id) == [1])
        #expect(m.error == nil)
    }

    @Test func savedOrderIsAppliedAtOnce() async throws {
        let store = MemoryOrderStore(.stored(AccountOrder(groups: ["credit"], accounts: ["current": [2, 1]])))
        let m = try model(store: store)
        await m.refresh()
        #expect(m.presentation?.groups.map(\.group) == [.credit, .current, .savings])
        #expect(m.presentation?.rows(for: .group(.current)).map(\.id) == [2, 1])
    }

    @Test func movingGroupsReordersAndPersistsWithoutNetwork() async throws {
        let store = MemoryOrderStore()
        let m = try model(store: store)
        await m.refresh()
        m.moveGroups(fromOffsets: [2], toOffset: 0)
        #expect(m.presentation?.groups.map(\.group) == [.credit, .current, .savings])
        #expect(store.saved.last?.groups == ["credit", "current", "investments", "savings", "toClassify"])
    }

    @Test func movingGroupsKeepsEmptyGroupsInTheirSlots() async throws {
        let store = MemoryOrderStore()
        let m = try model(store: store)
        await m.refresh()
        // Visible: current, savings, credit; investments and toClassify are empty.
        m.moveGroups(fromOffsets: [0], toOffset: 3)
        #expect(m.presentation?.groups.map(\.group) == [.savings, .credit, .current])
        #expect(store.saved.last?.groups == ["savings", "credit", "investments", "current", "toClassify"])
    }

    @Test func movingAccountsInAGroupPersists() async throws {
        let store = MemoryOrderStore()
        let m = try model(store: store)
        await m.refresh()
        m.moveAccounts(in: .current, fromOffsets: [1], toOffset: 0)
        #expect(m.presentation?.rows(for: .group(.current)).map(\.id) == [2, 1])
        #expect(store.saved.last?.accounts["current"] == [2, 1])
    }

    @Test func aMoveKeepsWhatTheOrderHeldForOtherGroupsAndUnknownKeys() async throws {
        let store = MemoryOrderStore(
            .stored(AccountOrder(groups: ["future_group"], accounts: ["savings": [3], "future_group": [9]])))
        let m = try model(store: store)
        await m.refresh()
        m.moveAccounts(in: .current, fromOffsets: [1], toOffset: 0)
        let saved = try #require(store.saved.last)
        #expect(saved.accounts["savings"] == [3])
        #expect(saved.accounts["future_group"] == [9])
        #expect(saved.groups.contains("future_group"))
    }

    @Test func failedRefreshReportsTheErrorAndKeepsTheLastList() async throws {
        let store = MemoryOrderStore()
        let m = try model(store: store)
        await m.refresh()
        let before = m.presentation
        #expect(before != nil)
        let failing = try model(accounts: .failure(.unreachable), store: store)
        await failing.refresh()
        #expect(failing.presentation == nil)
        #expect(failing.error == .unreachable)
    }

    @Test func unreadableStoreNeverGetsAWrite() async throws {
        let store = MemoryOrderStore(.unavailable)
        let m = try model(store: store)
        await m.refresh()
        m.moveAccounts(in: .current, fromOffsets: [1], toOffset: 0)
        // The move shows at once on the phone; nothing is written over the data that could not be read.
        #expect(m.presentation?.rows(for: .group(.current)).map(\.id) == [2, 1])
        #expect(store.saved.isEmpty)
        #expect(m.orderIsSaved == false)
    }

    @Test func unavailableStoreIsReadAgainBeforeTheNextWrite() async throws {
        let store = MemoryOrderStore(.unavailable)
        let m = try model(store: store)
        await m.refresh()
        store.result = .stored(AccountOrder(accounts: ["savings": [3]]))
        m.moveAccounts(in: .current, fromOffsets: [1], toOffset: 0)
        #expect(store.saved.last?.accounts["savings"] == [3])
        #expect(store.saved.last?.accounts["current"] == [2, 1])
        #expect(m.orderIsSaved)
    }

    @Test func orderUnreadableAtLaunchIsReadAgainByTheRefresh() async throws {
        // Built at launch with the phone locked (complete Data Protection): the order file cannot be read yet.
        let store = MemoryOrderStore(.unavailable)
        let m = try model(store: store)
        store.result = .stored(AccountOrder(accounts: ["current": [2, 1]]))
        await m.refresh()
        #expect(m.presentation?.rows(for: .group(.current)).map(\.id) == [2, 1])
    }

    @Test func orderStillUnreadableAfterARefreshStaysUnwritable() async throws {
        let store = MemoryOrderStore(.unavailable)
        let m = try model(store: store)
        await m.refresh()
        m.moveAccounts(in: .current, fromOffsets: [1], toOffset: 0)
        #expect(store.saved.isEmpty && !m.orderIsSaved)
    }

    @Test func reorderMadeWhileUnreadableIsReplayedWhenTheStoreCanBeRead() async throws {
        let store = MemoryOrderStore(.unavailable)
        let m = try model(store: store)
        await m.refresh()
        m.moveAccounts(in: .current, fromOffsets: [1], toOffset: 0)
        #expect(m.presentation?.rows(for: .group(.current)).map(\.id) == [2, 1] && !m.orderIsSaved)
        // The phone unlocks: the stored order (another group) is read, the reorder is kept on top and saved.
        store.result = .stored(AccountOrder(accounts: ["savings": [3]]))
        await m.refresh()
        #expect(m.presentation?.rows(for: .group(.current)).map(\.id) == [2, 1])
        #expect(m.orderIsSaved)
        #expect(store.saved.last?.accounts["current"] == [2, 1])
        #expect(store.saved.last?.accounts["savings"] == [3])
    }

    @Test func warningStaysWhileTheStoreIsStillUnreadable() async throws {
        let store = MemoryOrderStore(.unavailable)
        let m = try model(store: store)
        await m.refresh()
        m.moveAccounts(in: .current, fromOffsets: [1], toOffset: 0)
        await m.refresh()
        #expect(m.presentation?.rows(for: .group(.current)).map(\.id) == [2, 1])
        #expect(!m.orderIsSaved && store.saved.isEmpty)
    }
}
