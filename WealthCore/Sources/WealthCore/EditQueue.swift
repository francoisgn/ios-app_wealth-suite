import Foundation

/// Any JSON value: an edit's `item` (an account id, or a manual item's client id) and `value` (backend README,
/// `POST /api/edits`).
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Decimal)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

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
        } else if let value = try? c.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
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
    public let item: JSONValue
    /// `assignment` or `data`.
    public let field: String
    public let op: Op
    public let value: JSONValue?
    /// When the user made it (ISO 8601).
    public let madeAt: String

    enum CodingKeys: String, CodingKey {
        case id, kind, item, field, op, value
        case madeAt = "made_at"
    }

    public init(
        id: String, kind: String, item: JSONValue, field: String, op: Op, value: JSONValue?, madeAt: String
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
}

/// What a flush did.
public struct EditFlushReport: Equatable, Sendable {
    public struct Rejection: Equatable, Sendable {
        public let edit: Edit
        public let reason: String
    }

    /// Applied or already applied: off the queue.
    public var done: [String] = []
    /// Off the queue: the local change must be reverted, with the reason shown (#18 error behaviours).
    public var rejected: [Rejection] = []
    /// The flush stopped on it; every edit not in `done` or `rejected` is still queued.
    public var error: APIError?
}

/// The edits made offline, in the order they were made (`docs/DECISIONS.md` › app.offline, app.offline-conflict).
public struct EditQueue: Codable, Equatable, Sendable {
    /// The backend's limits per batch (backend README, `POST /api/edits`).
    public static let maxEdits = 500
    public static let maxBytes = 1_048_576

    public private(set) var pending: [Edit]

    public init(pending: [Edit] = []) {
        self.pending = pending
    }

    /// Queues an edit; an id already queued is ignored (an id names one edit only).
    public mutating func enqueue(_ edit: Edit) {
        guard !pending.contains(where: { $0.id == edit.id }) else { return }
        pending.append(edit)
    }

    /// Sends the queue in order, in batches within the backend's limits, until it is empty or a batch cannot be
    /// settled: a send error, or an edit the backend did not answer (it is kept and sent again next time).
    public mutating func flush(_ send: ([Edit]) async throws(APIError) -> [EditResult]) async -> EditFlushReport {
        var report = EditFlushReport()
        while !pending.isEmpty {
            let batch = nextBatch(&report)
            guard !batch.isEmpty else { continue }
            let results: [EditResult]
            do {
                results = try await send(batch)
            } catch {
                report.error = error
                return report
            }
            let byID = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var settled: Set<String> = []
            for edit in batch {
                switch byID[edit.id]?.status {
                case "applied", "duplicate":
                    report.done.append(edit.id)
                    settled.insert(edit.id)
                case "rejected":
                    report.rejected.append(.init(edit: edit, reason: byID[edit.id]?.reason ?? "rejected"))
                    settled.insert(edit.id)
                default:
                    break
                }
            }
            pending.removeAll { settled.contains($0.id) }
            if settled.count < batch.count { return report }
        }
        return report
    }

    /// The longest prefix within both limits. An edit too large on its own is rejected here and leaves the queue.
    private mutating func nextBatch(_ report: inout EditFlushReport) -> [Edit] {
        var batch: [Edit] = []
        var bytes = Self.envelopeBytes
        for edit in pending.prefix(Self.maxEdits) {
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

/// Where the edit queue lives between launches. These are the user's own edits: an unreadable file is set aside
/// (`edit-queue.unreadable.json`), never deleted. Written like the other local data: complete Data Protection and
/// excluded from backups on iOS.
///
/// Format 1 (a later version must keep reading it): `{"version": 1, "pending": [Edit as POST /api/edits takes it]}`.
public struct FileEditQueueStore: Sendable {
    public let fileURL: URL
    public let asideURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("edit-queue.json")
        asideURL = directory.appendingPathComponent("edit-queue.unreadable.json")
    }

    struct Snapshot: Codable {
        static let currentVersion = 1
        let version: Int
        let pending: [Edit]
    }

    public func load() -> EditQueue? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
            snapshot.version == Snapshot.currentVersion
        else {
            try? FileManager.default.removeItem(at: asideURL)
            try? FileManager.default.moveItem(at: fileURL, to: asideURL)
            return nil
        }
        return EditQueue(pending: snapshot.pending)
    }

    public func save(_ queue: EditQueue) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(Snapshot(version: Snapshot.currentVersion, pending: queue.pending))
        else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
            guard (try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])) != nil else { return }
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        #else
            try? data.write(to: fileURL, options: .atomic)
        #endif
    }

    /// With the certificate: the edits hold personal financial data too.
    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: asideURL)
    }
}
