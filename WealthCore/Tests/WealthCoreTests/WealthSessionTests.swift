import Foundation
import Testing

@testable import WealthCore

/// A backend whose accounts (and reachability) change between two answers.
private final class ChangingBackend: Transport, @unchecked Sendable {
    var accounts: [Int] = [1, 2, 3]
    var down = false
    var summaryDown = false
    var accountsCalls = 0
    /// When set, the next `/api/accounts` answer (computed now) is delivered only after `release()`.
    var holdNext = false
    private var held: CheckedContinuation<Void, Never>?
    var isHolding: Bool { held != nil }
    func release() {
        held?.resume()
        held = nil
    }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        if down { throw .unreachable }
        if summaryDown, request.url.path == "/api/summary" { throw .unreachable }
        switch request.url.path {
        case "/api/accounts":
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
            orderStore: MemoryOrderStore(), locale: Locale(identifier: "en_US"), now: { clock.date })
    }

    private func ids(_ session: WealthSession) -> [Int] {
        session.accounts.presentation?.groups.flatMap(\.rows).map(\.id).sorted() ?? []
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
}
