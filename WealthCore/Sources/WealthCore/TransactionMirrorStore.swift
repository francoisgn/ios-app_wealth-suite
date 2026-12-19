import Foundation

/// Where the transaction mirror lives between launches (#18, `docs/DECISIONS.md` › app.cache).
public protocol TransactionMirrorStore: Sendable {
    func load() -> TransactionMirror?
    func save(_ mirror: TransactionMirror)
    func clear()
}

/// Kept in memory only, gone with the process: the store of a session that must leave nothing on disk (fixtures,
/// tests). Locked, so it can be read and written from any actor.
public final class InMemoryTransactionMirrorStore: TransactionMirrorStore, @unchecked Sendable {
    private let lock = NSLock()
    private var mirror: TransactionMirror?

    public init(_ mirror: TransactionMirror? = nil) { self.mirror = mirror }

    public func load() -> TransactionMirror? { lock.withLock { mirror } }
    public func save(_ mirror: TransactionMirror) { lock.withLock { self.mirror = mirror } }
    public func clear() { lock.withLock { mirror = nil } }
}

/// One JSON file, versioned. On iOS it is written with complete Data Protection (unreadable while the phone is
/// locked) and excluded from backups. Any read failure (missing, corrupt, older unknown version) is a miss and the
/// file is removed (a file from a later version is a miss but kept): the mirror then pulls the feed again from 0, so nothing is lost but time.
///
/// Format 1 (a later version must keep reading it): `{"version": 1, "cursor": Int, "keep_from": "YYYY-MM-DD" or
/// absent, "transactions": [BankTransaction as the backend sends it], "synced_at": ISO 8601 instant, optional (#134;
/// absent in older files, unreadable read as absent)}`.
public struct FileTransactionMirrorStore: TransactionMirrorStore {
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("transaction-mirror.json")
    }

    struct Snapshot: Codable {
        static let currentVersion = 1
        let version: Int
        let cursor: Int
        let keepFrom: String?
        let transactions: [BankTransaction]
        var syncedAt: String?

        enum CodingKeys: String, CodingKey {
            case version, cursor, transactions
            case keepFrom = "keep_from"
            case syncedAt = "synced_at"
        }
    }

    public func load() -> TransactionMirror? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
        // written by a later version (the app was downgraded): not read, but not deleted either
        if let snapshot, snapshot.version > Snapshot.currentVersion { return nil }
        guard let snapshot, snapshot.version == Snapshot.currentVersion, snapshot.cursor >= 0 else {
            clear()
            return nil
        }
        var keepFrom: LocalDay?
        if let text = snapshot.keepFrom {
            guard let day = LocalDay(iso: text) else {
                clear()
                return nil
            }
            keepFrom = day
        }
        // Tolerant: a sync time that does not read only loses the data age, never the transactions.
        let syncedAt = snapshot.syncedAt.flatMap { try? Date($0, strategy: .iso8601) }
        return TransactionMirror(
            keepFrom: keepFrom, cursor: snapshot.cursor, transactions: snapshot.transactions, syncedAt: syncedAt)
    }

    public func save(_ mirror: TransactionMirror) {
        let snapshot = Snapshot(
            version: Snapshot.currentVersion, cursor: mirror.cursor, keepFrom: mirror.keepFrom?.description,
            transactions: mirror.transactions, syncedAt: mirror.syncedAt?.ISO8601Format())
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
            // disk full or locked: no copy kept, the app keeps working online (#18 error behaviours)
            guard (try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])) != nil else { return }
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        #else
            try? data.write(to: fileURL, options: .atomic)
        #endif
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
