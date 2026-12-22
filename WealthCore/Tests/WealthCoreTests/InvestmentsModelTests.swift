import Foundation
import Testing

@testable import WealthCore

/// Answers each route from a script, in order per route.
private final class RoutedTransport: Transport, @unchecked Sendable {
    @Guarded var replies: [String: [Result<HTTPReply, APIError>]]
    @Guarded var paths: [String] = []
    init(_ replies: [String: [Result<HTTPReply, APIError>]]) { self.replies = replies }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        let path = request.url.path
        paths.append(path)
        let next = $replies.withLock { $0[path]?.isEmpty == false ? $0[path]?.removeFirst() : nil }
        guard let reply = next else { throw .server(route: path, status: 404) }
        return try reply.get()
    }
}

/// In-memory store that can refuse to save.
private final class MemoryStore: ClassificationStore, @unchecked Sendable {
    var saved: ClassificationOverrides
    var accepts = true
    init(_ initial: ClassificationOverrides = ClassificationOverrides()) { saved = initial }
    /// False: the stored overrides exist and cannot be read.
    var readable = true
    func load() -> ClassificationOverrides? { readable ? saved : nil }
    func save(_ overrides: ClassificationOverrides) -> Bool {
        if accepts { saved = overrides }
        return accepts
    }
}

