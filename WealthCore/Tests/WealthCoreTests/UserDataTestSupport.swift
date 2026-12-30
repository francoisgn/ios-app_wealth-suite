import Foundation

@testable import WealthCore

/// The synthetic backend behind a transport whose failures a test chooses (#111).
final class UserDataTransport: Transport, @unchecked Sendable {
    let backend: SyntheticBackend
    /// Every request sent, in order: "GET /api/user-data?after=0…" or "POST /api/edits [ids]".
    @Guarded private(set) var log: [String] = []
    /// Thrown instead of sending the edits.
    @Guarded var editsError: APIError?
    /// Answered (with an empty body) instead of the edits' results.
    @Guarded var editsStatus: Int?
    /// Edit ids whose presence makes the whole batch answer this status (a 413, a 400…): nothing is applied.
    @Guarded var refusedBatches: [String: Int] = [:]
    /// Rewrites the reply to the edits, once the backend has applied them.
    @Guarded var rewriteEditsReply: ((String) -> String)?
    /// Every edit is refused for this reason, nothing reaches the backend (one without the kind).
    @Guarded var refusal: String?
    /// The edits reach the backend, then the reply is lost.
    @Guarded var losesEditsReply = false
    @Guarded var readError: APIError?
    /// Thrown for `GET /api/user-data/history`.
    @Guarded var historyError: APIError?
    /// Thrown for `GET /api/balances/history`.
    @Guarded var balancesError: APIError?
    @Guarded var readStatus: Int?
    /// The next reply to this path is held until `release()`; the backend has already handled the request.
    @Guarded var holdPath: String?
    @Guarded private var held: CheckedContinuation<Void, Never>?
    var isHolding: Bool { held != nil }

    init(_ backend: SyntheticBackend = SyntheticBackend(today: LocalDay(iso: "2026-12-09")!, months: 1)) {
        self.backend = backend
    }

    func release() {
        held?.resume()
        held = nil
    }

    var sentBatches: [String] { log.filter { $0.hasPrefix("POST /api/edits") } }

    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        let path = request.url.path
        let isEdits = path == "/api/edits"
        if path == "/api/balances/history", let balancesError { throw balancesError }
        var refusal: Int?
        if isEdits {
            struct Batch: Decodable { let edits: [Edit] }
            let ids = (try? JSONDecoder().decode(Batch.self, from: request.body ?? Data()).edits.map(\.id)) ?? []
            log.append("POST /api/edits \(ids)")
            if let editsError { throw editsError }
            if let editsStatus { return HTTPReply(status: editsStatus, body: Data()) }
            if let reason = self.refusal {
                let results = ids.map { EditResult(id: $0, status: "rejected", reason: reason) }
                return HTTPReply(status: 200, body: (try? JSONEncoder().encode(["results": results])) ?? Data())
            }
            refusal = ids.compactMap { refusedBatches[$0] }.first
        } else {
            log.append("\(request.method) \(path)")
            if path == "/api/user-data/history", let historyError { throw historyError }
            if path == "/api/user-data" {
                if let readError { throw readError }
                if let readStatus { return HTTPReply(status: readStatus, body: Data()) }
            }
        }
        let reply =
            refusal.map { HTTPReply(status: $0, body: Data(#"{"error": "refused"}"#.utf8)) }
            ?? backend.reply(to: request)
        if holdPath == path {
            holdPath = nil
            await withCheckedContinuation { held = $0 }
        }
        if isEdits, losesEditsReply { throw .timedOut }
        if isEdits, refusal == nil, let rewriteEditsReply {
            let text = rewriteEditsReply(String(decoding: reply.body, as: UTF8.self))
            return HTTPReply(status: reply.status, body: Data(text.utf8))
        }
        return reply
    }

    func client(_ address: String = "https://wealth.example.com") -> APIClient {
        // swift-format-ignore: NeverUseForceTry
        APIClient(baseURL: try! BackendURL(address), transport: self, hasIdentity: { true })
    }

    /// Another device of the user writes to the same backend.
    func otherDevice(_ edits: [Edit]) async throws {
        _ = try await APIClient(
            baseURL: BackendURL("https://wealth.example.com"), transport: Direct(backend: backend),
            hasIdentity: { true }
        ).sendEdits(edits)
    }

    private struct Direct: Transport {
        let backend: SyntheticBackend
        func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply { backend.reply(to: request) }
    }
}

/// A queue store whose reads and writes a test can break.
final class ScriptedEditQueueStore: EditQueueStore, @unchecked Sendable {
    struct DiskFull: Error {}
    @Guarded var stored: EditQueue?
    @Guarded var isReadable = true
    @Guarded var isWritable = true
    @Guarded private(set) var saves = 0

    init(_ stored: EditQueue? = nil) { self.stored = stored }

    func load() -> EditQueueLoad {
        guard isReadable else { return .unavailable }
        return stored.map { .loaded($0) } ?? .empty
    }
    func save(_ queue: EditQueue) throws {
        guard isWritable else { throw DiskFull() }
        saves += 1
        stored = queue
    }
    func clear() { stored = nil }
}

func loanTypeEdit(
    _ id: String, _ value: String?, account: Int = 108, madeAt: String = "2026-12-09T10:00:00Z"
) -> Edit {
    Edit(
        id: id, kind: "account", item: .number(Decimal(account)), field: "loan_type", op: value == nil ? .clear : .set,
        value: value.map(EditJSONValue.string), madeAt: madeAt)
}

/// A mirror store whose file a test can lock.
final class ScriptedUserDataStore: UserDataStore, @unchecked Sendable {
    @Guarded var stored: UserDataMirror?
    @Guarded var isReadable = true
    @Guarded var isWritable = true
    @Guarded private(set) var saves = 0

    init(_ stored: UserDataMirror? = nil) { self.stored = stored }

    func load() -> UserDataLoad {
        guard isReadable else { return .unavailable }
        return stored.map { .loaded($0) } ?? .empty
    }
    func save(_ mirror: UserDataMirror) -> Bool {
        guard isWritable else { return false }
        saves += 1
        stored = mirror
        return true
    }
    func clear() { stored = nil }
}

/// Waits for a condition another task makes true, at most a few seconds.
@MainActor
func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<5_000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return condition()
}
