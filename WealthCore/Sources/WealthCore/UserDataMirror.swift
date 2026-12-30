import Foundation

/// What names one value of the user's own data (backend README, `POST /api/edits`): a field of an item of a kind,
/// e.g. `account` 14 `loan_type`, or `category` "food" `data`.
public struct UserDataKey: Hashable, Sendable {
    public let kind: String
    /// An account or transaction id (number), or a client id (text).
    public let item: EditJSONValue
    public let field: String

    public init(kind: String, item: EditJSONValue, field: String) {
        self.kind = kind
        self.item = item
        self.field = field
    }

    init(_ edit: Edit) {
        self.init(kind: edit.kind, item: edit.item, field: edit.field)
    }

    /// nil for a row this version cannot place (no kind, item or field).
    init?(_ row: UserDataRow) {
        guard let kind = row.kind, let item = row.item, let field = row.field else { return nil }
        self.init(kind: kind, item: item, field: field)
    }
}

extension APIClient {
    /// One page of the user's own data changed after `after`, oldest change first (backend README,
    /// `GET /api/user-data`); `UserDataMirror.pull` follows the pages.
    /// - Parameter limit: clamped to the backend's 1...5000; nil lets the backend apply its default (1000).
    public func userData(after: Int = 0, limit: Int? = nil) async throws(APIError) -> UserDataPage {
        var query = [URLQueryItem(name: "after", value: String(max(after, 0)))]
        if let limit { query.append(URLQueryItem(name: "limit", value: String(min(max(limit, 1), 5000)))) }
        return try await fetch(UserDataMirror.route, query: query, as: UserDataPage.self)
    }

    /// Sends one batch of edits, in order (backend README, `POST /api/edits`: at most 500 and 1 MiB); one result per
    /// edit. `EditQueue.flush` makes the batches.
    public func sendEdits(_ edits: [Edit]) async throws(APIError) -> [EditResult] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let body = try? encoder.encode(EditBatch(edits: edits)) else { throw .protocolFailure }
        return try await post(EditQueue.route, body: body, as: EditResults.self).results
    }
}

private struct EditBatch: Encodable { let edits: [Edit] }
private struct EditResults: Decodable { let results: [EditResult] }

/// The phone's copy of the user's own data (#111), kept in step with `GET /api/user-data` by its cursor: the current
/// value of every edited field, whatever its kind. A cleared or deleted one is not kept.
public struct UserDataMirror: Equatable, Sendable {
    static let route = "/api/user-data"
    /// More pages than the user can have edited values (1000 pages of 1000 rows): past it the backend is not
    /// following its contract.
    static let maxPages = 1000

    /// Every change up to it is applied.
    public private(set) var cursor: Int
    /// When the phone last finished a pull; nil before the first one.
    public var syncedAt: Date?
    private var byKey: [UserDataKey: UserDataRow] = [:]

    /// - Parameters: `cursor` and `rows` restore a copy saved earlier.
    public init(cursor: Int = 0, rows: [UserDataRow] = [], syncedAt: Date? = nil) {
        self.cursor = cursor
        self.syncedAt = syncedAt
        apply(rows)
    }

    public subscript(key: UserDataKey) -> UserDataRow? { byKey[key] }

    /// The current values, one row per field, oldest change first: what `CategoryBook`, `AccountAssignments` and
    /// `UserDataModel` read.
    public var rows: [UserDataRow] {
        // A value applied by the phone has no `seq` until it is read back: last, as the latest change.
        byKey.values.sorted { a, b in
            if let first = a.seq, let second = b.seq { return first < second }
            if a.seq != nil || b.seq != nil { return a.seq != nil }
            // Any order will do between those, as long as it is always the same.
            return "\(a.kind ?? "") \(a.item ?? .null)" < "\(b.kind ?? "") \(b.item ?? .null)"
        }
    }

    /// Pulls pages from `fetch(cursor)` until there is no more. Each page is applied whole, so an error keeps what
    /// was pulled and the next pull resumes there. When `latest` is below the cursor the backend was restored from an
    /// older copy: everything is pulled again from 0, and replaces this copy only once complete.
    public mutating func pull(_ fetch: (Int) async throws(APIError) -> UserDataPage) async throws(APIError) {
        var copy = self
        var restarted = false
        for _ in 0..<Self.maxPages {
            let page = try await fetch(copy.cursor)
            if let latest = page.latest, latest < copy.cursor {
                guard !restarted else { break }
                restarted = true
                copy = UserDataMirror(syncedAt: syncedAt)
                continue
            }
            let more = page.more ?? false
            guard let next = page.next, next >= copy.cursor, next > copy.cursor || !more else { break }
            copy.apply(page.rows.filter { $0.seq.map { $0 > copy.cursor } ?? true })
            copy.cursor = next
            if !restarted || !more { self = copy }
            if !more { return }
        }
        throw .badResponse(route: Self.route)
    }

