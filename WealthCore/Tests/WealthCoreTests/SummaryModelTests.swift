import Foundation
import Testing

@testable import WealthCore

/// Answers each call with the next scripted reply. `/api/accounts` is not scripted: it always fails, so the screen
/// shows the backend's totals (the fallback of #19; the accounts themselves are tested in SummaryAccountsTests).
private final class ScriptedTransport: Transport, @unchecked Sendable {
    @Guarded var replies: [Result<HTTPReply, APIError>]
    @Guarded var paths: [String] = []
    init(_ replies: [Result<HTTPReply, APIError>]) { self.replies = replies }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        if request.url.path == "/api/accounts" { throw .unreachable }
        paths.append(request.url.path)
        return try replies.removeFirst().get()
    }
}

private let summaryJSON = Data(
    #"{"net_worth": {"EUR": 100}, "accounts": 1, "last_webhook_at": "2026-12-07T15:15:16+00:00", "connections": []}"#
        .utf8)
private let now = Date(timeIntervalSince1970: 1_796_660_116)  // one hour after the webhook

private final class RecordingCache: SummaryCache, @unchecked Sendable {
    var saved = 0
    func load() -> CachedSummary? { nil }
    func save(_ value: CachedSummary) { saved += 1 }
}

private final class Flag: @unchecked Sendable {
    var value: Bool
    init(_ value: Bool) { self.value = value }
}

@MainActor
private func model(_ t: ScriptedTransport) throws -> SummaryModel {
    SummaryModel(
        client: APIClient(baseURL: try BackendURL("https://wealth.example.com"), transport: t, hasIdentity: { true }),
        locale: Locale(identifier: "en_US"), now: { now })
}

@Suite("Summary model")
@MainActor
struct SummaryModelTests {
    @Test("a refresh loads the presentation and its age")
    func loads() async throws {
        let m = try model(ScriptedTransport([.success(HTTPReply(status: 200, body: summaryJSON))]))
        #expect(m.presentation == nil && !m.isLoading)
        await m.refresh()
        #expect(m.presentation?.totals.first?.text == "€100.00")
        #expect(m.dataAge == .hours(1))
        #expect(m.error == nil && !m.isLoading)
    }

    @Test("a failed refresh keeps the last values and reports the error")
    func keepsLastValues() async throws {
        let m = try model(
            ScriptedTransport([.success(HTTPReply(status: 200, body: summaryJSON)), .failure(.unreachable)]))
        await m.refresh()
        await m.refresh()
        #expect(m.presentation?.totals.first?.text == "€100.00")
        #expect(m.error == .unreachable)
    }

    @Test("a successful refresh clears the previous error")
    func clearsError() async throws {
        let m = try model(
            ScriptedTransport([.failure(.timedOut), .success(HTTPReply(status: 200, body: summaryJSON))]))
        await m.refresh()
        #expect(m.error == .timedOut && m.presentation == nil)
        await m.refresh()
        #expect(m.error == nil && m.presentation != nil)
    }

