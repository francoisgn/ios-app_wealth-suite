import Foundation
import Testing

@testable import WealthCore

/// The routes the investments and history screens read, with a history route that can be missing, fail or be held.
private final class EntriesBackend: Transport, @unchecked Sendable {
    @Guarded var historyStatus = 200
    @Guarded var historyCalls = 0
    @Guarded var summaryCalls = 0
    /// How many summary answers still report a connection as syncing (the summary polls meanwhile).
    @Guarded var syncingAnswers = 0
    /// When set, the next answer of this route is delivered only after `release()`.
    @Guarded var hold: String?
    /// The held call then fails instead of answering.
    @Guarded var failsOnceReleased = false
    @Guarded private var held: CheckedContinuation<Void, Never>?
    var isHolding: Bool { held != nil }
    func release() {
        held?.resume()
        held = nil
    }

    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        let path = request.url.path
        let reply = answer(path)
        if hold == path {
            hold = nil
            await withCheckedContinuation { held = $0 }
            if failsOnceReleased { throw .unreachable }
        }
        return reply
    }

    private func answer(_ path: String) -> HTTPReply {
        func ok(_ body: String) -> HTTPReply { HTTPReply(status: 200, body: Data(body.utf8)) }
        switch path {
        case "/api/summary":
            summaryCalls += 1
            let syncing = syncingAnswers > 0
            if syncing { syncingAnswers -= 1 }
            return ok(
                #"""
                {"net_worth": {"EUR": 10}, "accounts": 1, "last_webhook_at": null,
                "connections": [{"id": 5, "connector": "Bank", "state": null, "syncing": \#(syncing)}]}
                """#)
        case "/api/accounts": return ok(#"{"accounts": \#(portfolioAccountsJSON)}"#)
        case "/api/investments": return ok(#"{"investments": \#(portfolioInvestmentsJSON)}"#)
        case "/api/transactions/feed": return ok(#"{"rows": [], "next": 0, "more": false, "latest": 0}"#)
        case "/api/balances/history":
            historyCalls += 1
            guard historyStatus == 200 else { return HTTPReply(status: historyStatus, body: Data()) }
            return ok(
                #"""
                {"rows": [{"seq": 1, "id_account": 1, "observed_at": "2026-12-01T08:00:00+00:00", "balance": 1000,
                "currency": "EUR", "type": "checking", "disabled": false}], "next": 1, "more": false, "latest": 1}
                """#)
        default: return HTTPReply(status: 404, body: Data())
        }
    }
}

/// The setup the session was built for: changed while an answer is in flight.
@MainActor
private final class Setup {
    var isCurrent = true
}

private let kept = StoredBalanceHistory(cursor: 1, rows: [observation(1, at: "2026-12-01T08:00:00+00:00", 1000)])

@MainActor
@Suite("Summary entries: investments and net worth history (#32, #16)", .timeLimit(.minutes(1)))
struct SummaryEntriesTests {
    private func session(
        _ backend: EntriesBackend, classification: any ClassificationStore = InMemoryClassificationStore(),
        history: any BalanceHistoryStore = InMemoryBalanceHistoryStore(), setup: Setup = Setup()
    ) throws -> WealthSession {
        WealthSession(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"), transport: backend, hasIdentity: { true }),
            orderStore: MemoryOrderStore(), editQueueStore: InMemoryEditQueueStore(),
            classificationStore: classification, historyStore: history,
            spendingScopeStore: InMemoryAnalysisScopeStore(),
            locale: Locale(identifier: "en_US"), now: { historyInstant("2026-12-08T12:00:00+00:00") },
            isCurrent: { setup.isCurrent },
            // Long enough for what a poll started to be answered before the next one.
            pause: { _ in for _ in 0..<200 { await Task.yield() } })
    }

    /// Lets the tasks a summary refresh starts reach `condition`; gives up after a bounded number of turns.
    private func settle(until condition: () -> Bool) async {
        for _ in 0..<5_000 where !condition() { await Task.yield() }
    }

    @Test("a correction made in one session is applied by the next one over the same folder")
    func correctionSurvivesARelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "agent-entries-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try session(EntriesBackend(), classification: FileClassificationStore(directory: directory))
        await first.investments.refresh()
        let account = try #require(first.investments.portfolio?.envelopes.flatMap(\.accounts).first)
        let id = try #require(account.accountID)
        #expect(account.envelope != .crowdlending)
        first.investments.setEnvelope(.crowdlending, for: account)

        let second = try session(EntriesBackend(), classification: FileClassificationStore(directory: directory))
        await second.investments.refresh()
        let again = second.investments.portfolio?.envelopes.flatMap(\.accounts).first { $0.accountID == id }
        #expect(again?.envelope == .crowdlending)
    }

    @Test("the history on the phone is on screen from the session's store, before any request")
    func historyComesFromTheGivenStore() throws {
        let backend = EntriesBackend()
        let session = try session(backend, history: InMemoryBalanceHistoryStore(kept))
        #expect(session.history.history?.latest?.netWorth == 1000)
        #expect(backend.historyCalls == 0)
    }

    @Test("a history answer that lands after the setup changed is dropped and not written back")
    func lateHistoryIsDropped() async throws {
        let (backend, store, setup) = (EntriesBackend(), InMemoryBalanceHistoryStore(), Setup())
        let session = try session(backend, history: store, setup: setup)
        backend.hold = "/api/balances/history"
        let pull = Task { await session.history.refresh() }
        await settle { backend.isHolding }
        try #require(backend.isHolding)
        setup.isCurrent = false
        backend.release()
        await pull.value
        #expect(store.load() == .empty)
        #expect(session.history.history == nil && !session.history.hasSynced && !session.history.isLoading)
    }

    @Test("positions that land after the setup changed are dropped", arguments: ["/api/accounts", "/api/investments"])
    func latePositionsAreDropped(route: String) async throws {
        let (backend, setup) = (EntriesBackend(), Setup())
        let session = try session(backend, setup: setup)
        backend.hold = route
        let refresh = Task { await session.investments.refresh() }
        await settle { backend.isHolding }
        try #require(backend.isHolding)
        setup.isCurrent = false
        backend.release()
        await refresh.value
        #expect(session.investments.portfolio == nil && !session.investments.isLoading)
    }

    @Test("an error that lands after the setup changed is dropped too")
    func lateInvestmentsErrorIsDropped() async throws {
        let (backend, setup) = (EntriesBackend(), Setup())
        let session = try session(backend, setup: setup)
        backend.hold = "/api/accounts"
        backend.failsOnceReleased = true
        let refresh = Task { await session.investments.refresh() }
        await settle { backend.isHolding }
        try #require(backend.isHolding)
        setup.isCurrent = false
        backend.release()
        await refresh.value
        #expect(session.investments.error == nil && session.investments.banner == nil)
    }

    // MARK: The history entry (#16, criterion 6)

    @Test("a backend without the endpoint: the entry never shows, and no screen had to be opened to know it")
    func noEndpointNoEntry() async throws {
        let backend = EntriesBackend()
        backend.historyStatus = 404
        let session = try session(backend)
        #expect(!session.history.isOffered)
        await session.summary.refresh()
        await settle { backend.historyCalls > 0 && !session.history.isLoading }
        #expect(backend.historyCalls == 1)
        #expect(!session.history.isAvailable && !session.history.isOffered)
    }

    @Test("a 404 hides the entry even with a history on the phone")
    func noEndpointHidesAKnownEntry() async throws {
        let backend = EntriesBackend()
        backend.historyStatus = 404
        let session = try session(backend, history: InMemoryBalanceHistoryStore(kept))
        #expect(session.history.isOffered)
        await session.summary.refresh()
        await settle { !session.history.isOffered }
        #expect(!session.history.isOffered)
    }

    @Test("a backend with the endpoint: the entry shows after the summary's refresh, which asks only once")
    func endpointShowsTheEntry() async throws {
        let backend = EntriesBackend()
        let session = try session(backend)
        await session.summary.refresh()
        await settle { session.history.hasSynced }
        #expect(session.history.isOffered)
        await session.summary.refresh()
        await settle { backend.historyCalls > 1 }
        #expect(backend.historyCalls == 1)
    }

    @Test("a backend updated since the 404 brings the entry back at the next summary refresh")
    func updatedBackendBringsTheEntryBack() async throws {
        let backend = EntriesBackend()
        backend.historyStatus = 404
        let session = try session(backend)
        await session.summary.refresh()
        await settle { !session.history.isAvailable }
        try #require(!session.history.isAvailable)
        backend.historyStatus = 200
        await session.summary.refresh()
        await settle { session.history.isOffered }
        #expect(session.history.isOffered)
    }

    @Test("a 404 after an earlier success hides the entry, and the next summary refresh asks again")
    func entryComesBackAfterALateNotFound() async throws {
        let backend = EntriesBackend()
        let session = try session(backend)
        await session.history.refresh()
        try #require(session.history.hasSynced && session.history.isOffered)
        backend.historyStatus = 404
        await session.history.refresh()
        #expect(!session.history.isOffered)
        backend.historyStatus = 200
        await session.summary.refresh()
        await settle { session.history.isOffered }
        #expect(session.history.isOffered)
    }

    @Test("an error after an earlier success is cleared by the next summary refresh, without opening the screen")
    func summaryRefreshRetriesAfterALateError() async throws {
        let backend = EntriesBackend()
        let session = try session(backend)
        await session.history.refresh()
        backend.historyStatus = 500
        await session.history.refresh()
        try #require(session.history.hasSynced && session.history.error != nil)
        backend.historyStatus = 200
        await session.summary.refresh()
        await settle { session.history.error == nil }
        #expect(session.history.error == nil)
    }

    @Test("while the summary polls, a backend without the endpoint is asked once; the user's next refresh asks again")
    func pollingDoesNotAskAgain() async throws {
        let backend = EntriesBackend()
        backend.historyStatus = 404
        backend.syncingAnswers = 4
        let session = try session(backend)
        await session.summary.refreshAndWatch()
        await session.summary.finishPolling()
        await settle { !session.history.isLoading && backend.historyCalls > 1 }
        #expect(backend.summaryCalls == 5)
        #expect(backend.historyCalls == 1)
        #expect(!session.history.isOffered)
        backend.historyStatus = 200
        await session.summary.refresh()
        await settle { session.history.isOffered }
        #expect(session.history.isOffered)
    }

    @Test("while the summary polls, a history route in error is asked once too")
    func pollingDoesNotRepeatAnError() async throws {
        let backend = EntriesBackend()
        backend.historyStatus = 500
        backend.syncingAnswers = 4
        let session = try session(backend)
        await session.summary.refreshAndWatch()
        await session.summary.finishPolling()
        await settle { !session.history.isLoading && backend.historyCalls > 1 }
        #expect(backend.summaryCalls == 5)
        #expect(backend.historyCalls == 1)
        #expect(session.history.isOffered)
    }

    @Test("a poll asks when nothing was answered yet")
    func pollAsksWhenNothingIsKnown() async throws {
        let backend = EntriesBackend()
        let session = try session(backend)
        await session.history.refreshIfUnknown(isPolling: true)
        #expect(backend.historyCalls == 1 && session.history.isOffered)
    }

    @Test("an error that says nothing about the endpoint shows the entry: the screen explains the error")
    func otherErrorShowsTheEntry() async throws {
        let backend = EntriesBackend()
        backend.historyStatus = 500
        let session = try session(backend)
        await session.history.refresh()
        #expect(session.history.isOffered)
        #expect(session.history.banner == "The history could not be loaded.")
    }

    // MARK: A stored classification that cannot be decoded (#32, error behaviours)

    @Test("an undecodable classification file is set aside, and the banner says so until a change is saved")
    func setAsideIsSaid() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "agent-entries-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = FileClassificationStore(directory: directory)
        try Data("not json {".utf8).write(to: store.fileURL)
        let investments = try session(EntriesBackend(), classification: store).investments
        await investments.refresh()
        #expect(!investments.overridesUnreadable)
        #expect(
            investments.banner
                == "Your saved classification could not be read and was set aside. Showing the default classes.")
        let account = try #require(investments.portfolio?.envelopes.flatMap(\.accounts).first)
        investments.setEnvelope(.crowdlending, for: account)
        #expect(investments.banner == nil)
        let aside = directory.appendingPathComponent("classification-overrides.unreadable-1.json")
        #expect(try Data(contentsOf: aside) == Data("not json {".utf8))
    }

    @Test("changes made while the file was locked, saved once it proves undecodable, clear the set-aside banner")
    func queuedChangesClearTheSetAside() async throws {
        let store = LockedThenSetAside()
        let investments = try session(EntriesBackend(), classification: store).investments
        await investments.refresh()
        let account = try #require(investments.portfolio?.envelopes.flatMap(\.accounts).first)
        investments.setEnvelope(.crowdlending, for: account)
        try #require(investments.overridesUnreadable)
        store.isLocked = false
        store.failsToSave = true
        await investments.refresh()
        #expect(
            investments.banner == "Your change could not be saved on this iPhone. It will be lost when the app closes.")
        investments.setEnvelope(.crowdlending, for: account)
        store.failsToSave = false
        investments.setEnvelope(.crowdlending, for: account)
        #expect(investments.banner == nil)

        let working = LockedThenSetAside()
        let other = try session(EntriesBackend(), classification: working).investments
        await other.refresh()
        other.setEnvelope(.crowdlending, for: account)
        working.isLocked = false
        await other.refresh()
        #expect(working.saved != nil)
        #expect(other.banner == nil, "the change is saved and applied: nothing is left to say")
    }
}

/// A classification file the phone cannot read at first (locked), then finds undecodable.
private final class LockedThenSetAside: ClassificationStore, @unchecked Sendable {
    var isLocked = true
    var failsToSave = false
    var saved: ClassificationOverrides?
    func load() -> ClassificationOverrides? { isLocked ? nil : ClassificationOverrides() }
    func read() -> ClassificationRead { isLocked ? .unreadable : .setAside }
    func save(_ overrides: ClassificationOverrides) -> Bool {
        guard !failsToSave else { return false }
        saved = overrides
        return true
    }
}