    /// Takes an edit the backend has just answered `applied`: this is the value it now holds, so the phone keeps it
    /// even when the pull that follows fails. A later change has a `seq` above the cursor and comes with that pull.
    mutating func apply(_ edit: Edit) {
        apply([UserDataRow(edit)])
    }

    private mutating func apply(_ rows: [UserDataRow]) {
        for row in rows {
            guard let key = UserDataKey(row) else { continue }
            byKey[key] = row.value == nil ? nil : row
        }
    }
}

extension UserDataRow {
    /// The value an edit gives its field: pinned by the user, or nil when cleared.
    init(_ edit: Edit) {
        self.init(
            kind: edit.kind, item: edit.item, field: edit.field, value: edit.op == .set ? edit.value : nil,
            source: "iphone", madeAt: edit.madeAt)
    }
}

/// What reading the user-data file gave.
public enum UserDataLoad: Equatable, Sendable {
    /// Nothing on disk (first launch, wiped, or a corrupt file, removed): pull from 0.
    case empty
    case loaded(UserDataMirror)
    /// A copy exists but cannot be read now (phone locked: complete Data Protection; or written by a later version of
    /// the app). The caller reads it again later, and writes over it only what a full pull brought.
    case unavailable
}

/// Where the user-data mirror lives between launches.
public protocol UserDataStore: Sendable {
    func load() -> UserDataLoad
    /// False when it could not be written (disk full, phone locked): the caller keeps what the file lacks.
    func save(_ mirror: UserDataMirror) -> Bool
    func clear()
}

/// Kept in memory only, gone with the process: the store of a session that must leave nothing on disk (fixtures,
/// tests).
public final class InMemoryUserDataStore: UserDataStore, @unchecked Sendable {
    private let lock = NSLock()
    private var mirror: UserDataMirror?

    public init(_ mirror: UserDataMirror? = nil) { self.mirror = mirror }

    public func load() -> UserDataLoad { lock.withLock { mirror.map { .loaded($0) } ?? .empty } }
    public func save(_ mirror: UserDataMirror) -> Bool {
        lock.withLock { self.mirror = mirror }
        return true
    }
    public func clear() { lock.withLock { mirror = nil } }
}

/// One JSON file, versioned, like `FileTransactionMirrorStore`: complete Data Protection and excluded from backups on
/// iOS. A corrupt file is removed and the next pull starts from 0; one that cannot be read now, or that a later version
/// wrote, is left in place.
///
/// Format 1 (a later version must keep reading it): `{"version": 1, "cursor": Int, "rows": [UserDataRow as the
/// backend sends it], "synced_at": ISO 8601 instant, optional}`.
public struct FileUserDataStore: UserDataStore {
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("user-data.json")
    }

    private struct Snapshot: Codable {
        static let currentVersion = 1
        let version: Int
        let cursor: Int
        let rows: [UserDataRow]
        var syncedAt: String?

        enum CodingKeys: String, CodingKey {
            case version, cursor, rows
            case syncedAt = "synced_at"
        }
    }

    private struct VersionOnly: Decodable { let version: Int }

    public func load() -> UserDataLoad {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .empty }
        guard let data = try? Data(contentsOf: fileURL) else { return .unavailable }
        if let version = try? JSONDecoder().decode(VersionOnly.self, from: data).version,
            version > Snapshot.currentVersion
        {
            return .unavailable
        }
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data), snapshot.cursor >= 0 else {
            clear()
            return .empty
        }
        return .loaded(
            UserDataMirror(
                cursor: snapshot.cursor, rows: snapshot.rows,
                syncedAt: snapshot.syncedAt.flatMap { try? Date($0, strategy: .iso8601) }))
    }

    public func save(_ mirror: UserDataMirror) -> Bool {
        let snapshot = Snapshot(
            version: Snapshot.currentVersion, cursor: mirror.cursor, rows: mirror.rows,
            syncedAt: mirror.syncedAt?.ISO8601Format())
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(snapshot) else { return false }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
            guard (try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])) != nil else {
                return false
            }
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            return true
        #else
            return (try? data.write(to: fileURL, options: .atomic)) != nil
        #endif
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
