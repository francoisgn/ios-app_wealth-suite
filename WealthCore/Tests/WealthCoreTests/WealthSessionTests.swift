import Foundation
import Testing

@testable import WealthCore

/// A backend whose accounts (and reachability) change between two answers.
private final class ChangingBackend: Transport, @unchecked Sendable {
    @Guarded var accounts: [Int] = [1, 2, 3]
    @Guarded var down = false
    @Guarded var summaryDown = false
    @Guarded var accountsDown = false
    @Guarded var accountsCalls = 0
    @Guarded var feedCalls = 0
    /// When set, the next `/api/accounts` answer (computed now) is delivered only after `release()`.
    @Guarded var holdNext = false
    @Guarded private var held: CheckedContinuation<Void, Never>?
    var isHolding: Bool { held != nil }
    func release() {
        held?.resume()
        held = nil
    }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        if down { throw .unreachable }
        if summaryDown, request.url.path == "/api/summary" { throw .unreachable }
        switch request.url.path {
        case "/api/transactions/feed":
            feedCalls += 1
            return HTTPReply(status: 200, body: Data(#"{"rows": [], "next": 0, "more": false, "latest": 0}"#.utf8))
        case "/api/accounts":
            if accountsDown { throw .unreachable }
            accountsCalls += 1
            let rows = accounts.map {
                #"{"id": \#($0), "name": "A\#($0)", "type": "checking", "balance": 10, "currency": "EUR", "connector": "Bank"}"#
            }
            let reply = HTTPReply(status: 200, body: Data(#"{"accounts": [\#(rows.joined(separator: ","))]}"#.utf8))
            if holdNext {
                holdNext = false
                await withCheckedContinuation { held = $0 }
            }
            return reply
        case "/api/summary":
            return HTTPReply(
                status: 200,
                body: Data(
                    #"{"net_worth": {"EUR": 10}, "accounts": \#(accounts.count), "last_webhook_at": null, "connections": []}"#
                        .utf8))
        default: throw .unreachable
        }
    }
}

private final class Clock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
@Suite struct WealthSessionTests {
    private func session(_ backend: ChangingBackend, clock: Clock = Clock()) throws -> WealthSession {
        WealthSession(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"), transport: backend, hasIdentity: { true }),
            orderStore: MemoryOrderStore(), editQueueStore: InMemoryEditQueueStore(),
            classificationStore: InMemoryClassificationStore(),
            historyStore: InMemoryBalanceHistoryStore(), spendingScopeStore: InMemoryAnalysisScopeStore(),
            locale: Locale(identifier: "en_US"), now: { clock.date })
    }

    private func ids(_ session: WealthSession) -> [Int] {
        session.accounts.presentation?.groups.flatMap(\.rows).map(\.id).sorted() ?? []
    }

    /// #134: the account screens read the transactions the session keeps, from the store it was given.
    @Test func transactionsComeFromTheGivenStore() throws {
        let kept = TransactionMirror(
            cursor: 1, transactions: [BankTransaction(id: 9, idAccount: 3, date: nil, value: -1, wording: "W")])
        let store = InMemoryTransactionMirrorStore(kept)
        let session = WealthSession(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"), transport: ChangingBackend(),
                hasIdentity: { true }),
            orderStore: MemoryOrderStore(), transactionStore: store, editQueueStore: InMemoryEditQueueStore(),
            classificationStore: InMemoryClassificationStore(), historyStore: InMemoryBalanceHistoryStore(),
            spendingScopeStore: InMemoryAnalysisScopeStore(),
            locale: Locale(identifier: "en_US"))
        #expect(session.transactions.transactions(account: 3).map(\.id) == [9])
        #expect(InMemoryTransactionMirrorStore().load() == nil)
    }

    /// #134: every successful summary refresh (appear, pull, Refresh banks, polling) also pulls the transactions.
    @Test func summaryRefreshAlsoPullsTheTransactions() async throws {
        let backend = ChangingBackend()
        let session = try session(backend)
        await session.summary.refresh()
        for _ in 0..<200 where backend.feedCalls == 0 { await Task.yield() }
        #expect(backend.feedCalls == 1)
        #expect(session.transactions.hasSynced || session.transactions.isLoading)
    }

    /// #111: the user's own data comes from the stores the session was given, and every successful summary refresh
    /// sends the queued edits, then reads it again.
    @Test func summaryRefreshAlsoSyncsTheUserData() async throws {
        let transport = UserDataTransport()
        let queue = ScriptedEditQueueStore(EditQueue(pending: [loanTypeEdit("e1", "other")]))
        let store = ScriptedUserDataStore()
        let session = WealthSession(
            client: transport.client(), orderStore: MemoryOrderStore(), userDataStore: store, editQueueStore: queue,
            classificationStore: InMemoryClassificationStore(), historyStore: InMemoryBalanceHistoryStore(),
            spendingScopeStore: InMemoryAnalysisScopeStore(),
            locale: Locale(identifier: "en_US"))
        #expect(session.userData.pendingCount == 1)
        await session.summary.refresh()
        #expect(await eventually { session.userData.lastSyncedAt != nil })
        #expect(session.userData.pendingCount == 0 && queue.stored?.pending.isEmpty == true)
        #expect(store.stored?.rows.count == 1)
    }

    /// #117: the summary refresh is the only thing the operator did; Accounts must follow.
    @Test func summaryRefreshAlsoReloadsTheAccounts() async throws {
        let backend = ChangingBackend()
        let session = try session(backend)
        await session.summary.refresh()
        #expect(ids(session) == [1, 2, 3])
        backend.accounts = [2, 3, 4, 5]
        await session.summary.refresh()
        #expect(ids(session) == [2, 3, 4, 5])
    }

    @Test func failedReloadKeepsTheListAndSaysHowOldItIs() async throws {
        let backend = ChangingBackend()
        let clock = Clock()
        let session = try session(backend, clock: clock)
        await session.accounts.refresh()
        #expect(session.accounts.staleNotice(at: clock.date) == nil)
        backend.down = true
        clock.date.addTimeInterval(7_200)
        await session.accounts.refresh()
        #expect(ids(session) == [1, 2, 3])
        #expect(
            session.accounts.staleNotice(at: clock.date)
                == "Accounts could not be refreshed: last updated 2\u{A0}h ago.")
    }

    /// Review of #118, finding 1: the accounts came fresh, only the connections call failed.
    @Test func aFreshListIsNotStaleWhenOnlyTheConnectionsCallFails() async throws {
        let backend = ChangingBackend()
        let clock = Clock()
        let session = try session(backend, clock: clock)
        backend.summaryDown = true
        await session.accounts.refresh()
        #expect(ids(session) == [1, 2, 3])
        #expect(session.accounts.staleNotice(at: clock.date) == nil)
    }

    /// Finding 2: Accounts shows the rows the summary fetched, with no second fetch of its own.
    @Test func summaryRefreshHandsItsAccountsOverInsteadOfFetchingAgain() async throws {
        let backend = ChangingBackend()
        let session = try session(backend)
        await session.summary.refresh()
        #expect(backend.accountsCalls == 1)
        #expect(ids(session) == [1, 2, 3])
    }

    /// Finding 2: an older answer arriving last never overwrites a newer one.
    @Test func anOlderReloadNeverOverwritesANewerList() async throws {
        let backend = ChangingBackend()
        let session = try session(backend)
        backend.holdNext = true
        let slow = Task { await session.accounts.refresh() }
        while !backend.isHolding { await Task.yield() }
        backend.accounts = [7]
        await session.summary.refresh()
        #expect(ids(session) == [7])
        #expect(session.accounts.isLoading)
        backend.release()
        await slow.value
        #expect(ids(session) == [7])
        #expect(!session.accounts.isLoading)
    }

    /// Review of #156: the accounts of a refresh that a newer one replaced are not kept for the next redraw either.
    @Test func aReplacedRefreshLeavesNoAccountsBehind() async throws {
        let backend = ChangingBackend()
        let session = try session(backend)
        backend.holdNext = true
        let slow = Task { await session.summary.refresh() }
        while !backend.isHolding { await Task.yield() }
        backend.accounts = [7]
        await session.summary.refresh()
        #expect(session.summary.presentation?.accounts == 1)
        backend.release()
        await slow.value
        session.userData.setCreditType(.other, account: 7)  // redraws the tile with the accounts held
        #expect(session.summary.presentation?.accounts == 1)
        await session.userData.finishSync()
    }

    /// Review of #118, round 2, finding 5: the summary's failed accounts call must not cancel a reload in flight.
    @Test func aFailureHandedOverDoesNotDropAReloadInFlight() async throws {
        let backend = ChangingBackend()
        let clock = Clock()
        let session = try session(backend, clock: clock)
        await session.accounts.refresh()
        backend.accounts = [4, 5]
        backend.holdNext = true
        let slow = Task { await session.accounts.refresh() }
        while !backend.isHolding { await Task.yield() }
        backend.accountsDown = true
        await session.summary.refresh()
        backend.accountsDown = false
        #expect(session.accounts.staleNotice(at: clock.date) == nil)
        backend.release()
        await slow.value
        #expect(ids(session) == [4, 5])
        #expect(session.accounts.staleNotice(at: clock.date) == nil)
    }

    /// Finding 6: the failure handed over by the summary, with no reload in flight, flags the list as stale.
    @Test func aFailureHandedOverWithNothingInFlightFlagsTheListStale() async throws {
        let backend = ChangingBackend()
        let clock = Clock()
        let session = try session(backend, clock: clock)
        await session.summary.refresh()
        backend.accountsDown = true
        clock.date.addTimeInterval(3_600)
        await session.summary.refresh()
        #expect(ids(session) == [1, 2, 3])
        #expect(
            session.accounts.staleNotice(at: clock.date)
                == "Accounts could not be refreshed: last updated 1\u{A0}h ago.")
    }

