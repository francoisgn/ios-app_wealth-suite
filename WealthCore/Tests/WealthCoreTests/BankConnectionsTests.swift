import Foundation
import Testing

@testable import WealthCore

@Suite("Powens callback")
struct PowensCallbackTests {
    private func parse(_ text: String) throws -> PowensCallback.Outcome {
        PowensCallback.parse(try #require(URL(string: text)))
    }

    @Test("connect success carries the new connection id")
    func connectSuccess() throws {
        #expect(try parse("patrimoine://powens-callback?connection_id=42") == .completed(connectionID: 42))
    }

    @Test("reconnect and manage add no parameter on success, state is ignored")
    func noParameter() throws {
        #expect(try parse("patrimoine://powens-callback") == .completed(connectionID: nil))
        #expect(try parse("patrimoine://powens-callback?state=abc") == .completed(connectionID: nil))
        #expect(try parse("PATRIMOINE://Powens-Callback/") == .completed(connectionID: nil))
    }

    @Test(
        "a connection id that is not an integer written in ASCII digits is dropped, not trusted",
        arguments: ["x1", "", "%D9%A3", "%EF%BC%93"])  // Arabic-Indic 3, fullwidth 3
    func badConnectionID(_ id: String) throws {
        #expect(try parse("patrimoine://powens-callback?connection_id=\(id)") == .completed(connectionID: nil))
    }

    @Test("a connection id that is zero or negative is dropped", arguments: ["0", "-5", "+3"])
    func nonPositiveConnectionID(_ id: String) throws {
        #expect(try parse("patrimoine://powens-callback?connection_id=\(id)") == .completed(connectionID: nil))
    }

    @Test("access_denied is the user cancelling, not an error")
    func accessDenied() throws {
        #expect(try parse("patrimoine://powens-callback?error=access_denied&error_description=Cancelled") == .cancelled)
    }

    @Test("an error keeps the code only, never the description")
    func errorCode() throws {
        #expect(
            try parse("patrimoine://powens-callback?error=server_error&error_description=Bank%20X%20account%20123")
                == .failed(code: "server_error"))
        #expect(try parse("patrimoine://powens-callback?error=TOS_Declined") == .failed(code: "tos_declined"))
        // An error wins over a connection id.
        #expect(
            try parse("patrimoine://powens-callback?connection_id=4&error=server_error")
                == .failed(code: "server_error"))
    }

    @Test(
        "a code that does not look like a Powens code is not shown",
        arguments: [
            "patrimoine://powens-callback?error=", "patrimoine://powens-callback?error=Jean%20Dupont%20FR76",
            "patrimoine://powens-callback?error=a-b",
            "patrimoine://powens-callback?error=\(String(repeating: "a", count: 65))",
        ])
    func unsafeCode(_ text: String) throws {
        #expect(try parse(text) == .failed(code: nil))
    }

    @Test(
        "a URL that is not our redirect URI is a failure",
        arguments: [
            "https://powens-callback?connection_id=1", "patrimoine://other?connection_id=1",
            "patrimoine://powens-callback/extra?connection_id=1", "other://powens-callback",
            "patrimoine://evil@powens-callback?connection_id=1", "patrimoine://u:p@powens-callback?connection_id=1",
            "patrimoine://powens-callback:99?connection_id=1",
        ])
    func notOurs(_ text: String) throws {
        #expect(try parse(text) == .failed(code: nil))
    }
}

/// Answers per route, records every request in order.
private final class RouteTransport: Transport, @unchecked Sendable {
    @Guarded var requests: [String] = []
    @Guarded var replies: [String: Result<HTTPReply, APIError>]
    /// Called before each reply, with the path: lets a test see the model's state while a request is in flight.
    @Guarded var onSend: (@Sendable (String) async -> Void)?
    init(_ replies: [String: Result<HTTPReply, APIError>]) { self.replies = replies }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        let path = request.url.path
        requests.append("\(request.method) \(path)")
        if let onSend { await onSend(path) }
        guard let reply = replies[path] else { return HTTPReply(status: 404, body: Data()) }
        return try reply.get()
    }
}

private final class PhaseLog: @unchecked Sendable {
    private(set) var entries: [String: BankConnectionsModel.Phase] = [:]
    func append(_ path: String, _ phase: BankConnectionsModel.Phase) { entries[path] = phase }
}

