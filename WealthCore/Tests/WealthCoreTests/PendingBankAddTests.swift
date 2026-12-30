import Foundation
import Testing

@testable import WealthCore

private final class Clock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_796_660_116)
}

@Suite("Pending bank add (#109)")
@MainActor
struct PendingBankAddTests {
    @Test("it ends when its id is listed")
    func listed() {
        let pending = PendingBankAdd()
        pending.begin(connectionID: 5, knownIDs: [1])
        #expect(pending.settle(listed: [1]) == .none)
        #expect(pending.entry != nil)
        #expect(pending.settle(listed: [1, 5]) == .listed)
        #expect(pending.entry == nil)
    }

    @Test("with no id from Powens, any id that was not known before ends it")
    func unknownID() {
        let pending = PendingBankAdd()
        pending.begin(connectionID: nil, knownIDs: [1])
        #expect(pending.settle(listed: [1]) == .none)
        #expect(pending.settle(listed: [1, 7]) == .listed)
    }

    @Test("with no id and no list loaded before the add, no listed id settles it: only expiry ends it (#125)")
    func neverLoadedList() {
        let clock = Clock()
        let pending = PendingBankAdd(now: { clock.date }, lifetime: 180)
        pending.begin(connectionID: nil, knownIDs: nil)
        #expect(pending.settle(listed: [1]) == .none)
        #expect(pending.entry != nil)
        clock.date += 180
        #expect(pending.settle(listed: [1]) == .expired)
    }

    @Test("with no id and a list that loaded empty, the first listed id is the new bank (#125)")
    func loadedEmptyList() {
        let pending = PendingBankAdd()
        pending.begin(connectionID: nil, knownIDs: [])
        #expect(pending.settle(listed: [3]) == .listed)
    }

    @Test("it expires at the lifetime, measured with the injected clock")
    func expires() {
        let clock = Clock()
        let pending = PendingBankAdd(now: { clock.date }, lifetime: 180)
        pending.begin(connectionID: 5, knownIDs: [])
        clock.date += 179
        #expect(pending.settle(listed: []) == .none)
        clock.date += 1
        #expect(pending.settle(listed: []) == .expired)
        #expect(pending.entry == nil)
    }

    @Test("the Banks and the summary models share it, and leaving a screen does not drop it")
    func sharedAndSurvives() async throws {
        let pending = PendingBankAdd()
        let client = APIClient(
            baseURL: try BackendURL("https://wealth.example.com"), transport: Stub(), hasIdentity: { true })
        let banks = BankConnectionsModel(client: client, pause: { _ in }, pending: pending)
        let summary = SummaryModel(client: client, locale: Locale(identifier: "en_US"), pending: pending)
        await banks.run(.connect) { _ in .callback(URL(string: "patrimoine://powens-callback?connection_id=5")!) }
        #expect(banks.pending.entry?.connectionID == 5)
        #expect(summary.pending.entry?.connectionID == 5)
        banks.disappear()
        summary.disappear()
        #expect(summary.pending.entry?.connectionID == 5)
    }

    @Test("a load after the lifetime drops it and Banks says the bank is not visible yet")
    func expiryNotice() async throws {
        let clock = Clock()
        let pending = PendingBankAdd(now: { clock.date }, lifetime: 180)
        let client = APIClient(
            baseURL: try BackendURL("https://wealth.example.com"), transport: Stub(), hasIdentity: { true })
        let banks = BankConnectionsModel(client: client, pause: { _ in }, pending: pending)
        banks.disappear()
        pending.begin(connectionID: 5, knownIDs: [])
        clock.date += 181
        await banks.load()
        #expect(pending.entry == nil)
        #expect(banks.notice == .info("The bank is not visible yet. Pull down to refresh in a few minutes."))
    }

    private struct Stub: Transport {
        func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
            switch request.url.path {
            case "/api/webview/connect":
                HTTPReply(status: 200, body: Data(#"{"url": "https://webview.example.com/c"}"#.utf8))
            case "/api/summary":
                HTTPReply(
                    status: 200,
                    body: Data(#"{"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": []}"#.utf8))
            default: HTTPReply(status: 404, body: Data())
            }
        }
    }
}