    /// Finding 6: `isLoading` stays true until the last of two overlapping reloads is done.
    @Test func isLoadingLastsUntilTheLastOverlappingReloadEnds() async throws {
        let backend = ChangingBackend()
        let session = try session(backend)
        backend.holdNext = true
        let first = Task { await session.accounts.refresh() }
        while !backend.isHolding { await Task.yield() }
        await session.accounts.refresh()
        #expect(session.accounts.isLoading)
        backend.release()
        await first.value
        #expect(!session.accounts.isLoading)
    }

    /// Finding 7: the wording fits what failed.
    @Test func theBannerSaysWhatIsStale() async throws {
        let backend = ChangingBackend()
        let clock = Clock()
        let session = try session(backend, clock: clock)
        #expect(session.accounts.bannerText(at: clock.date) == nil)
        backend.summaryDown = true
        await session.accounts.refresh()
        let fresh = try #require(session.accounts.bannerText(at: clock.date))
        #expect(!fresh.contains("Showing the last values"))
        #expect(fresh.contains("Backend unreachable."))
        backend.down = true
        await session.accounts.refresh()
        #expect(
            session.accounts.bannerText(at: clock.date)
                == "Backend unreachable. Showing the last values. "
                + "Accounts could not be refreshed: last updated just now.")
    }
}