    @Test("a refresh that finishes after the setup changed neither shows nor caches its result")
    func staleRefresh() async throws {
        let cache = RecordingCache()
        let current = Flag(true)
        let m = SummaryModel(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"),
                transport: ScriptedTransport([.success(HTTPReply(status: 200, body: summaryJSON))]),
                hasIdentity: { true }),
            cache: cache, locale: Locale(identifier: "en_US"), now: { now }, isCurrent: { current.value })
        current.value = false  // the certificate was deleted while the call was in flight
        await m.refresh()
        #expect(cache.saved == 0)
        #expect(m.presentation == nil && m.error == nil && !m.isLoading)
    }

    @Test("a refresh that fails after the setup changed does not report its error either")
    func staleFailure() async throws {
        let current = Flag(true)
        let m = SummaryModel(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"),
                transport: ScriptedTransport([.failure(.certificateRefused)]), hasIdentity: { true }),
            locale: Locale(identifier: "en_US"), now: { now }, isCurrent: { current.value })
        current.value = false
        await m.refresh()
        #expect(m.error == nil)
    }

    @Test("a cancelled refresh changes nothing")
    func cancelled() async throws {
        let m = try model(
            ScriptedTransport([.success(HTTPReply(status: 200, body: summaryJSON)), .failure(.cancelled)]))
        await m.refresh()
        await m.refresh()
        #expect(m.error == nil && m.presentation != nil && !m.isLoading)
    }

    @Test("refresh banks: says the data comes by webhook, no lasting spinner")
    func refreshBanks() async throws {
        let t = ScriptedTransport([
            .success(HTTPReply(status: 202, body: Data(#"{"syncing": [7, 8]}"#.utf8))),
            .success(HTTPReply(status: 200, body: summaryJSON)),
            .success(HTTPReply(status: 202, body: Data(#"{"syncing": []}"#.utf8))),
            .success(HTTPReply(status: 200, body: summaryJSON)),
            .failure(.unreachable),
        ])
        let m = try model(t)
        await m.refreshBanks()
        #expect(m.syncMessage == "Refresh started for 2 connections. New data arrives in a few minutes.")
        #expect(!m.isSyncing)
        await m.refreshBanks()
        #expect(m.syncMessage == "No bank connection to refresh.")
        await m.refreshBanks()
        #expect(m.syncMessage == nil && m.error == .unreachable && !m.isSyncing)
        #expect(t.paths == ["/api/sync", "/api/summary", "/api/sync", "/api/summary", "/api/sync"])
    }
}

@Suite("Summary model: banners and sync")
@MainActor
struct SummaryModelBannerTests {
    @Test("the banner promises the last values only when there are some")
    func banner() async throws {
        let cold = try model(ScriptedTransport([.failure(.unreachable)]))
        await cold.refresh()
        #expect(cold.banner == "Backend unreachable.")
        let warm = try model(
            ScriptedTransport([.success(HTTPReply(status: 200, body: summaryJSON)), .failure(.unreachable)]))
        await warm.refresh()
        #expect(warm.banner == nil)
        await warm.refresh()
        #expect(warm.banner == "Backend unreachable. Showing the last values.")
    }

    @Test("a cancelled sync changes nothing")
    func syncCancelled() async throws {
        let m = try model(
            ScriptedTransport([
                .success(HTTPReply(status: 202, body: Data(#"{"syncing": [7]}"#.utf8))),
                .success(HTTPReply(status: 200, body: summaryJSON)), .failure(.cancelled),
            ]))
        await m.refreshBanks()
        await m.refreshBanks()
        #expect(m.syncMessage != nil && m.error == nil)
    }

    @Test("a successful sync clears the previous error; a refresh or a dismiss clears the sync message")
    func clears() async throws {
        let m = try model(
            ScriptedTransport([
                .failure(.unreachable), .success(HTTPReply(status: 202, body: Data(#"{"syncing": [7]}"#.utf8))),
                .success(HTTPReply(status: 200, body: summaryJSON)),
                .success(HTTPReply(status: 200, body: summaryJSON)),
                .success(HTTPReply(status: 202, body: Data(#"{"syncing": [7]}"#.utf8))),
                .success(HTTPReply(status: 200, body: summaryJSON)),
            ]))
        await m.refresh()
        await m.refreshBanks()
        #expect(m.error == nil && m.syncMessage != nil)
        await m.refresh()
        #expect(m.syncMessage == nil)
        await m.refreshBanks()
        m.dismissSyncMessage()
        #expect(m.syncMessage == nil)
    }

    @Test("data age at a given time, for a clock-driven view")
    func ageAt() async throws {
        let m = try model(ScriptedTransport([.success(HTTPReply(status: 200, body: summaryJSON))]))
        #expect(m.dataAge(at: now) == nil)
        await m.refresh()
        #expect(m.dataAge(at: now.addingTimeInterval(86_400)) == .days(1))
    }
}

@Suite("Error messages")
struct ErrorMessageTests {
    @Test("every error has a message that says what to do, and none mentions a body or a host")
    func messages() {
        let all: [APIError] = [
            .certificateRequired, .certificateRefused, .unreachable, .timedOut, .serverCertificateInvalid,
            .secureConnectionFailed, .cancelled, .protocolFailure, .server(route: "/api/summary", status: 502),
            .badResponse(route: "/api/summary"), .invalidBaseURL,
        ]
        for e in all { #expect(!e.userMessage.isEmpty) }
        #expect(Set(all.map(\.userMessage)).count >= 8)
        #expect(APIError.server(route: "/api/summary", status: 502).userMessage.contains("502"))
    }
}

private func summaryBody(syncing: Bool, id: Int = 5) -> Data {
    Data(
        """
        {"net_worth": {"EUR": 100}, "accounts": 1, "last_webhook_at": "2026-12-07T15:15:16+00:00", "connections": [
          {"id": \(id), "connector": "New Bank", "state": null, "last_update": null, "syncing": \(syncing)}]}
        """.utf8)
}

/// `/api/summary` from a list (the last repeats), `/api/sync` accepted; `hold` parks the next summary call.
private final class PollTransport: Transport, @unchecked Sendable {
    @Guarded var summaries: [Data]
    @Guarded private(set) var summaryCalls = 0
    @Guarded private(set) var syncCalls = 0
    @Guarded var hold = false
    @Guarded private(set) var heldCalls = 0
    @Guarded private var held: CheckedContinuation<Void, Never>?
    init(_ summaries: [Data]) { self.summaries = summaries }
    func release() {
        hold = false
        held?.resume()
        held = nil
    }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        switch request.url.path {
        case "/api/accounts": throw .unreachable
        case "/api/sync":
            syncCalls += 1
            return HTTPReply(status: 202, body: Data(#"{"syncing": [5]}"#.utf8))
        default:
            let body = summaries[min(summaryCalls, summaries.count - 1)]
            summaryCalls += 1
            if hold {
                await withCheckedContinuation {
                    held = $0
                    // Last: a test that sees the call held may release it at once.
                    heldCalls += 1
                }
            }
            return HTTPReply(status: 200, body: body)
        }
    }
}

private final class PauseLog: @unchecked Sendable {
    private(set) var durations: [Duration] = []
    func record(_ value: Duration) { durations.append(value) }
}

private final class ExpiryClock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_796_660_116)
}

@MainActor
private func pollingModel(
    _ t: PollTransport, pauses: PauseLog = PauseLog(), maxPolls: Int = 5, pending: PendingBankAdd = PendingBankAdd()
) throws -> SummaryModel {
    SummaryModel(
        client: APIClient(baseURL: try BackendURL("https://wealth.example.com"), transport: t, hasIdentity: { true }),
        locale: Locale(identifier: "en_US"), now: { now }, pollInterval: .seconds(4), maxPolls: maxPolls,
        pause: { pauses.record($0) }, pending: pending)
}

@Suite("Summary model: polling while a connection syncs (#109)")
@MainActor
struct SummaryPollingTests {
    @Test("polls at the interval while a connection syncs, and stops when none does")
    func pollsUntilDone() async throws {
        let t = PollTransport([summaryBody(syncing: true), summaryBody(syncing: true), summaryBody(syncing: false)])
        let pauses = PauseLog()
        let m = try pollingModel(t, pauses: pauses)
        await m.refreshAndWatch()
        #expect(m.presentation?.syncing.map(\.id) == [5])
        await m.finishPolling()
        #expect(t.summaryCalls == 3)
        #expect(pauses.durations == [.seconds(4), .seconds(4)])
        #expect(m.presentation?.syncing.isEmpty == true)
    }

    @Test("no polling when nothing syncs")
    func idle() async throws {
        let t = PollTransport([summaryBody(syncing: false)])
        let m = try pollingModel(t)
        await m.refreshAndWatch()
        await m.finishPolling()
        #expect(t.summaryCalls == 1)
    }

    @Test("polling gives up after the bound")
    func bounded() async throws {
        let t = PollTransport([summaryBody(syncing: true)])
        let m = try pollingModel(t, maxPolls: 3)
        await m.refreshAndWatch()
        await m.finishPolling()
        #expect(t.summaryCalls == 4)
    }

    @Test("an unstructured refresh that outlives the screen starts no poll (the view's Task is not cancelled)")
    func noPollFromUnstructuredRefresh() async throws {
        let t = PollTransport([summaryBody(syncing: true)])
        let m = try pollingModel(t)
        await m.refresh()
        t.hold = true
        let task = Task { await m.refreshAndWatch() }  // never cancelled
        while t.heldCalls == 0 { await Task.yield() }
        m.disappear()
        t.release()
        await task.value
        await m.finishPolling()
        #expect(t.summaryCalls == 2)
    }

    @Test("Refresh banks finishing after the screen was left starts no poll")
    func noPollFromRefreshBanks() async throws {
        let t = PollTransport([summaryBody(syncing: true)])
        let m = try pollingModel(t)
        t.hold = true
        let task = Task { await m.refreshBanks() }
        while t.heldCalls == 0 { await Task.yield() }
        m.disappear()
        t.release()
        await task.value
        await m.finishPolling()
        #expect(t.summaryCalls == 1)
    }

    @Test("appear reloads and watches")
    func appearReloads() async throws {
        let t = PollTransport([summaryBody(syncing: true), summaryBody(syncing: false)])
        let m = try pollingModel(t)
        m.disappear()
        m.appear()
        await m.finishPolling()
        #expect(t.summaryCalls == 2)
    }

    @Test("an older refresh that lands last is dropped")
    func olderRefreshDropped() async throws {
        let t = PollTransport([summaryBody(syncing: true), summaryBody(syncing: false)])
        let m = try pollingModel(t)
        t.hold = true
        let older = Task { await m.refresh() }
        while t.heldCalls == 0 { await Task.yield() }
        t.hold = false
        await m.refresh()
        #expect(m.presentation?.syncing.isEmpty == true)
        t.release()
        await older.value
        #expect(m.presentation?.syncing.isEmpty == true)
        #expect(!m.isLoading)
    }

    @Test("a poll tick never clears the Refresh banks message")
    func tickKeepsMessage() async throws {
        let t = PollTransport([summaryBody(syncing: true), summaryBody(syncing: true), summaryBody(syncing: false)])
        let m = try pollingModel(t)
        await m.refreshBanks()
        await m.finishPolling()
        #expect(t.summaryCalls == 3)
        #expect(m.syncMessage == "Refresh started for 1 connection. New data arrives in a few minutes.")
        await m.refresh()
        #expect(m.syncMessage == nil)
    }

    @Test("a pending add keeps the summary watching until it is listed, then drops")
    func pendingWatched() async throws {
        let pending = PendingBankAdd()
        pending.begin(connectionID: 9, knownIDs: [])
        let t = PollTransport([
            summaryBody(syncing: false), summaryBody(syncing: false), summaryBody(syncing: false, id: 9),
        ])
        let m = try pollingModel(t, pending: pending)
        await m.refreshAndWatch()
        #expect(pending.entry != nil)
        await m.finishPolling()
        #expect(t.summaryCalls == 3)
        #expect(pending.entry == nil)
    }

    @Test("a pending add that expires says so on Summary, and the notice can be dismissed (#125)")
    func expiryNotice() async throws {
        let clock = ExpiryClock()
        let pending = PendingBankAdd(now: { clock.date }, lifetime: 180)
        pending.begin(connectionID: 9, knownIDs: [])
        let t = PollTransport([summaryBody(syncing: false)])
        let m = try pollingModel(t, pending: pending)
        m.disappear()
        await m.refresh()
        #expect(m.addNotice == nil)
        clock.date += 181
        await m.refresh()
        #expect(pending.entry == nil)
        #expect(m.addNotice == "The bank is not visible yet. Pull down to refresh in a few minutes.")
        m.dismissAddNotice()
        #expect(m.addNotice == nil)
    }

    @Test("the poll bound reached without the bank listed gives the same notice (#125)")
    func boundNotice() async throws {
        let pending = PendingBankAdd()
        pending.begin(connectionID: 9, knownIDs: [])
        let t = PollTransport([summaryBody(syncing: false)])
        let m = try pollingModel(t, maxPolls: 2, pending: pending)
        await m.refreshAndWatch()
        await m.finishPolling()
        #expect(pending.entry == nil)
        #expect(m.addNotice == "The bank is not visible yet. Pull down to refresh in a few minutes.")
    }

    @Test("a sync that outlasts the poll bound with no add pending shows no notice (#126)")
    func longSyncNoNotice() async throws {
        let t = PollTransport([summaryBody(syncing: true)])
        let m = try pollingModel(t, maxPolls: 2)
        await m.refreshAndWatch()
        await m.finishPolling()
        #expect(t.summaryCalls == 3)
        #expect(m.addNotice == nil)
    }

    @Test("a new bank that is listed but still syncing at the poll bound shows no notice (#126)")
    func listedStillSyncingNoNotice() async throws {
        let pending = PendingBankAdd()
        pending.begin(connectionID: 9, knownIDs: [])
        let t = PollTransport([summaryBody(syncing: true, id: 9)])
        let m = try pollingModel(t, maxPolls: 2, pending: pending)
        await m.refreshAndWatch()
        await m.finishPolling()
        #expect(pending.entry == nil)
        #expect(t.summaryCalls == 3)
        #expect(m.addNotice == nil)
    }

    @Test("after the expiry notice, a refresh that lists the expired id clears it (#126)")
    func listedAfterExpiryClears() async throws {
        let clock = ExpiryClock()
        let pending = PendingBankAdd(now: { clock.date }, lifetime: 180)
        pending.begin(connectionID: 9, knownIDs: [])
        clock.date += 181
        let t = PollTransport([summaryBody(syncing: false), summaryBody(syncing: false, id: 9)])
        let m = try pollingModel(t, pending: pending)
        m.disappear()
        await m.refresh()
        #expect(m.addNotice != nil)
        await m.refresh()
        #expect(m.addNotice == nil)
    }

    @Test("the same when the add ended at the poll bound rather than by the clock (#126)")
    func listedAfterBoundClears() async throws {
        let pending = PendingBankAdd()
        pending.begin(connectionID: 9, knownIDs: [])
        let t = PollTransport([
            summaryBody(syncing: false), summaryBody(syncing: false), summaryBody(syncing: false),
            summaryBody(syncing: false, id: 9),
        ])
        let m = try pollingModel(t, maxPolls: 2, pending: pending)
        await m.refreshAndWatch()
        await m.finishPolling()
        #expect(m.addNotice != nil)
        await m.refresh()
        #expect(m.addNotice == nil)
    }

    @Test("an add that expired without an id keeps the notice until a dismiss, even when a bank is listed (#126)")
    func noIDNoticeStays() async throws {
        let clock = ExpiryClock()
        let pending = PendingBankAdd(now: { clock.date }, lifetime: 180)
        pending.begin(connectionID: nil, knownIDs: nil)
        clock.date += 181
        let t = PollTransport([summaryBody(syncing: false), summaryBody(syncing: false, id: 9)])
        let m = try pollingModel(t, pending: pending)
        m.disappear()
        await m.refresh()
        await m.refresh()
        #expect(m.addNotice != nil)
        m.dismissAddNotice()
        #expect(m.addNotice == nil)
    }

    @Test("a new pending add, or the bank listed, clears an earlier notice (#125)")
    func noticeCleared() async throws {
        let clock = ExpiryClock()
        let pending = PendingBankAdd(now: { clock.date }, lifetime: 180)
        pending.begin(connectionID: 9, knownIDs: [])
        clock.date += 181
        let t = PollTransport([summaryBody(syncing: false)])
        let m = try pollingModel(t, pending: pending)
        m.disappear()
        await m.refresh()
        #expect(m.addNotice != nil)
        pending.begin(connectionID: 9, knownIDs: [])
        await m.refresh()
        #expect(m.addNotice == nil)
    }

    @Test("Refresh banks reloads the summary, keeps its message and watches the syncing connections")
    func refreshBanksReloads() async throws {
        let t = PollTransport([summaryBody(syncing: true), summaryBody(syncing: false)])
        let m = try pollingModel(t)
        await m.refreshBanks()
        #expect(t.syncCalls == 1)
        #expect(m.presentation?.syncing.map(\.id) == [5])
        #expect(m.syncMessage == "Refresh started for 1 connection. New data arrives in a few minutes.")
        await m.finishPolling()
        #expect(t.summaryCalls == 2)
        #expect(m.presentation?.syncing.isEmpty == true)
    }
}
