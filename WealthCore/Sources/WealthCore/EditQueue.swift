import Foundation

/// Any JSON value: an edit's `item` (an account id, or a manual item's client id) and `value` (backend README,
/// `POST /api/edits`).
public enum EditJSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Decimal)
    case string(String)
    case array([EditJSONValue])
    case object([String: EditJSONValue])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Decimal.self) {
            self = .number(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([EditJSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: EditJSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .number(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }
}

extension EditJSONValue {
    /// A whole number that fits an `Int` (an account or transaction id); nil for anything else, 1.5 included.
    var integer: Int? {
        guard case .number(let number) = self else { return nil }
        let value = NSDecimalNumber(decimal: number).intValue
        return number == Decimal(value) ? value : nil
    }
}

/// One edit made on the phone, as `POST /api/edits` takes it. `id` is a client id (1 to 64 of A-Z a-z 0-9 _ -),
/// unique per edit: a replay of the same id is a `duplicate`, never applied twice.
public struct Edit: Codable, Equatable, Sendable, Identifiable {
    public enum Op: String, Codable, Sendable {
        /// Pins the field to `value`.
        case set
        /// Unpins it: the backend's own value comes back.
        case clear
    }

    public let id: String
    /// `account` or `manual`.
    public let kind: String
    public let item: EditJSONValue
    /// `assignment` or `data`.
    public let field: String
    public let op: Op
    public let value: EditJSONValue?
    /// When the user made it (ISO 8601).
    public let madeAt: String

    enum CodingKeys: String, CodingKey {
        case id, kind, item, field, op, value
        case madeAt = "made_at"
    }

    public init(
        id: String, kind: String, item: EditJSONValue, field: String, op: Op, value: EditJSONValue?, madeAt: String
    ) {
        self.id = id
        self.kind = kind
        self.item = item
        self.field = field
        self.op = op
        self.value = value
        self.madeAt = madeAt
    }
}

/// The backend's answer for one edit: `applied`, `duplicate` (already applied) or `rejected` with a reason.
public struct EditResult: Codable, Equatable, Sendable {
    public let id: String
    public let status: String
    public let reason: String?

    public init(id: String, status: String, reason: String? = nil) {
        self.id = id
        self.status = status
        self.reason = reason
    }

    /// Tolerant: a result without an id or a status is no clear answer for its edit, it does not make the whole reply
    /// unreadable.
    public init(from decoder: any Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        id = (try? c?.decodeIfPresent(String.self, forKey: .id)) ?? ""
        status = (try? c?.decodeIfPresent(String.self, forKey: .status)) ?? ""
        reason = try? c?.decodeIfPresent(String.self, forKey: .reason)
    }
}

/// What a flush did.
public struct EditFlushReport: Equatable, Sendable {
    public struct Rejection: Equatable, Sendable {
        public let edit: Edit
        /// The backend's words, `HTTP 413` when it refused the edit's request as a whole, or `noClearAnswer`.
        public let reason: String
    }

    /// Asked twice, the second time alone, the backend gave no result this version understands for the edit.
    public static let noClearAnswer = "no clear answer"

    /// Applied or already applied: off the queue.
    public var done: [String] = []
    /// Those of `done` the backend had already applied before this flush: its value may have changed since.
    public var duplicates: Set<String> = []
    /// Off the queue: the local change must be reverted, with the reason shown (#18 error behaviours).
    public var rejected: [Rejection] = []
    /// The flush stopped on it; every edit not in `done` or `rejected` is still queued.
    public var error: APIError?
}

/// Unsent edits made while the app used another backend address.
public struct HeldEdits: Codable, Equatable, Sendable {
    /// `BackendURL.identity`: kept with the edits on the phone only, never shown nor logged.
    let backend: String
    let pending: [Edit]
    /// Ids of the edits whose field has got a later one on another backend, by that backend's name: they are not sent
    /// there. Optional: absent from older files.
    var overtaken: [String: [String]]?
}

/// The edits made offline, in the order they were made (`docs/DECISIONS.md` › app.offline, app.offline-conflict).
/// They belong to the backend they were made for: after an address change they are held (`bind(to:)`), because the
/// same ids may name other accounts there.
public struct EditQueue: Equatable, Sendable {
    /// The backend's limits per batch (backend README, `POST /api/edits`).
    public static let maxEdits = 500
    public static let maxBytes = 1_048_576
    static let route = "/api/edits"

    public private(set) var pending: [Edit]

    /// The backend `pending` is for; nil for a queue saved before this was kept.
    private(set) var backend: String?
    /// The edits of other backends, one group for each, in the order they were left. Never sent by `flush`.
    private(set) var held: [HeldEdits]
    /// Edits the backend has, that the phone's copy of its values may not show yet (`UserDataModel`): kept here so a
    /// relaunch does not show the older value. Not sent again.
    var unconfirmed: [Edit]

    public init(pending: [Edit] = [], backend: String? = nil) {
        self.init(pending: pending, backend: backend, held: [])
    }

    init(pending: [Edit], backend: String?, held: [HeldEdits], unconfirmed: [Edit] = []) {
        self.unconfirmed = unconfirmed
        self.pending = pending
        self.backend = backend
        self.held = held
    }

    /// Edits of other backends waiting for the user's choice.
    public var heldCount: Int { held.reduce(0) { $0 + $1.pending.count } }

    /// Makes `name` the backend `pending` is for. The edits of the one before are held, those held for `name` are
    /// pending again. A queue that names no backend is taken as made for this one.
    mutating func bind(to name: String) {
        guard backend != name else { return }
        if let backend, !pending.isEmpty {
            held.append(HeldEdits(backend: backend, pending: pending))
            pending = []
        }
        let mine = held.filter { $0.backend == name }.flatMap(\.pending)
        held.removeAll { $0.backend == name }
        if backend != nil { unconfirmed = [] }
        backend = name
        prepend(mine)
    }

    /// An edit was applied on this backend: the held ones of the same field made before it, or in the same second (the
    /// address changed since, so they are older), are never to be sent here over it. They stay held: their own backend
    /// still wants them.
    mutating func markOvertaken(by edit: Edit) {
        guard let backend else { return }
        let key = UserDataKey(edit)
        let made = BackendDate.parse(edit.madeAt)
        for index in held.indices {
            let ids = held[index].pending.filter { older in
                guard UserDataKey(older) == key else { return false }
                guard let made, let olderMade = BackendDate.parse(older.madeAt) else { return true }
                return olderMade <= made
            }.map(\.id)
            if !ids.isEmpty {
                held[index].overtaken = (held[index].overtaken ?? [:]).merging(
                    [backend: ids], uniquingKeysWith: { $0 + $1 })
            }
        }
    }

    /// The user says the held edits are for this backend (it moved): they go first, being older, but those overtaken.
    mutating func releaseHeld() {
        let older = held.flatMap { group in
            let overtaken = Set(backend.flatMap { group.overtaken?[$0] } ?? [])
            return group.pending.filter { !overtaken.contains($0.id) }
        }
        held = []
        prepend(older)
    }

    mutating func discardHeld() { held = [] }

    private mutating func prepend(_ older: [Edit]) {
        let newer = pending
        pending = []
        for edit in older + newer { enqueue(edit) }
    }

    /// Queues an edit; an id already queued is ignored (an id names one edit only).
    public mutating func enqueue(_ edit: Edit) {
        guard !pending.contains(where: { $0.id == edit.id }) else { return }
        pending.append(edit)
    }

    /// Takes settled edits off the queue: the outcome of a flush made on a copy, while new edits kept arriving here.
    public mutating func remove(_ ids: Set<String>) {
        pending.removeAll { ids.contains($0.id) }
    }

    /// Edits refused alone, one after the other and with others still to send, after which the server is taken to
    /// refuse everything.
    static let maxSuspects = 3

    /// Sends the queue in order, in batches within the backend's limits, until it is empty or an error says to wait:
    /// then everything not settled stays queued.
    ///
    /// One edit does not block the others. After a batch refused as a whole (`APIError.refusesTheBatch`), the edits go
    /// again by 1, 2, 4… until the culprit is alone; an edit without a clear answer is sent once more alone. It is set
    /// aside (`EditFlushReport.rejected`, off the queue) only on proof that the server accepts others: a clear answer
    /// to another edit in this flush. Without it, or when `maxSuspects` fail in a row, the server is the problem: all
    /// of them stay queued and the flush ends with the refusal as its error.
    public mutating func flush(_ send: ([Edit]) async throws(APIError) -> [EditResult]) async -> EditFlushReport {
        var report = EditFlushReport()
        var limit = Self.maxEdits
        /// Refused alone and not settled yet: taken off `pending` so that the next ones can be tried.
        var suspects: [EditFlushReport.Rejection] = []
        var lastRefusal: APIError?
        var hasProof = false
        while !pending.isEmpty, suspects.count < Self.maxSuspects {
            let batch = nextBatch(limit, &report)
            guard !batch.isEmpty else { continue }
            var reason = EditFlushReport.noClearAnswer
            do {
                let results = try await send(batch)
                let settled = settle(batch, results, &report)
                pending.removeFirst(settled)
                if Self.answersAny(of: batch, results) {
                    hasProof = true
                    report.rejected += suspects
                    suspects = []
                }
                if settled == batch.count {
                    limit = min(limit * 2, Self.maxEdits)
                    continue
                }
                lastRefusal = .badResponse(route: Self.route)
            } catch {
                guard error.refusesTheBatch, case .server(_, let status) = error else {
                    report.error = error
                    break
                }
                lastRefusal = error
                reason = "HTTP \(status)"
            }
            if batch.count == 1 {
                suspects.append(.init(edit: pending.removeFirst(), reason: reason))
            } else {
                limit = 1
            }
        }
        if report.error == nil, pending.isEmpty, hasProof {
            report.rejected += suspects
        } else if !suspects.isEmpty {
            pending = suspects.map(\.edit) + pending
            report.error = report.error ?? lastRefusal
        }
        return report
    }

    /// Whether the server gave a clear answer to one edit of the batch, wherever it is in it.
    private static func answersAny(of batch: [Edit], _ results: [EditResult]) -> Bool {
        let ids = Set(batch.map(\.id))
        return results.contains { ids.contains($0.id) && ["applied", "duplicate", "rejected"].contains($0.status) }
    }

    /// Takes the answers in order, up to the first edit without a clear one: the rest stays queued behind it, so the
    /// order is kept (a resent edit already applied comes back `duplicate`). Returns how many were settled.
    private func settle(_ batch: [Edit], _ results: [EditResult], _ report: inout EditFlushReport) -> Int {
        let byID = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (index, edit) in batch.enumerated() {
            switch byID[edit.id]?.status {
            case "applied":
                report.done.append(edit.id)
            case "duplicate":
                report.done.append(edit.id)
                report.duplicates.insert(edit.id)
            case "rejected":
                report.rejected.append(.init(edit: edit, reason: byID[edit.id]?.reason ?? "rejected"))
            default:
                return index
            }
        }
        return batch.count
    }

    /// The longest prefix of at most `limit` edits within the byte limit. An edit too large on its own is rejected
    /// here and leaves the queue.
    private mutating func nextBatch(_ limit: Int, _ report: inout EditFlushReport) -> [Edit] {
        var batch: [Edit] = []
        var bytes = Self.envelopeBytes
        for edit in pending.prefix(limit) {
            let size = Self.size(of: edit) + (batch.isEmpty ? 0 : 1)
            if bytes + size > Self.maxBytes {
                if batch.isEmpty {
                    report.rejected.append(.init(edit: edit, reason: "too large to send (over 1 MiB)"))
                    pending.removeFirst()
                }
                break
            }
            bytes += size
            batch.append(edit)
        }
        return batch
    }

    private static let envelopeBytes = #"{"edits":[]}"#.utf8.count

    private static func size(of edit: Edit) -> Int {
        (try? JSONEncoder().encode(edit).count) ?? maxBytes + 1
    }
}

/// What reading the edit queue file gave.
public enum EditQueueLoad: Equatable, Sendable {
    /// No queue on disk (first launch, or wiped): start empty.
    case empty
    case loaded(EditQueue)
    /// A queue exists but cannot be read now (phone locked: complete Data Protection; or written by a later version
    /// of the app). The caller must not save over it: the edits would be lost.
    case unavailable
}

/// Where the edit queue lives between launches.
public protocol EditQueueStore: Sendable {
    func load() -> EditQueueLoad
    /// Throws when the queue could not be written: the caller keeps it in memory and tries again.
    func save(_ queue: EditQueue) throws
    func clear()
}

/// Kept in memory only, gone with the process: the store of a session that must leave nothing on disk (fixtures,
/// tests).
public final class InMemoryEditQueueStore: EditQueueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: EditQueue?

    public init(_ queue: EditQueue? = nil) { self.queue = queue }

    public func load() -> EditQueueLoad { lock.withLock { queue.map { .loaded($0) } ?? .empty } }
    public func save(_ queue: EditQueue) { lock.withLock { self.queue = queue } }
    public func clear() { lock.withLock { queue = nil } }
}

/// The queue in one file. These are the user's own edits: an unreadable file is set aside
/// (`edit-queue.unreadable-<uuid>.json`, one per occurrence), never deleted, except by `clear()` with the
/// certificate. Written like the other local data: complete Data Protection and excluded from backups on iOS.
///
/// Format 1 (a later version must keep reading it): `{"version": 1, "pending": [Edit as POST /api/edits takes it],
/// "backend": the address `pending` is for, "held": [{"backend", "pending", "overtaken"}] for other addresses,
/// "unconfirmed": [Edit]}`; all but the first two are optional, and so is "overtaken".
public struct FileEditQueueStore: EditQueueStore {
    public let directory: URL
    public let fileURL: URL
    static let asidePrefix = "edit-queue.unreadable-"

    public init(directory: URL) {
        self.directory = directory
        fileURL = directory.appendingPathComponent("edit-queue.json")
    }

    struct Snapshot: Codable {
        static let currentVersion = 1
        let version: Int
        let pending: [Edit]
        var backend: String?
        var held: [HeldEdits]?
        var unconfirmed: [Edit]?
    }

    /// The files set aside so far.
    public var asideURLs: [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(Self.asidePrefix) }.sorted().map { directory.appendingPathComponent($0) }
    }

    public func load() -> EditQueueLoad {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .empty }
        guard let data = try? Data(contentsOf: fileURL) else { return .unavailable }
        if let version = try? JSONDecoder().decode(VersionOnly.self, from: data).version,
            version > Snapshot.currentVersion
        {
            return .unavailable
        }
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
            snapshot.version == Snapshot.currentVersion
        else {
            let aside = directory.appendingPathComponent("\(Self.asidePrefix)\(UUID().uuidString).json")
            guard (try? FileManager.default.moveItem(at: fileURL, to: aside)) != nil else { return .unavailable }
            return .empty
        }
        return .loaded(
            EditQueue(
                pending: snapshot.pending, backend: snapshot.backend, held: snapshot.held ?? [],
                unconfirmed: snapshot.unconfirmed ?? []))
    }

    private struct VersionOnly: Decodable {
        let version: Int
    }

    /// Throws when the queue could not be written: the caller keeps it in memory and tries again.
    public func save(_ queue: EditQueue) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(
            Snapshot(
                version: Snapshot.currentVersion, pending: queue.pending, backend: queue.backend,
                held: queue.held.isEmpty ? nil : queue.held,
                unconfirmed: queue.unconfirmed.isEmpty ? nil : queue.unconfirmed))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        #else
            try data.write(to: fileURL, options: .atomic)
        #endif
    }

    /// With the certificate: the edits hold personal financial data too.
    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        for url in asideURLs { try? FileManager.default.removeItem(at: url) }
    }
}
