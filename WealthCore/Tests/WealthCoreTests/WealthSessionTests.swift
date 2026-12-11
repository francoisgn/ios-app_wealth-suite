import Foundation
import Testing

@testable import WealthCore

/// A backend whose accounts (and reachability) change between two answers.
private final class ChangingBackend: Transport, @unchecked Sendable {
    var accounts: [Int] = [1, 2, 3]
    var down = false
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        if down { throw .unreachable }
        switch request.url.path {
        case "/api/accounts":
            let rows = accounts.map {
                #"{"id": \#($0), "name": "A\#($0)", "type": "checking", "balance": 10, "currency": "EUR", "connector": "Bank"}"#
            }
            return HTTPReply(status: 200, body: Data(#"{"accounts": [\#(rows.joined(separator: ","))]}"#.utf8))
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
}
