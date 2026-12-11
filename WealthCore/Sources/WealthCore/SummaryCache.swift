import Foundation

/// The last summary fetched, kept on the phone so it shows at launch and offline (docs/DECISIONS.md › app.cache).
public struct CachedSummary: Codable, Equatable, Sendable {
    public let summary: Summary
    /// When the app fetched it (phone clock), not when the backend received its last webhook.
    public let fetchedAt: Date
    /// The last `GET /api/accounts` rows, the source of the totals the phone computes (#19). Optional: a file written
    /// by an earlier version has none, and loads as before.
    public let accounts: [Account]?
    /// When `accounts` were fetched (phone clock). Older than `fetchedAt` when the last refresh could not get them:
    /// the totals are then older than the summary, and the screen says so. Optional: nil reads as `fetchedAt`.
    public let accountsFetchedAt: Date?

    public init(summary: Summary, fetchedAt: Date, accounts: [Account]? = nil, accountsFetchedAt: Date? = nil) {
        self.summary = summary
        self.fetchedAt = fetchedAt
        self.accounts = accounts
        self.accountsFetchedAt = accountsFetchedAt
    }
}

public protocol SummaryCache: Sendable {
    func load() -> CachedSummary?
    func save(_ value: CachedSummary)
}

/// One JSON file. On iOS it is written with complete Data Protection (unreadable while the phone is locked) and
/// excluded from backups. Any read failure (missing, corrupt, older format) is a cache miss, and a corrupt file is
/// removed. Superseded by the 13-month store of #18.
public struct FileSummaryCache: SummaryCache {
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("summary-cache.json")
    }

    public func load() -> CachedSummary? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let value = try? decoder.decode(CachedSummary.self, from: data) else {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        return value
    }

    public func save(_ value: CachedSummary) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return }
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
