import Foundation

/// One row of `GET /api/balances/history` (ios-app_wealth-suite_backend at b419e90, `store.py` › `balance_history`):
/// the state of an account each time its balance, currency, type or disabled flag changed. The backend never
/// deletes a row, and `seq` only grows. Also the shape kept on the phone (`StoredBalanceHistory`), so a field added
/// here is optional or has a default.
public struct BalanceObservation: Codable, Equatable, Sendable {
    public let seq: Int
    public let idAccount: Int
    /// When the backend saw the change: Python `datetime.now(UTC).isoformat()`, read by `date(_:)`.
    public let observedAt: String
    public let balance: Decimal?
    /// ISO code; nil when Powens gave none (the backend's summary counts such accounts under "?").
    public let currency: String?
    /// Powens account type name (`AccountKind`).
    public let type: String?
    /// Accounts the user disabled in Powens: out of the totals from this observation on.
    public let disabled: Bool

    enum CodingKeys: String, CodingKey {
        case seq
        case idAccount = "id_account"
        case observedAt = "observed_at"
        case balance, currency, type, disabled
    }

    public init(
        seq: Int, idAccount: Int, observedAt: String, balance: Decimal?, currency: String?, type: String?,
        disabled: Bool
    ) {
        self.seq = seq
        self.idAccount = idAccount
        self.observedAt = observedAt
        self.balance = balance
        self.currency = currency
        self.type = type
        self.disabled = disabled
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decode(Int.self, forKey: .seq)
        idAccount = try c.decode(Int.self, forKey: .idAccount)
        observedAt = try c.decode(String.self, forKey: .observedAt)
        balance = try c.decodeIfPresent(Decimal.self, forKey: .balance)
        currency = try c.decodeIfPresent(String.self, forKey: .currency)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        disabled = try c.decodeIfPresent(Bool.self, forKey: .disabled) ?? false
    }

    /// The instant of an `observed_at`: `YYYY-MM-DDTHH:MM:SS[.ffffff]` followed by `+HH:MM` or `Z`. The fraction
    /// is read apart, because Python writes it only when it is not zero and with six digits.
    static func date(_ text: String) -> Date? {
        var whole = text
        var fraction = 0.0
        if let dot = text.firstIndex(of: ".") {
            let digits = text[text.index(after: dot)...].prefix(while: \.isWholeNumber)
            guard !digits.isEmpty, let value = Double("0." + digits) else { return nil }
            fraction = value
            whole = String(text[..<dot]) + text[text.index(dot, offsetBy: digits.count + 1)...]
        }
        guard let date = try? Date(whole, strategy: .iso8601) else { return nil }
        return date.addingTimeInterval(fraction)
    }
}

/// One reply of `GET /api/balances/history`.
public struct BalanceHistoryPage: Decodable, Equatable, Sendable {
    /// Oldest first, every `seq` above the `after` asked.
    public let rows: [BalanceObservation]
    /// The cursor to pass back as `after`.
    public let next: Int
    /// Whether rows are left above `next`.
    public let more: Bool
    /// Highest `seq` the backend holds; nil from a backend older than this field. A cursor above it means the
    /// backend database was restored from an older copy (backend README, "Endpoints").
    public let latest: Int?
}

/// The balance history as the phone keeps it: every row pulled so far and the cursor of the last pull.
public struct StoredBalanceHistory: Codable, Equatable, Sendable {
    public var cursor: Int
    public var rows: [BalanceObservation]

    public init(cursor: Int, rows: [BalanceObservation]) {
        self.cursor = cursor
        self.rows = rows
    }

    public static let empty = StoredBalanceHistory(cursor: 0, rows: [])
}

/// Brings the phone's copy of the balance history up to date, a page at a time.
public enum BalanceHistorySync {
    static let route = "/api/balances/history"
    /// More pages than any history can hold (1000 pages of 1000 rows): past it the backend is not following its
    /// contract.
    static let maxPages = 1000

    /// Pulls every row above `state.cursor`. `state` is updated after each page, so a failure keeps what was
    /// pulled and the next call resumes there. If the backend's `latest` is below the cursor, its database was
    /// restored from an older copy: the history is pulled again from 0, and replaces `state` only once complete.
    public static func pull(_ client: APIClient, into state: inout StoredBalanceHistory, pageSize: Int = 1000)
        async throws(APIError)
    {
        var current = state
        var restarted = false
        for _ in 0..<maxPages {
            let page = try await client.balanceHistory(after: current.cursor, limit: pageSize)
            if let latest = page.latest, latest < current.cursor {
                guard !restarted else { break }
                restarted = true
                current = .empty
                continue
            }
            current.rows.append(contentsOf: page.rows.filter { $0.seq > current.cursor })
            guard page.next >= current.cursor, page.next > current.cursor || !page.more else { break }
            current.cursor = page.next
            if !restarted { state = current }
            if !page.more {
                state = current
                return
            }
        }
        throw .badResponse(route: route)
    }
}

/// Where the phone keeps the balance history between launches.
public protocol BalanceHistoryStore: Sendable {
    /// `.empty` when nothing is stored or it cannot be read.
    func load() -> StoredBalanceHistory
    func save(_ value: StoredBalanceHistory)
    func clear()
}

extension BalanceHistoryStore {
    /// Bank data goes with the certificate: the history is removed when the Keychain says there is no client
    /// certificate, and only then. When the Keychain gives no answer (`.unknown`: phone locked, error) the history
    /// stays: the certificate may well be there, and a history removed by mistake comes back only as far as the
    /// backend still has it (after a restore of its database, the rows it lost would be gone from the phone too,
    /// before the app had a chance to see the restore).
    public func clearIfNoCertificate(_ presence: IdentityPresence) {
        if presence == .absent { clear() }
    }
}

/// One JSON file (issue #16, "cached on the phone like the summary"). On iOS it is written with complete Data
/// Protection (unreadable while the phone is locked) and excluded from backups. A file that cannot be read is an
/// empty history and is removed: the next pull starts from 0 and brings everything back.
///
/// Format: `{"version": 1, "cursor": n, "rows": [...]}`, rows in the backend's own shape. A later version only adds
/// optional fields, so this one keeps reading its files (`version` is written for a migration that would need it,
/// and not checked).
public struct FileBalanceHistoryStore: BalanceHistoryStore {
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("balance-history.json")
    }

    private struct File: Codable {
        var version: Int? = 1
        let cursor: Int
        let rows: [BalanceObservation]
    }

    public func load() -> StoredBalanceHistory {
        guard let data = try? Data(contentsOf: fileURL) else { return .empty }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else {
            clear()
            return .empty
        }
        return StoredBalanceHistory(cursor: file.cursor, rows: file.rows)
    }

    public func save(_ value: StoredBalanceHistory) {
        guard let data = try? JSONEncoder().encode(File(cursor: value.cursor, rows: value.rows)) else { return }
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

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// A store that lives as long as the process: tests, previews and the synthetic data of Debug builds.
public final class InMemoryBalanceHistoryStore: BalanceHistoryStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: StoredBalanceHistory

    public init(_ value: StoredBalanceHistory = .empty) {
        self.value = value
    }

    public func load() -> StoredBalanceHistory { lock.withLock { value } }
    public func save(_ value: StoredBalanceHistory) { lock.withLock { self.value = value } }
    public func clear() { save(.empty) }
}
