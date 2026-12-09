import Foundation
import Testing

@testable import WealthCore

final class MemoryCache: SummaryCache, @unchecked Sendable {
    var stored: CachedSummary?
    init(_ stored: CachedSummary? = nil) { self.stored = stored }
    func load() -> CachedSummary? { stored }
    func save(_ value: CachedSummary) { stored = value }
}

private let sample = try! Summary.decode(
    Data(
        #"{"net_worth": {"EUR": 1234.57}, "accounts": 2, "last_webhook_at": "2026-12-07T15:15:16+00:00", "connections": [{"id": 3, "state": "SCARequired"}]}"#
            .utf8))

private final class OneReply: Transport, @unchecked Sendable {
    let reply: Result<HTTPReply, APIError>
    init(_ reply: Result<HTTPReply, APIError>) { self.reply = reply }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply { try reply.get() }
}

@MainActor
private func model(_ reply: Result<HTTPReply, APIError>, cache: MemoryCache) throws -> SummaryModel {
    SummaryModel(
        client: APIClient(
            baseURL: try BackendURL("https://wealth.example.com"), transport: OneReply(reply), hasIdentity: { true }),
        cache: cache, locale: Locale(identifier: "en_US"), now: { Date(timeIntervalSince1970: 1_796_660_116) })
}

@Suite("Summary cache")
@MainActor
struct SummaryCacheTests {
    @Test("a cached summary is on screen at launch, before any network call")
    func showsCache() throws {
        let m = try model(.failure(.unreachable), cache: MemoryCache(CachedSummary(summary: sample, fetchedAt: .now)))
        #expect(m.presentation?.totals.first?.text == "€1,234.57")
    }

    @Test("offline at launch: the cached values stay, with the banner saying so")
    func offline() async throws {
        let m = try model(.failure(.unreachable), cache: MemoryCache(CachedSummary(summary: sample, fetchedAt: .now)))
        await m.refresh()
        #expect(m.presentation != nil && m.banner == "Backend unreachable. Showing the last values.")
    }

    @Test("a successful refresh is written to the cache")
    func saves() async throws {
        let cache = MemoryCache()
        let body = try JSONEncoder().encode(sample)
        let m = try model(.success(HTTPReply(status: 200, body: body)), cache: cache)
        await m.refresh()
        #expect(cache.stored?.summary == sample)
        #expect(cache.stored?.fetchedAt == Date(timeIntervalSince1970: 1_796_660_116))
    }

    @Test("a summary survives encoding with the backend's field names")
    func roundTrip() throws {
        let data = try JSONEncoder().encode(sample)
        #expect(try Summary.decode(data) == sample)
        #expect(String(decoding: data, as: UTF8.self).contains("last_webhook_at"))
    }
}

@Suite("File summary cache")
struct FileSummaryCacheTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("save then load gives the same value")
    func roundTrip() throws {
        let cache = FileSummaryCache(directory: try directory())
        #expect(cache.load() == nil)
        let value = CachedSummary(summary: sample, fetchedAt: Date(timeIntervalSince1970: 1_796_660_116))
        cache.save(value)
        #expect(cache.load() == value)
    }

    @Test("an unreadable file is a cache miss, and is removed")
    func corrupt() throws {
        let dir = try directory()
        let cache = FileSummaryCache(directory: dir)
        try Data("not json".utf8).write(to: cache.fileURL)
        #expect(cache.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: cache.fileURL.path))
    }

    @Test("clear removes the file")
    func clear() throws {
        let cache = FileSummaryCache(directory: try directory())
        cache.save(CachedSummary(summary: sample, fetchedAt: .now))
        cache.clear()
        #expect(cache.load() == nil)
    }
}
