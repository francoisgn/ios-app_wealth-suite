import Foundation
import Testing

@testable import WealthCore

/// Answers each route from a script, in order per route.
private final class RoutedTransport: Transport, @unchecked Sendable {
    var replies: [String: [Result<HTTPReply, APIError>]]
    var paths: [String] = []
    init(_ replies: [String: [Result<HTTPReply, APIError>]]) { self.replies = replies }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        let path = request.url.path
        paths.append(path)
        guard var queue = replies[path], !queue.isEmpty else { throw .server(route: path, status: 404) }
        let reply = queue.removeFirst()
        replies[path] = queue
        return try reply.get()
    }
}

/// In-memory store that can refuse to save.
private final class MemoryStore: ClassificationStore, @unchecked Sendable {
    var saved: ClassificationOverrides
    var accepts = true
    init(_ initial: ClassificationOverrides = ClassificationOverrides()) { saved = initial }
    func load() -> ClassificationOverrides { saved }
    func save(_ overrides: ClassificationOverrides) -> Bool {
        if accepts { saved = overrides }
        return accepts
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