/// True the first time only: lets a test step in once while a request is in flight.
private final class OnceFlag: @unchecked Sendable {
    private var used = false
    func take() -> Bool {
        defer { used = true }
        return !used
    }
}

private let webviewURL = "https://webview.example.com/en/connect?code=SINGLEUSE123&client_id=1"

private func json(_ text: String, status: Int = 200) -> Result<HTTPReply, APIError> {
    .success(HTTPReply(status: status, body: Data(text.utf8)))
}

private func summaryFixture() throws -> Data {
    let url = try #require(Bundle.module.url(forResource: "summary", withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func transport(
    webview: Result<HTTPReply, APIError> = json(#"{"url": "\#(webviewURL)"}"#),
    sync: Result<HTTPReply, APIError> = json(#"{"syncing": [7, 8]}"#, status: 202)
) throws -> RouteTransport {
    RouteTransport([
        "/api/webview/connect": webview, "/api/webview/reconnect": webview, "/api/webview/manage": webview,
        "/api/sync": sync, "/api/summary": .success(HTTPReply(status: 200, body: try summaryFixture())),
    ])
}

@MainActor
private func model(_ t: RouteTransport) throws -> BankConnectionsModel {
    BankConnectionsModel(
        client: APIClient(baseURL: try BackendURL("https://wealth.example.com"), transport: t, hasIdentity: { true }))
}

@Suite("Bank connections model")
@MainActor
struct BankConnectionsModelTests {
    @Test("load lists the connections and which ones need attention")
    func load() async throws {
        let m = try model(try transport())
        await m.load()
        #expect(m.connections.map(\.id) == [7, 8, 9])
        #expect(m.connections.filter(\.needsAttention).map(\.id) == [8, 9])
        #expect(m.notice == nil)
    }

    @Test("load failing says why and keeps the last list")
    func loadFails() async throws {
        let t = try transport()
        let m = try model(t)
        await m.load()
        t.replies["/api/summary"] = .failure(.unreachable)
        await m.load()
        #expect(m.connections.map(\.id) == [7, 8, 9])
        #expect(m.notice == .error("Backend unreachable."))
    }

    @Test("a load that succeeds after a failed one clears its message")
    func loadRecovers() async throws {
        let t = try transport()
        let m = try model(t)
        t.replies["/api/summary"] = .failure(.unreachable)
        await m.load()
        #expect(m.notice != nil)
        t.replies["/api/summary"] = .success(HTTPReply(status: 200, body: try summaryFixture()))
        await m.load()
        #expect(m.notice == nil)
        #expect(m.connections.map(\.id) == [7, 8, 9])
    }

    @Test("a cancelled load shows nothing")
    func loadCancelled() async throws {
        let t = try transport()
        t.replies["/api/summary"] = .failure(.cancelled)
        let m = try model(t)
        await m.load()
        #expect(m.notice == nil)
    }

    @Test("a failed load, then a cancelled one, keeps the load error: the list was not reloaded")
    func loadCancelledAfterFailure() async throws {
        let t = try transport()
        t.replies["/api/summary"] = .failure(.unreachable)
        let m = try model(t)
        await m.load()
        t.replies["/api/summary"] = .failure(.cancelled)
        await m.load()
        #expect(m.notice == .error("Backend unreachable."))
    }

    @Test("a flow that fails while the first load is in flight keeps its message when that load succeeds")
    func flowDuringLoad() async throws {
        let t = try transport(webview: json(#"{"error": "Powens call failed"}"#, status: 502))
        let m = try model(t)
        let once = OnceFlag()
        t.onSend = { path in
            guard path == "/api/summary", once.take() else { return }
            await m.run(.connect) { _ in .cancelled }
        }
        await m.load()
        #expect(t.requests == ["GET /api/summary", "POST /api/webview/connect"])
        #expect(m.notice == .error("The backend could not reach Powens (HTTP 502). Try again later."))
        #expect(m.connections.map(\.id) == [7, 8, 9])
    }

    @Test("a load that succeeds after a Powens error keeps that error, even after an earlier load error")
    func loadKeepsPowensError() async throws {
        let t = try transport()
        let m = try model(t)
        t.replies["/api/summary"] = .failure(.unreachable)
        await m.load()
        await m.run(.connect) { _ in .callback(URL(string: "patrimoine://powens-callback?error=server_error")!) }
        t.replies["/api/summary"] = .success(HTTPReply(status: 200, body: try summaryFixture()))
        await m.load()
        #expect(m.notice == .error("Powens reported an error (server_error). Try again later."))
    }

    @Test("a load that succeeds after a flow keeps the syncing message")
    func loadKeepsSyncing() async throws {
        let m = try model(try transport())
        await m.run(.connect) { _ in .callback(URL(string: "patrimoine://powens-callback?connection_id=10")!) }
        await m.load()
        #expect(m.notice == .info("Syncing: the data will appear in a few minutes."))
    }

    @Test("the phase follows the flow: preparing while the URL is asked, syncing while the sync runs")
    func phases() async throws {
        let t = try transport()
        let m = try model(t)
        let seen = PhaseLog()
        t.onSend = { path in
            let phase = await MainActor.run { m.phase }
            seen.append(path, phase)
        }
        await m.run(.reconnect(connectionID: 8)) { _ in .callback(URL(string: "patrimoine://powens-callback")!) }
        #expect(seen.entries["/api/webview/reconnect"] == .preparing(.reconnect(connectionID: 8)))
        #expect(seen.entries["/api/sync"] == .syncing)
        #expect(m.phase == .idle)
    }

    @Test("connect: webview URL, session, then the list is reloaded; no sync call (the backend lists it as syncing)")
    func connectHappyPath() async throws {
        let t = try transport()
        let m = try model(t)
        var opened: [URL] = []
        await m.run(.connect) { url in
            opened.append(url)
            return .callback(URL(string: "patrimoine://powens-callback?connection_id=10")!)
        }
        #expect(opened.map(\.absoluteString) == [webviewURL])
        #expect(t.requests == ["POST /api/webview/connect", "GET /api/summary"])
        #expect(m.notice == .info("Syncing: the data will appear in a few minutes."))
        #expect(m.connections.map(\.id) == [7, 8, 9])
        #expect(m.phase == .idle)
    }

    @Test("reconnect asks for the right connection and syncs, then reloads; manage only reloads (backend review #62)")
    func reconnectAndManage() async throws {
        let t = try transport()
        let m = try model(t)
        await m.run(.reconnect(connectionID: 8)) { _ in .callback(URL(string: "patrimoine://powens-callback")!) }
        await m.run(.manage) { _ in .callback(URL(string: "patrimoine://powens-callback")!) }
        #expect(
            t.requests == [
                "POST /api/webview/reconnect", "POST /api/sync", "GET /api/summary",
                "POST /api/webview/manage", "GET /api/summary",
            ])
    }

    @Test(
        "the user cancelling a reconnect or manage (session closed or access_denied) shows nothing and syncs nothing",
        arguments: [
            WebSessionResult.cancelled,
            .callback(URL(string: "patrimoine://powens-callback?error=access_denied")!),
        ])
    func cancelled(_ result: WebSessionResult) async throws {
        let t = try transport()
        let m = try model(t)
        await m.run(.manage) { _ in result }
        await m.run(.reconnect(connectionID: 8)) { _ in result }
        #expect(t.requests == ["POST /api/webview/manage", "POST /api/webview/reconnect"])
        #expect(m.notice == nil)
        #expect(m.retry == nil)
        #expect(m.phase == .idle)
    }

    @Test(
        "an add that ends without a completed callback says the bank was not added, with a Retry (#109)",
        arguments: [
            WebSessionResult.cancelled,
            .callback(URL(string: "patrimoine://powens-callback?error=access_denied")!),
        ])
    func addNotCompleted(_ result: WebSessionResult) async throws {
        let t = try transport()
        let m = try model(t)
        await m.run(.connect) { _ in result }
        #expect(t.requests == ["POST /api/webview/connect"])
        #expect(m.notice == .info("The bank was not added."))
        #expect(m.retry == .connect)
        #expect(m.phase == .idle)
    }

    @Test("an add that fails shows its own error, with no Retry; a Retry is only for the not-added notice")
    func addFailedNoRetry() async throws {
        let t = try transport()
        let m = try model(t)
        await m.run(.connect) { _ in .failed }
        #expect(m.notice == .error("The bank page could not be opened. Try again."))
        #expect(m.retry == nil)
        await m.run(.connect) { _ in .cancelled }
        #expect(m.retry == .connect)
        await m.run(.connect) { _ in .callback(URL(string: "patrimoine://powens-callback?connection_id=10")!) }
        #expect(m.retry == nil)
        #expect(m.notice == .info("Syncing: the data will appear in a few minutes."))
    }

    @Test("a load error replacing the not-added notice takes the Retry with it")
    func retryGoneWithLoadError() async throws {
        let t = try transport()
        let m = try model(t)
        await m.run(.connect) { _ in .cancelled }
        #expect(m.retry == .connect)
        t.replies["/api/summary"] = .failure(.unreachable)
        await m.load()
        #expect(m.notice == .error("Backend unreachable."))
        #expect(m.retry == nil)
    }

    @Test("a Powens error shows its code only, syncs nothing but reloads the states")
    func powensError() async throws {
        let t = try transport()
        let m = try model(t)
        await m.run(.reconnect(connectionID: 9)) { _ in
            .callback(URL(string: "patrimoine://powens-callback?error=server_error&error_description=secret")!)
        }
        #expect(t.requests == ["POST /api/webview/reconnect", "GET /api/summary"])
        #expect(m.notice == .error("Powens reported an error (server_error). Try again later."))
    }

    @Test("an unknown or unreadable code falls back to a generic message")
    func unknownCode() async throws {
        let m = try model(try transport())
        await m.run(.connect) { _ in .callback(URL(string: "patrimoine://powens-callback?error=new_code")!) }
        #expect(m.notice == .error("Powens reported an error (new_code). Try again later."))
        await m.run(.connect) { _ in .callback(URL(string: "patrimoine://elsewhere")!) }
        #expect(m.notice == .error("The bank page returned an answer the app cannot read. Try again."))
        await m.run(.connect) { _ in .callback(URL(string: "patrimoine://powens-callback?error=tos_declined")!) }
        #expect(m.notice == .error("The terms of service were not accepted, so no bank was added (tos_declined)."))
    }

    @Test("the session failing to open is reported")
    func sessionFailed() async throws {
        let t = try transport()
        let m = try model(t)
        await m.run(.connect) { _ in .failed }
        #expect(t.requests == ["POST /api/webview/connect"])
        #expect(m.notice == .error("The bank page could not be opened. Try again."))
    }

    @Test(
        "the backend failing to prepare the page: clear message, no session",
        arguments: [
            (
                json(#"{"error": "Powens call failed"}"#, status: 502),
                "The backend could not reach Powens (HTTP 502). Try again later."
            ),
            (json("", status: 503), "Powens is not configured on the backend yet (HTTP 503)."),
            (.failure(.unreachable), "Backend unreachable."),
            (.failure(.timedOut), "The backend did not answer in time."),
            (json("{}", status: 403), "The backend refused this iPhone's certificate. Import a valid .p12."),
            (
                json(#"{"url": "http://insecure.example.com"}"#),
                "The backend's answer could not be read. Is the app up to date?"
            ),
        ] as [(Result<HTTPReply, APIError>, String)])
    func backendFails(_ reply: Result<HTTPReply, APIError>, _ text: String) async throws {
        let t = try transport(webview: reply)
        let m = try model(t)
        var opened = false
        await m.run(.connect) { _ in
            opened = true
            return .cancelled
        }
        #expect(!opened)
        #expect(m.notice == .error(text))
        #expect(m.phase == .idle)
    }

    @Test("a cancelled request shows nothing")
    func requestCancelled() async throws {
        let m = try model(try transport(webview: .failure(.cancelled)))
        await m.run(.connect) { _ in .cancelled }
        #expect(m.notice == nil)
    }

    @Test("a reconnect whose sync call fails does not fail the flow: no notice, the reload still runs")
    func syncFails() async throws {
        let t = try transport(sync: json("", status: 502))
        let m = try model(t)
        await m.run(.reconnect(connectionID: 8)) { _ in .callback(URL(string: "patrimoine://powens-callback")!) }
        #expect(t.requests == ["POST /api/webview/reconnect", "POST /api/sync", "GET /api/summary"])
        #expect(m.notice == nil)
        #expect(m.connections.map(\.id) == [7, 8, 9])
    }

    @Test("no message ever holds the webview URL or its single-use code")
    func noURLInMessages() async throws {
        let m = try model(try transport())
        let results: [WebSessionResult] = [
            .failed, .callback(URL(string: "patrimoine://powens-callback?error=server_error")!),
            .callback(URL(string: "patrimoine://powens-callback")!),
        ]
        for result in results {
            await m.run(.connect) { _ in result }
            let text = m.notice?.text ?? ""
            #expect(!text.contains("SINGLEUSE123") && !text.contains("webview.example.com"))
        }
    }

    @Test("a second flow while one runs is ignored")
    func busy() async throws {
        let t = try transport()
        let m = try model(t)
        var inner: [Bool] = []
        await m.run(.connect) { _ in
            #expect(m.phase == .inWebview(.connect))
            await m.run(.manage) { _ in
                inner.append(true)
                return .cancelled
            }
            return .cancelled
        }
        #expect(inner.isEmpty)
        #expect(t.requests == ["POST /api/webview/connect"])
    }

    @Test("starting a flow clears the previous message")
    func clearsNotice() async throws {
        let m = try model(try transport())
        await m.run(.connect) { _ in .failed }
        #expect(m.notice != nil)
        await m.run(.manage) { _ in .cancelled }
        #expect(m.notice == nil)
    }
}

@Suite("One error message for the summary and the banks screen (#47)")
@MainActor
struct SharedErrorMessageTests {
    nonisolated private static let errors: [APIError] = [
        .certificateRequired, .certificateRefused, .unreachable, .timedOut, .serverCertificateInvalid,
        .secureConnectionFailed, .protocolFailure, .server(route: "/api/summary", status: 502),
        .server(route: "/api/summary", status: 503), .server(route: "/api/summary", status: 500),
        .badResponse(route: "/api/summary"), .invalidBaseURL,
    ]

    @Test("the same failure reads the same on the summary banner and the banks notice", arguments: errors)
    func sameWording(_ error: APIError) async throws {
        let client = APIClient(
            baseURL: try BackendURL("https://wealth.example.com"),
            transport: RouteTransport(["/api/summary": .failure(error)]), hasIdentity: { true })
        let banks = BankConnectionsModel(client: client)
        let summary = SummaryModel(client: client)
        await banks.load()
        await summary.refresh()
        #expect(banks.notice == .error(error.userMessage))
        #expect(summary.banner == error.userMessage)
    }

    @Test("a 502 or 503 on the summary is a backend error; on the webview or sync it is about Powens")
    func powensOnlyOnPowensRoutes() async throws {
        let t = try transport(webview: json("", status: 502), sync: json("", status: 503))
        let m = try model(t)
        t.replies["/api/summary"] = json("", status: 502)
        await m.load()
        #expect(m.notice == .error("The backend returned an error (HTTP 502)."))
        await m.run(.connect) { _ in .cancelled }
        #expect(m.notice == .error("The backend could not reach Powens (HTTP 502). Try again later."))
        t.replies["/api/webview/reconnect"] = json("", status: 503)
        await m.run(.reconnect(connectionID: 8)) { _ in .cancelled }
        #expect(m.notice == .error("Powens is not configured on the backend yet (HTTP 503)."))
    }
}

/// Answers `/api/summary` from a list, one entry per call (the last one repeats); the other routes succeed.
private final class SummarySequence: Transport, @unchecked Sendable {
    @Guarded var summaries: [String]
    @Guarded private(set) var summaryCalls = 0
    /// With `hold`, the next summary call waits for `release()`: a refresh in flight.
    @Guarded var hold = false
    @Guarded var failSummary = false
    @Guarded private(set) var heldCalls = 0
    @Guarded private var held: CheckedContinuation<Void, Never>?
    init(_ summaries: [String]) { self.summaries = summaries }
    func release() {
        hold = false
        held?.resume()
        held = nil
    }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        switch request.url.path {
        case "/api/summary":
            if failSummary { throw .unreachable }
            // The answer is fixed when the call starts, so a held call returns what it was asked for.
            let body = summaries[min(summaryCalls, summaries.count - 1)]
            summaryCalls += 1
            if hold {
                await withCheckedContinuation {
                    held = $0
                    // Last: a test that sees the call held may release it at once.
                    heldCalls += 1
                }
            }
            return HTTPReply(status: 200, body: Data(body.utf8))
        case "/api/webview/connect", "/api/webview/reconnect":
            return HTTPReply(status: 200, body: Data(#"{"url": "\#(webviewURL)"}"#.utf8))
        case "/api/sync": return HTTPReply(status: 202, body: Data(#"{"syncing": [1]}"#.utf8))
        default: return HTTPReply(status: 404, body: Data())
        }
    }
}

private final class Pauses: @unchecked Sendable {
    private(set) var durations: [Duration] = []
    func record(_ value: Duration) { durations.append(value) }
}

private func summaryJSON(syncing: Bool, lastUpdate: String? = nil, id: Int = 5) -> String {
    let update = lastUpdate.map { "\"\($0)\"" } ?? "null"
    return """
        {"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": [
          {"id": \(id), "connector": "New Bank", "state": null, "last_update": \(update), "syncing": \(syncing)}]}
        """
}

private let completedConnect = URL(string: "patrimoine://powens-callback?connection_id=5")!

private final class ExpiryBox: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_796_660_116)
}

@Suite("Bank connections polling while syncing (#109)")
@MainActor
struct SyncingPollingTests {
    private func model(
        _ t: SummarySequence, pauses: Pauses = Pauses(), maxPolls: Int = 5
    ) throws -> BankConnectionsModel {
        BankConnectionsModel(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"), transport: t, hasIdentity: { true }),
            pollInterval: .seconds(4), maxPolls: maxPolls, pause: { pauses.record($0) })
    }

    @Test("after a completed add the model reloads, then polls at the interval until nothing syncs")
    func pollsUntilDone() async throws {
        let t = SummarySequence([
            summaryJSON(syncing: true), summaryJSON(syncing: true),
            summaryJSON(syncing: false, lastUpdate: "2026-12-13 10:00:00"),
        ])
        let pauses = Pauses()
        let m = try model(t, pauses: pauses)
        await m.run(.connect) { _ in .callback(completedConnect) }
        #expect(m.connections.map(\.syncing) == [true])
        #expect(m.connections.first?.syncStatus?.kind == .firstSync)
        await m.finishPolling()
        #expect(t.summaryCalls == 3)
        #expect(pauses.durations == [.seconds(4), .seconds(4)])
        #expect(m.connections.map(\.syncing) == [false])
        #expect(m.connections.first?.lastUpdate == "2026-12-13 10:00:00")
    }

    @Test("no polling when nothing syncs after the reload")
    func noPollingWhenIdle() async throws {
        let t = SummarySequence([summaryJSON(syncing: false, lastUpdate: "2026-12-13 10:00:00")])
        let pauses = Pauses()
        let m = try model(t, pauses: pauses)
        await m.run(.connect) { _ in .callback(completedConnect) }
        await m.finishPolling()
        #expect(t.summaryCalls == 1)
        #expect(pauses.durations.isEmpty)
    }

    @Test("polling stops after the bounded number of tries when the flag never drops")
    func bounded() async throws {
        let t = SummarySequence([summaryJSON(syncing: true)])
        let pauses = Pauses()
        let m = try model(t, pauses: pauses, maxPolls: 3)
        await m.run(.connect) { _ in .callback(completedConnect) }
        await m.finishPolling()
        #expect(t.summaryCalls == 1 + 3)
        #expect(pauses.durations.count == 3)
        #expect(m.connections.map(\.syncing) == [true])
    }

    @Test("leaving the screen stops the polling")
    func stops() async throws {
        let t = SummarySequence([summaryJSON(syncing: true)])
        let m = try model(t)
        await m.run(.connect) { _ in .callback(completedConnect) }
        m.disappear()
        await m.finishPolling()
        #expect(t.summaryCalls == 1)
    }

    @Test("a poll that fails keeps the list, says why, and keeps trying until the bound")
    func pollFails() async throws {
        let t = SummarySequence([summaryJSON(syncing: true)])
        let m = try model(t, maxPolls: 2)
        await m.run(.connect) { _ in .callback(completedConnect) }
        t.summaries = ["not json"]
        await m.finishPolling()
        #expect(t.summaryCalls == 3)
        #expect(m.connections.map(\.syncing) == [true])
        #expect(m.notice != nil)
    }

    @Test("reopening the screen with a connection still syncing starts the polling")
    func startFromLoad() async throws {
        let t = SummarySequence([summaryJSON(syncing: true), summaryJSON(syncing: false, lastUpdate: "x")])
        let m = try model(t)
        await m.refresh()
        await m.finishPolling()
        #expect(t.summaryCalls == 2)
    }

    @Test("leaving the screen while a refresh is in flight: the cancelled refresh starts no poll")
    func noPollAfterLeaving() async throws {
        let t = SummarySequence([summaryJSON(syncing: true)])
        let m = try model(t)
        await m.load()
        t.hold = true
        let refresh = Task { await m.refresh() }
        while t.heldCalls == 0 { await Task.yield() }
        m.disappear()
        refresh.cancel()
        t.release()
        await refresh.value
        await m.finishPolling()
        #expect(t.summaryCalls == 2)
    }

    @Test("a completed add whose id is not listed yet shows a placeholder and polls until it is listed")
    func placeholderUntilListed() async throws {
        let t = SummarySequence([
            summaryJSON(syncing: false, lastUpdate: "x", id: 1), summaryJSON(syncing: false, lastUpdate: "x", id: 1),
            summaryJSON(syncing: false, lastUpdate: "x", id: 5),
        ])
        let pauses = Pauses()
        let m = try model(t, pauses: pauses)
        await m.run(.connect) { _ in .callback(completedConnect) }
        #expect(m.pending.entry?.connectionID == 5)
        await m.finishPolling()
        #expect(m.pending.entry == nil)
        #expect(m.connections.map(\.id) == [5])
        #expect(pauses.durations.count == 2)
    }

    @Test("no id in the callback and no list loaded before: an old bank in the first reload does not settle it (#125)")
    func noIDNeverLoaded() async throws {
        let t = SummarySequence([summaryJSON(syncing: false, lastUpdate: "x", id: 1)])
        let m = try model(t, maxPolls: 1)
        await m.run(.connect) { _ in .callback(URL(string: "patrimoine://powens-callback")!) }
        #expect(m.connections.map(\.id) == [1])
        #expect(m.pending.entry != nil)
        #expect(m.pending.entry?.knownIDs == nil)
        m.disappear()
    }

    @Test("no id in the callback after a list was loaded: a bank that was not in it settles the add")
    func noIDAfterLoad() async throws {
        let t = SummarySequence([
            summaryJSON(syncing: false, lastUpdate: "x", id: 1), summaryJSON(syncing: false, lastUpdate: "x", id: 2),
        ])
        let m = try model(t)
        await m.load()
        await m.run(.connect) { _ in .callback(URL(string: "patrimoine://powens-callback")!) }
        #expect(m.pending.entry == nil)
    }

    @Test("after the not-visible-yet notice, a load that lists the expired id clears it (#126)")
    func listedAfterExpiryClears() async throws {
        let box = ExpiryBox()
        let pending = PendingBankAdd(now: { box.date }, lifetime: 180)
        let t = SummarySequence([
            summaryJSON(syncing: false, lastUpdate: "x", id: 1), summaryJSON(syncing: false, lastUpdate: "x", id: 5),
        ])
        let m = BankConnectionsModel(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"), transport: t, hasIdentity: { true }),
            pause: { _ in }, pending: pending)
        m.disappear()
        pending.begin(connectionID: 5, knownIDs: [1])
        box.date += 181
        await m.load()
        #expect(m.notice == .info("The bank is not visible yet. Pull down to refresh in a few minutes."))
        await m.load()
        #expect(m.notice == nil)
    }

    @Test("a placeholder that is never listed ends at the poll bound with the not-visible-yet notice")
    func placeholderBounded() async throws {
        let t = SummarySequence([summaryJSON(syncing: false, lastUpdate: "x", id: 1)])
        let m = try model(t, maxPolls: 2)
        await m.run(.connect) { _ in .callback(completedConnect) }
        #expect(m.pending.entry?.connectionID == 5)
        await m.finishPolling()
        #expect(t.summaryCalls == 3)
        #expect(m.pending.entry == nil)
        #expect(m.notice == .info("The bank is not visible yet. Pull down to refresh in a few minutes."))
    }

    @Test("leaving the screen keeps the pending add: it outlives the screen")
    func placeholderSurvivesLeave() async throws {
        let t = SummarySequence([summaryJSON(syncing: false, lastUpdate: "x", id: 1)])
        let m = try model(t)
        await m.run(.connect) { _ in .callback(completedConnect) }
        m.disappear()
        #expect(m.pending.entry?.connectionID == 5)
    }

    @Test("an unstructured load that outlives the screen starts no poll (the view's Task is not cancelled)")
    func noPollFromUnstructuredLoad() async throws {
        let t = SummarySequence([summaryJSON(syncing: true)])
        let m = try model(t)
        await m.load()
        t.hold = true
        let refresh = Task { await m.refresh() }  // never cancelled
        while t.heldCalls == 0 { await Task.yield() }
        m.disappear()
        t.release()
        await refresh.value
        await m.finishPolling()
        #expect(t.summaryCalls == 2)
    }

    @Test("a flow that completes after the screen was left starts no poll, and still records the pending add")
    func noPollFromFlowAfterLeaving() async throws {
        let t = SummarySequence([summaryJSON(syncing: true, id: 1)])
        let m = try model(t)
        t.hold = true
        let flow = Task { await m.run(.connect) { _ in .callback(completedConnect) } }
        while t.heldCalls == 0 { await Task.yield() }
        m.disappear()
        t.release()
        await flow.value
        await m.finishPolling()
        #expect(t.summaryCalls == 1)
        #expect(m.pending.entry?.connectionID == 5)
    }

    @Test("appear reloads and watches again after the screen was left")
    func appearAgain() async throws {
        let t = SummarySequence([summaryJSON(syncing: true), summaryJSON(syncing: false, lastUpdate: "x")])
        let m = try model(t)
        m.disappear()
        m.appear()
        await m.finishPolling()
        #expect(t.summaryCalls == 2)
    }

    @Test("two screens watch: one leaving does not stop the polling the other started (#123)")
    func secondViewerKeepsPolling() async throws {
        let t = SummarySequence([summaryJSON(syncing: true)])
        let pauses = Pauses()
        let m = try model(t, pauses: pauses, maxPolls: 3)
        m.appear()  // Banks
        m.appear()  // the bank screen, appearing before Banks disappears
        m.disappear()  // Banks
        await m.finishPolling()
        // At least the full bound: the first appear's poll may pause once before the second appear cancels it.
        #expect(pauses.durations.count >= 3)
        m.disappear()
    }

    @Test("the last screen leaving stops the polling, and a later one starts it again")
    func lastViewerLeavesThenAnotherAppears() async throws {
        let t = SummarySequence([summaryJSON(syncing: true)])
        let pauses = Pauses()
        let m = try model(t, pauses: pauses, maxPolls: 3)
        m.appear()
        m.disappear()
        await m.finishPolling()
        let before = pauses.durations.count
        m.appear()
        await m.finishPolling()
        // The new viewer polls the full bound.
        #expect(pauses.durations.count - before >= 3)
        m.disappear()
    }

    @Test("a disappear with no viewer left stays at none: the next appear still watches")
    func disappearAtZeroStaysAtZero() async throws {
        let t = SummarySequence([summaryJSON(syncing: true)])
        let pauses = Pauses()
        let m = try model(t, pauses: pauses, maxPolls: 3)
        m.disappear()
        m.disappear()
        m.disappear()
        m.appear()
        // One viewer, one disappear: nothing is left watching.
        m.disappear()
        await m.finishPolling()
        let before = pauses.durations.count
        m.appear()
        await m.finishPolling()
        #expect(pauses.durations.count - before >= 3)
        m.disappear()
    }

    @Test("an older load that lands last is dropped")
    func olderLoadDropped() async throws {
        let t = SummarySequence([
            summaryJSON(syncing: false, lastUpdate: "x", id: 1), summaryJSON(syncing: false, lastUpdate: "x", id: 2),
        ])
        let m = try model(t)
        t.hold = true
        let older = Task { await m.load() }
        while t.heldCalls == 0 { await Task.yield() }
        t.hold = false
        await m.load()
        #expect(m.connections.map(\.id) == [2])
        t.release()
        await older.value
        #expect(m.connections.map(\.id) == [2])
        #expect(!m.isLoading)
    }

    @Test("a plain refresh settles the pending add without waiting for a poll tick")
    func refreshSettles() async throws {
        let t = SummarySequence([summaryJSON(syncing: false, lastUpdate: "x", id: 5)])
        let m = try model(t)
        m.pending.begin(connectionID: 5, knownIDs: [])
        await m.refresh()
        #expect(m.pending.entry == nil)
        #expect(m.connections.map(\.id) == [5])
    }

    @Test("a reconnect when the backend is down says so: the reload failure is shown, not swallowed")
    func reconnectBackendDown() async throws {
        let t = SummarySequence(["unused"])
        t.failSummary = true
        let m = try model(t)
        await m.run(.reconnect(connectionID: 8)) { _ in .callback(URL(string: "patrimoine://powens-callback")!) }
        #expect(m.notice == .error("Backend unreachable."))
    }

    @Test("an add that does not complete never polls")
    func notCompletedNoPoll() async throws {
        let t = SummarySequence([summaryJSON(syncing: true)])
        let m = try model(t)
        await m.run(.connect) { _ in .cancelled }
        await m.finishPolling()
        #expect(t.summaryCalls == 0)
    }
}
