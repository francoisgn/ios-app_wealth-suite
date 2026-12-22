import Foundation

@testable import WealthCore

/// The synthetic backend behind a transport whose failures a test chooses (#111).
final class UserDataTransport: Transport, @unchecked Sendable {
    let backend: SyntheticBackend
    /// Every request sent, in order: "GET /api/user-data?after=0…" or "POST /api/edits [ids]".
    private(set) var log: [String] = []
    /// Thrown instead of sending the edits.
    var editsError: APIError?
    /// Answered (with an empty body) instead of the edits' results.
    var editsStatus: Int?
    /// The edits reach the backend, then the reply is lost.
    var losesEditsReply = false
    var readError: APIError?
    var readStatus: Int?
    /// The next reply to this path is held until `release()`; the backend has already handled the request.
    var holdPath: String?
    private var held: CheckedContinuation<Void, Never>?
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
        if isEdits {
            struct Batch: Decodable { let edits: [Edit] }
            let ids = (try? JSONDecoder().decode(Batch.self, from: request.body ?? Data()).edits.map(\.id)) ?? []
            log.append("POST /api/edits \(ids)")
            if let editsError { throw editsError }
            if let editsStatus { return HTTPReply(status: editsStatus, body: Data()) }
        } else {
            log.append("\(request.method) \(path)")
            if path == "/api/user-data" {
                if let readError { throw readError }
                if let readStatus { return HTTPReply(status: readStatus, body: Data()) }
            }
        }
        let reply = backend.reply(to: request)
        if holdPath == path {
            holdPath = nil
            await withCheckedContinuation { held = $0 }
        }
        if isEdits, losesEditsReply { throw .timedOut }
        return reply
    }

    func client() -> APIClient {
        // swift-format-ignore: NeverUseForceTry
        APIClient(baseURL: try! BackendURL("https://wealth.example.com"), transport: self, hasIdentity: { true })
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
    var stored: EditQueue?
    var isReadable = true
    var isWritable = true
    private(set) var saves = 0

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

func loanTypeEdit(_ id: String, _ value: String?, account: Int = 108) -> Edit {
    Edit(
        id: id, kind: "account", item: .number(Decimal(account)), field: "loan_type", op: value == nil ? .clear : .set,
        value: value.map(EditJSONValue.string), madeAt: "2026-12-09T10:00:00Z")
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