/// Holds its very first call until `release()`, then answers it with empty lists; every later call is answered at
/// once with the full fixtures.
private final class GatedTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?
    private var isHeld = false

    func waitForHeldCall() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isHeld {
                lock.unlock()
                continuation.resume()
            } else {
                heldWaiter = continuation
                lock.unlock()
            }
        }
    }

    func release() {
        lock.lock()
        let continuation = held
        held = nil
        lock.unlock()
        continuation?.resume()
    }

    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        let isFirst = lock.withLock {
            calls += 1
            return calls == 1
        }
        let key = request.url.path == "/api/accounts" ? "accounts" : "investments"
        if isFirst {
            await withCheckedContinuation { continuation in
                lock.lock()
                held = continuation
                isHeld = true
                let waiter = heldWaiter
                heldWaiter = nil
                lock.unlock()
                waiter?.resume()
            }
            return HTTPReply(status: 200, body: Data(#"{"\#(key)": []}"#.utf8))
        }
        let array = key == "accounts" ? portfolioAccountsJSON : portfolioInvestmentsJSON
        return HTTPReply(status: 200, body: Data(#"{"\#(key)": \#(array)}"#.utf8))
    }
}

private func ok(_ key: String, _ array: String) -> Result<HTTPReply, APIError> {
    .success(HTTPReply(status: 200, body: Data(#"{"\#(key)": \#(array)}"#.utf8)))
}
private let accountsOK = ok("accounts", portfolioAccountsJSON)
private let investmentsOK = ok("investments", portfolioInvestmentsJSON)

@MainActor
private func model(_ transport: RoutedTransport, store: MemoryStore = MemoryStore()) throws -> InvestmentsModel {
    InvestmentsModel(
        client: APIClient(
            baseURL: try BackendURL("https://wealth.example.com"), transport: transport, hasIdentity: { true }),
        store: store)
}

@Suite("Investments model")
@MainActor
struct InvestmentsModelTests {
    @Test("a refresh reads the accounts and the positions and builds the portfolio")
    func loads() async throws {
        let transport = RoutedTransport(["/api/accounts": [accountsOK], "/api/investments": [investmentsOK]])
        let m = try model(transport)
        #expect(m.portfolio == nil && !m.isLoading && m.banner == nil)
        await m.refresh()
        #expect(transport.paths.sorted() == ["/api/accounts", "/api/investments"])
        #expect(m.portfolio?.allocations.first?.total == 23700)
        #expect(m.portfolio?.toClassifyCount == 4)
        #expect(m.error == nil && !m.isLoading && m.banner == nil)
    }

    @Test("the stored overrides apply from the first load")
    func storedOverrides() async throws {
        var overrides = ClassificationOverrides()
        overrides.setAssetClass(.equities, forInvestment: 32)
        let m = try model(
            RoutedTransport(["/api/accounts": [accountsOK], "/api/investments": [investmentsOK]]),
            store: MemoryStore(overrides))
        await m.refresh()
        #expect(m.portfolio?.toClassifyCount == 3)
    }

    @Test("a failed refresh keeps the last values and says so")
    func keepsLastValues() async throws {
        let m = try model(
            RoutedTransport([
                "/api/accounts": [accountsOK, .failure(.unreachable)], "/api/investments": [investmentsOK],
            ]))
        await m.refresh()
        await m.refresh()
        #expect(m.portfolio?.allocations.first?.total == 23700)
        #expect(m.error == .unreachable)
        #expect(m.banner == "Backend unreachable. Showing the last values.")
    }

    @Test("one of the two calls failing keeps the previous portfolio whole")
    func noHalfPortfolio() async throws {
        let empty = ok("investments", "[]")
        let m = try model(
            RoutedTransport([
                "/api/accounts": [accountsOK, ok("accounts", "[]")],
                "/api/investments": [empty, .failure(.badResponse(route: "/api/investments"))],
            ]))
        await m.refresh()
        let first = m.portfolio
        await m.refresh()
        #expect(m.portfolio == first && first != nil)
        #expect(m.error == .badResponse(route: "/api/investments"))
    }

    @Test("a first load that fails shows the error, nothing else")
    func firstLoadFails() async throws {
        let m = try model(RoutedTransport(["/api/accounts": [.failure(.certificateRefused)]]))
        await m.refresh()
        #expect(m.portfolio == nil && m.error == .certificateRefused)
        #expect(m.banner == "The backend refused this iPhone's certificate. Import a valid .p12.")
    }

    @Test("a cancelled refresh changes nothing; the next success clears the error")
    func cancelledThenSuccess() async throws {
        let m = try model(
            RoutedTransport([
                "/api/accounts": [.failure(.timedOut), .failure(.cancelled), accountsOK],
                "/api/investments": [investmentsOK],
            ]))
        await m.refresh()
        #expect(m.error == .timedOut && m.banner == "The backend did not answer in time.")
        await m.refresh()
        #expect(m.error == .timedOut)
        await m.refresh()
        #expect(m.error == nil && m.portfolio != nil)
    }

    @Test("an override is saved and applied at once, without a network call")
    func overrides() async throws {
        let transport = RoutedTransport(["/api/accounts": [accountsOK], "/api/investments": [investmentsOK]])
        let store = MemoryStore()
        let m = try model(transport, store: store)
        await m.refresh()
        let line = try #require(m.portfolio?.linesToClassify.first { $0.id == "i32" })
        m.setAssetClass(.equities, for: line)
        #expect(m.portfolio?.linesToClassify.map(\.id) == ["i34", "i91"])
        #expect(store.saved.assetClass(ofInvestment: 32) == .equities)

        let account = try #require(m.portfolio?.accountsToClassify.first)
        m.setEnvelope(.crowdlending, for: account)
        #expect(store.saved.envelope(ofAccount: 6) == .crowdlending)
        let accountLine = try #require(m.portfolio?.linesToClassify.first { $0.id == "a6" })
        m.setAssetClass(.other, for: accountLine)
        #expect(store.saved.assetClass(ofAccount: 6) == .other)
        #expect(m.portfolio?.toClassifyCount == 2)
        #expect(transport.paths.count == 2 && !m.saveFailed)

        // Back to automatic.
        m.setAssetClass(nil, for: line)
        #expect(store.saved.assetClass(ofInvestment: 32) == nil && m.portfolio?.toClassifyCount == 3)
    }

    @Test("an override that cannot be saved still applies for the session and is reported")
    func saveFails() async throws {
        let store = MemoryStore()
        store.accepts = false
        let m = try model(
            RoutedTransport(["/api/accounts": [accountsOK], "/api/investments": [investmentsOK]]), store: store)
        await m.refresh()
        let line = try #require(m.portfolio?.linesToClassify.first)
        m.setAssetClass(.bonds, for: line)
        #expect(m.saveFailed && m.portfolio?.toClassifyCount == 3)
        #expect(m.banner == "Your change could not be saved on this iPhone. It will be lost when the app closes.")
        store.accepts = true
        m.setAssetClass(.equities, for: line)
        #expect(!m.saveFailed && m.banner == nil && store.saved.assetClass(ofInvestment: 32) == .equities)
    }

    @Test("stored overrides that cannot be read are never overwritten; changes are saved once they can be read")
    func unreadableStore() async throws {
        var stored = ClassificationOverrides()
        stored.setEnvelope(.realEstate, forAccount: 6)
        let store = MemoryStore(stored)
        store.readable = false
        let m = try model(
            RoutedTransport(["/api/accounts": [accountsOK], "/api/investments": [investmentsOK]]), store: store)
        await m.refresh()
        let line = try #require(m.portfolio?.linesToClassify.first { $0.id == "i32" })
        m.setAssetClass(.equities, for: line)
        // Applied for the session, reported, and the stored choices are untouched.
        #expect(m.portfolio?.linesToClassify.contains { $0.id == "i32" } == false)
        #expect(m.saveFailed && store.saved == stored)

        // The store becomes readable: the next change is merged into what was stored, with the earlier one.
        store.readable = true
        let other = try #require(m.portfolio?.linesToClassify.first { $0.id == "i34" })
        m.setAssetClass(.bonds, for: other)
        #expect(!m.saveFailed)
        #expect(store.saved.envelope(ofAccount: 6) == .realEstate)
        #expect(store.saved.assetClass(ofInvestment: 32) == .equities)
        #expect(store.saved.assetClass(ofInvestment: 34) == .bonds)
        #expect(m.portfolio?.accountsToClassify.isEmpty == true)
    }

    @Test("stored overrides that cannot be read are said so, and read again at each refresh until they can be")
    func unreadableStoreIsReadAgain() async throws {
        var stored = ClassificationOverrides()
        stored.setEnvelope(.realEstate, forAccount: 6)
        let store = MemoryStore(stored)
        store.readable = false
        let m = try model(
            RoutedTransport([
                "/api/accounts": [accountsOK, accountsOK], "/api/investments": [investmentsOK, investmentsOK],
            ]), store: store)
        let unreadable =
            "Your saved classification could not be read. Showing the default classes; "
            + "changes are kept until the app closes."
        // Said before the first load and after it, without any change made.
        #expect(m.overridesUnreadable && m.banner == unreadable)
        await m.refresh()
        #expect(m.overridesUnreadable && m.banner == unreadable && !m.saveFailed)
        #expect(m.portfolio?.accountsToClassify.map(\.accountID) == [6])
        let line = try #require(m.portfolio?.linesToClassify.first { $0.id == "i32" })
        m.setAssetClass(.equities, for: line)
        #expect(m.banner == unreadable && store.saved == stored)

        // Readable again: the refresh applies what was stored, then the session's change, and saves the whole.
        store.readable = true
        await m.refresh()
        #expect(!m.overridesUnreadable && !m.saveFailed && m.banner == nil)
        #expect(m.portfolio?.accountsToClassify.isEmpty == true)
        #expect(m.portfolio?.linesToClassify.contains { $0.id == "i32" } == false)
        #expect(store.saved.envelope(ofAccount: 6) == .realEstate)
        #expect(store.saved.assetClass(ofInvestment: 32) == .equities)
    }

    @Test("overrides that become readable apply to the values on screen even when the refresh itself fails")
    func unreadableStoreThenFailedRefresh() async throws {
        var stored = ClassificationOverrides()
        stored.setEnvelope(.realEstate, forAccount: 6)
        let store = MemoryStore(stored)
        store.readable = false
        let m = try model(
            RoutedTransport([
                "/api/accounts": [accountsOK, .failure(.unreachable)], "/api/investments": [investmentsOK],
            ]), store: store)
        await m.refresh()
        #expect(m.portfolio?.accountsToClassify.map(\.accountID) == [6])
        store.readable = true
        await m.refresh()
        #expect(m.error == .unreachable && !m.overridesUnreadable)
        #expect(m.portfolio?.accountsToClassify.isEmpty == true)
        #expect(m.banner == "Backend unreachable. Showing the last values.")
        // Nothing was changed in the session: nothing to write.
        #expect(store.saved == stored && !m.saveFailed)
    }

    @Test("a save that fails when the overrides become readable is reported, and nothing stored is lost")
    func unreadableStoreThenSaveFails() async throws {
        var stored = ClassificationOverrides()
        stored.setEnvelope(.realEstate, forAccount: 6)
        let store = MemoryStore(stored)
        store.readable = false
        let m = try model(
            RoutedTransport([
                "/api/accounts": [accountsOK, accountsOK], "/api/investments": [investmentsOK, investmentsOK],
            ]), store: store)
        await m.refresh()
        let line = try #require(m.portfolio?.linesToClassify.first { $0.id == "i32" })
        m.setAssetClass(.equities, for: line)
        store.readable = true
        store.accepts = false
        await m.refresh()
        #expect(!m.overridesUnreadable && m.saveFailed && store.saved == stored)
        #expect(m.banner == "Your change could not be saved on this iPhone. It will be lost when the app closes.")
        #expect(m.portfolio?.linesToClassify.contains { $0.id == "i32" } == false)
    }

    @Test("two refreshes at once: the one started last decides, even when the first one answers last")
    func overlappingRefreshes() async throws {
        let transport = GatedTransport()
        let m = InvestmentsModel(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"), transport: transport, hasIdentity: { true }),
            store: MemoryStore())
        // First refresh: held at its first call.
        let first = Task { await m.refresh() }
        await transport.waitForHeldCall()
        // Second refresh: answered at once with the full data.
        await m.refresh()
        #expect(m.portfolio?.allocations.first?.total == 23700)
        // The first one is released with older, empty data: it must not replace the newer portfolio.
        transport.release()
        await first.value
        #expect(m.portfolio?.allocations.first?.total == 23700)
        #expect(!m.isLoading && m.error == nil)
    }

    @Test("the unknown account has no envelope to set")
    func orphanEnvelope() async throws {
        let store = MemoryStore()
        let m = try model(
            RoutedTransport(["/api/accounts": [accountsOK], "/api/investments": [investmentsOK]]), store: store)
        await m.refresh()
        let unknown = try #require(m.portfolio?.accounts.last)
        m.setEnvelope(.pea, for: unknown)
        #expect(store.saved == ClassificationOverrides() && unknown.accountID == nil)
    }
}
