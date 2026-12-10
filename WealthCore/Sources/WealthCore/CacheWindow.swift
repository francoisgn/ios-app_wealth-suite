import Foundation

/// How much transaction history the phone keeps (docs/DECISIONS.md › app.cache-window): a duration chosen in
/// Settings, never a size. The balance history is kept in full whatever the choice (`app.cache`).
public enum CacheWindow: Hashable, Sendable, CaseIterable {
    /// The transactions of the last `Int` calendar months. Only the durations of `allCases` are offered.
    case months(Int)
    /// Every transaction the backend holds.
    case all

    /// The choices of the decision, shortest first.
    public static let allCases: [CacheWindow] = [.months(3), .months(6), .months(13), .months(24), .all]

    /// The choice in force until the user makes one.
    public static let `default`: CacheWindow = .months(13)

    /// Reads a saved setting. Nothing saved, or a value this version does not offer (a later version's choice, a
    /// damaged preference), is the default: the setting never blocks the app.
    public init(storedValue: String?) {
        self = Self.allCases.first { $0.storedValue == storedValue } ?? .default
    }

    /// The text to save: the number of months, or `all`. Kept stable, a later version must read it back.
    public var storedValue: String {
        switch self {
        case .months(let count): String(count)
        case .all: "all"
        }
    }

    /// Number of months kept; nil for `all`.
    public var months: Int? {
        switch self {
        case .months(let count): count
        case .all: nil
        }
    }

    /// The first day kept when today is `today`: the same day number that many months back (the last day of a
    /// shorter month); nil for `all`. It is the day the transaction mirror keeps from, and prunes before.
    public func start(today: LocalDay) -> LocalDay? {
        months.map { today.adding(months: -$0) }
    }

    /// True when moving from `other` to this choice drops transactions, which is done at once; the opposite move
    /// fetches the missing months at the next refresh.
    public func isShorter(than other: CacheWindow, today: LocalDay) -> Bool {
        guard let start = start(today: today) else { return false }
        guard let otherStart = other.start(today: today) else { return true }
        return start > otherStart
    }

    /// The disk size this choice would take, from what the phone holds now: bytes per transaction × transactions
    /// per month observed × months of the choice, the months counted as the calendar days they cover today.
    ///
    /// - Parameters:
    ///   - footprint: the transactions cached now; nil when there are none.
    ///   - oldestKnown: the day of the oldest transaction that exists (reported by the backend, or the oldest cached
    ///     when the cache already holds everything). Only `all` needs it.
    public func projectedSize(
        from footprint: CacheFootprint?, today: LocalDay, oldestKnown: LocalDay? = nil
    ) -> CacheSizeEstimate {
        guard let footprint, let observedDays = footprint.observedDays(today: today) else {
            return .unknown(.notEnoughData)
        }
        let from: LocalDay
        if let start = start(today: today) {
            from = start
        } else if let oldestKnown {
            from = min(oldestKnown, footprint.oldest)  // what is cached exists, whatever the backend reports
        } else {
            return .unknown(.oldestTransactionUnknown)
        }
        let bytes = Double(footprint.bytesOnDisk) * Double(from.days(to: today)) / Double(observedDays)
        // `Double(Int.max)` is 2^63, one above Int.max: converting it would trap
        return .bytes(bytes >= Double(Int.max) ? Int.max : Int(bytes.rounded()))
    }
}

/// What the cached transactions take on the phone now, the measure every projection starts from.
public struct CacheFootprint: Equatable, Sendable {
    /// Days in a month on average over the Gregorian 400-year cycle (146,097 days, 4,800 months).
    public static let daysPerMonth = 146_097.0 / 4_800.0

    /// Fewer days of transactions than this say nothing about a month.
    public static let minimumObservedDays = 30

    /// Size of the file that holds the transactions.
    public let bytesOnDisk: Int
    /// Number of transactions in it.
    public let transactionCount: Int
    /// Day of the oldest one.
    public let oldest: LocalDay

    /// nil when there is nothing to measure: no transaction, or a size that is not positive.
    public init?(bytesOnDisk: Int, transactionCount: Int, oldest: LocalDay) {
        guard bytesOnDisk > 0, transactionCount > 0 else { return nil }
        self.bytesOnDisk = bytesOnDisk
        self.transactionCount = transactionCount
        self.oldest = oldest
    }

    /// From the `date` of each cached transaction (`YYYY-MM-DD`). One without a readable date still takes room, so
    /// it is counted; nil when none has a date.
    public init?(bytesOnDisk: Int, transactionDates: some Sequence<String?>) {
        var count = 0
        var oldest: LocalDay?
        for text in transactionDates {
            count += 1
            guard let text, let day = LocalDay(iso: text) else { continue }
            oldest = oldest.map { min($0, day) } ?? day
        }
        guard let oldest else { return nil }
        self.init(bytesOnDisk: bytesOnDisk, transactionCount: count, oldest: oldest)
    }

    /// Average size of a cached transaction.
    public var bytesPerTransaction: Double {
        Double(bytesOnDisk) / Double(transactionCount)
    }

    /// Transactions per average month, over the days from the oldest cached one to `today`; 0 under one day.
    public func transactionsPerMonth(today: LocalDay) -> Double {
        let days = oldest.days(to: today)
        return days > 0 ? Double(transactionCount) / (Double(days) / Self.daysPerMonth) : 0
    }

    /// Days from the oldest cached transaction to `today`; nil under `minimumObservedDays`.
    func observedDays(today: LocalDay) -> Int? {
        let days = oldest.days(to: today)
        return days >= Self.minimumObservedDays ? days : nil
    }
}

/// The projected size of a cache window, or why it cannot be told yet.
public enum CacheSizeEstimate: Equatable, Sendable {
    case bytes(Int)
    case unknown(Reason)

    /// Why there is no figure; the screen words it.
    public enum Reason: Equatable, Sendable {
        /// Fewer than 30 days of transactions on the phone: "size unknown until the first full month".
        case notEnoughData
        /// `all` was asked and nobody knows how far back the transactions go.
        case oldestTransactionUnknown
    }
}
