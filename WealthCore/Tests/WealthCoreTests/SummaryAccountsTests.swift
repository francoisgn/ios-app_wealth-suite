import Foundation
import Testing

@testable import WealthCore

/// Routes by path: one answer for `/api/summary`, one for `/api/accounts`; records the calls.
private final class Routes: Transport, @unchecked Sendable {
    var summary: Result<HTTPReply, APIError>
    var accounts: Result<HTTPReply, APIError>
    var paths: [String] = []
    init(summary: Result<HTTPReply, APIError> = .success(ok(summaryJSON)), accounts: Result<HTTPReply, APIError>) {
        self.summary = summary
        self.accounts = accounts
    }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        paths.append(request.url.path)
        return try (request.url.path == "/api/accounts" ? accounts : summary).get()
    }
}

private func ok(_ json: String) -> HTTPReply { HTTPReply(status: 200, body: Data(json.utf8)) }

// The backend says EUR 100 and one account; the phone's rows are the truth the screen must follow.
private let summaryJSON =
    #"{"net_worth": {"EUR": 100}, "accounts": 1, "last_webhook_at": "2026-12-07T15:15:16+00:00", "connections": []}"#
private let twoAccounts = ok(
    #"{"accounts": [{"id": 1, "balance": 150.25, "currency": "EUR"}, {"id": 2, "balance": 9, "currency": "USD"}, {"id": 3, "balance": 500, "currency": "EUR", "disabled": true}]}"#
)
private let matchingAccounts = ok(#"{"accounts": [{"id": 1, "balance": 100, "currency": "EUR"}]}"#)
private let now = Date(timeIntervalSince1970: 1_796_660_116)

private final class Cache: SummaryCache, @unchecked Sendable {
    var stored: CachedSummary?
    init(_ stored: CachedSummary? = nil) { self.stored = stored }
    func load() -> CachedSummary? { stored }
    func save(_ value: CachedSummary) { stored = value }
}

private final class Log: @unchecked Sendable {
    var lines: [String] = []
}

@MainActor
private func model(_ t: Routes, cache: Cache? = nil, log: Log = Log()) throws -> SummaryModel {
    SummaryModel(
        client: APIClient(baseURL: try BackendURL("https://wealth.example.com"), transport: t, hasIdentity: { true }),
        cache: cache, locale: Locale(identifier: "en_US"), now: { now }, onMismatch: { log.lines.append($0) })
}

private let unavailable =
    "Accounts are unavailable: these totals come from the backend and have not been checked. Retrying at the next refresh."

@Suite("Summary model: totals computed on the phone (#19)")
@MainActor
struct SummaryAccountsTests {
    @Test("the totals and the account count come from the accounts, not from /api/summary")
    func phoneTotals() async throws {
        let t = Routes(accounts: .success(twoAccounts))
        let m = try model(t)
        await m.refresh()
        #expect(m.presentation?.totals.map(\.text) == ["€150.25", "$9.00"])
        #expect(m.presentation?.accounts == 2)  // the disabled one is left out
        #expect(m.presentation?.totalsNotice == nil && m.error == nil)
        #expect(t.paths == ["/api/summary", "/api/accounts"])
    }

    @Test("a refresh writes the accounts to the cache with the summary")
    func cachesAccounts() async throws {
        let cache = Cache()
        try await model(Routes(accounts: .success(twoAccounts)), cache: cache).refresh()
        #expect(cache.stored?.accounts?.map(\.id) == [1, 2, 3])
        #expect(cache.stored?.summary.accounts == 1)
    }

    @Test("at launch the cached accounts give the totals before any network call")
    func launchFromCache() throws {
        let summary = try Summary.decode(Data(summaryJSON.utf8))
        let rows = try JSONDecoder().decode(AccountRows.self, from: twoAccounts.body).accounts
        let m = try model(
            Routes(accounts: .failure(.unreachable)),
            cache: Cache(CachedSummary(summary: summary, fetchedAt: now, accounts: rows)))
        #expect(m.presentation?.totals.map(\.text) == ["€150.25", "$9.00"])
    }

    @Test("accounts unreachable: the totals come from the cached accounts, no notice, no error")
    func cachedAccountsWhenUnreachable() async throws {
        let cache = Cache()
        let t = Routes(accounts: .success(twoAccounts))
        let m = try model(t, cache: cache)
        await m.refresh()
        t.accounts = .failure(.unreachable)
        await m.refresh()
        #expect(m.presentation?.totals.map(\.text) == ["€150.25", "$9.00"])
        #expect(m.presentation?.totalsNotice == nil && m.error == nil)
        #expect(cache.stored?.accounts?.map(\.id) == [1, 2, 3])  // the cached accounts are kept, not erased
    }

    @Test("summary.accounts-fallback: no cached accounts, accounts fail: backend totals and a line saying so")
    func fallback() async throws {
        let t = Routes(accounts: .failure(.timedOut))
        let m = try model(t)
        await m.refresh()
        #expect(m.presentation?.totals.map(\.text) == ["€100.00"])
        #expect(m.presentation?.accounts == 1)
        #expect(m.presentation?.totalsNotice == unavailable)
        #expect(m.error == nil)
    }

    @Test("the fallback retries at the next refresh and the line goes away")
    func fallbackRetries() async throws {
        let t = Routes(accounts: .failure(.unreachable))
        let m = try model(t)
        await m.refresh()
        #expect(m.presentation?.totalsNotice != nil)
        t.accounts = .success(twoAccounts)
        await m.refresh()
        #expect(m.presentation?.totalsNotice == nil && m.presentation?.accounts == 2)
        #expect(t.paths == ["/api/summary", "/api/accounts", "/api/summary", "/api/accounts"])
    }

    @Test("an answer for /api/accounts the app cannot read counts as unavailable")
    func unreadable() async throws {
        let m = try model(Routes(accounts: .success(ok(#"{"nope": 1}"#))))
        await m.refresh()
        #expect(m.presentation?.totalsNotice == unavailable && m.error == nil)
    }

    @Test("summary fails: the last values and the error, accounts are not asked")
    func summaryFails() async throws {
        let t = Routes(summary: .failure(.unreachable), accounts: .success(twoAccounts))
        let m = try model(t)
        await m.refresh()
        #expect(m.presentation == nil && m.error == .unreachable && t.paths == ["/api/summary"])
    }

    @Test("a cancelled accounts call changes nothing")
    func cancelled() async throws {
        let t = Routes(accounts: .success(twoAccounts))
        let m = try model(t)
        await m.refresh()
        t.accounts = .failure(.cancelled)
        await m.refresh()
        #expect(m.presentation?.totals.map(\.text) == ["€150.25", "$9.00"] && m.error == nil && !m.isLoading)
    }

    @Test("a refresh that finishes after the setup changed shows and caches nothing")
    func stale() async throws {
        let cache = Cache()
        let m = SummaryModel(
            client: APIClient(
                baseURL: try BackendURL("https://wealth.example.com"),
                transport: Routes(accounts: .success(twoAccounts)), hasIdentity: { true }),
            cache: cache, locale: Locale(identifier: "en_US"), now: { now }, isCurrent: { false })
        await m.refresh()
        #expect(m.presentation == nil && cache.stored == nil)
    }

    #if DEBUG
        @Test("a difference with /api/summary is logged, without any amount; nothing is shown")
        func mismatchLog() async throws {
            let log = Log()
            let m = try model(Routes(accounts: .success(twoAccounts)), log: log)
            await m.refresh()
            #expect(log.lines.count == 1)
            #expect(
                log.lines.first
                    == "Totals on the device differ from /api/summary: accounts 2 vs 1, currencies EUR, USD vs EUR")
            #expect(m.presentation?.totalsNotice == nil && m.error == nil)
        }

        @Test("same totals on both sides: nothing logged")
        func noLogWhenSame() async throws {
            let log = Log()
            try await model(Routes(accounts: .success(matchingAccounts)), log: log).refresh()
            #expect(log.lines.isEmpty)
        }

        @Test("nothing is logged when the accounts are unavailable (nothing to compare)")
        func noLogOnFallback() async throws {
            let log = Log()
            try await model(Routes(accounts: .failure(.unreachable)), log: log).refresh()
            #expect(log.lines.isEmpty)
        }
    #endif
}

private struct AccountRows: Decodable { let accounts: [Account] }

@Suite("Cached accounts")
struct CachedAccountsTests {
    @Test("an old cache file without accounts still loads")
    func oldFormat() throws {
        let summary = try Summary.decode(Data(summaryJSON.utf8))
        let old = try JSONEncoder().encode(CachedSummary(summary: summary, fetchedAt: now))
        let json = try #require(String(data: old, encoding: .utf8))
        #expect(!json.contains("accounts\":["))  // no accounts array was written
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let value = try decoder.decode(
            CachedSummary.self, from: Data(#"{"summary": \#(summaryJSON), "fetchedAt": "2026-12-07T16:15:16Z"}"#.utf8))
        #expect(value.accounts == nil)
    }

    @Test("accounts survive the file cache, balances to the cent")
    func roundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cache = FileSummaryCache(directory: dir)
        let rows = try JSONDecoder().decode(AccountRows.self, from: twoAccounts.body).accounts
        let value = CachedSummary(
            summary: try Summary.decode(Data(summaryJSON.utf8)), fetchedAt: Date(timeIntervalSince1970: 1_796_660_116),
            accounts: rows)
        cache.save(value)
        #expect(cache.load() == value)
        #expect(cache.load()?.accounts?.first?.balance == Decimal(string: "150.25"))
    }
}

@Suite("AccountTotals.mismatchDescription")
struct MismatchDescriptionTests {
    @Test("nil when the totals match; counts and currency codes, never amounts, when they do not")
    func description() throws {
        let rows = try JSONDecoder().decode(AccountRows.self, from: twoAccounts.body).accounts
        let totals = AccountTotals(rows)
        let same = try Summary.decode(
            Data(
                #"{"net_worth": {"EUR": 150.25, "USD": 9}, "accounts": 2, "last_webhook_at": null, "connections": []}"#
                    .utf8))
        #expect(totals.mismatchDescription(same) == nil)
        let other = try Summary.decode(Data(summaryJSON.utf8))
        let text = try #require(totals.mismatchDescription(other))
        #expect(text == "Totals on the device differ from /api/summary: accounts 2 vs 1, currencies EUR, USD vs EUR")
        #expect(!text.contains("150") && !text.contains("100"))
    }
}
