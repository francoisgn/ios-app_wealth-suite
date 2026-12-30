import Foundation
import Observation

/// The transactions of one account, as its screen shows them (#134): grouped by local day, the latest day first,
/// the latest transaction first within a day, the undated ones last. Pure: no clock, no network. The amounts are in
/// the account's currency (a transaction carries none: `GET /api/transactions/feed`).
public struct AccountTransactionsPresentation: Equatable, Sendable {
    /// The id of the section of transactions without a readable date.
    public static let undatedID = "undated"

    public struct Row: Equatable, Sendable, Identifiable {
        public let id: Int
        /// The bank's wording, or "No description" when it sent none.
        public let wording: String
        /// The amount, or "No amount" when the backend sent none.
        public let amountText: String
        public let hasAmount: Bool
        public let isNegative: Bool
        /// Not yet posted to the account (Powens `coming`).
        public let isPending: Bool
    }

    public struct Day: Equatable, Sendable, Identifiable {
        /// `YYYY-MM-DD`, or `undatedID`.
        public let id: String
        /// The date in words in the user's locale, or "Undated".
        public let title: String
        public let rows: [Row]
    }

    public let days: [Day]
    /// What to say when the account has no transaction on the phone; nil otherwise.
    public let emptyText: String?

    /// - Parameters:
    ///   - transactions: every transaction on the phone (`TransactionMirror.transactions`); only `account`'s are kept.
    ///   - window: the cache window, named by the empty text.
    public init(
        transactions: [BankTransaction], account: Int, currency: String, window: CacheWindow, locale: Locale
    ) {
        let mine = transactions.filter { $0.idAccount == account }
        let byDay = Dictionary(grouping: mine) { $0.date.flatMap(LocalDay.init(iso:)) }
        let dated = byDay.keys.compactMap { $0 }.sorted(by: >).map { day in
            Day(
                id: day.description, title: Self.title(day, locale), rows: Self.rows(byDay[day] ?? [], currency, locale)
            )
        }
        let undated = byDay[nil].map {
            [Day(id: Self.undatedID, title: "Undated", rows: Self.rows($0, currency, locale))]
        }
        days = dated + (undated ?? [])
        emptyText = mine.isEmpty ? Self.emptyMessage(window) : nil
    }

    static func rows(_ transactions: [BankTransaction], _ currency: String, _ locale: Locale) -> [Row] {
        transactions.sorted { $0.id > $1.id }.map { transaction in
            let wording = transaction.wording?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Row(
                id: transaction.id,
                wording: wording.isEmpty ? "No description" : wording,
                amountText: transaction.value.map { SummaryPresentation.format($0, currency, locale) } ?? "No amount",
                hasAmount: transaction.value != nil,
                isNegative: (transaction.value ?? 0) < 0,
                isPending: transaction.coming == true)
        }
    }

    /// The day in words ("Dec 3, 2026" in English), drawn at noon UTC so no time zone moves it to another day.
    static func title(_ day: LocalDay, _ locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let noon = Date(timeIntervalSince1970: Double(day.daysSince1970) * 86_400 + 43_200)
        return noon.formatted(
            Date.FormatStyle(
                date: .abbreviated, time: .omitted, locale: locale, calendar: calendar,
                timeZone: calendar.timeZone))
    }

    private static func emptyMessage(_ window: CacheWindow) -> String {
        guard let months = window.months else { return "No transaction on this iPhone." }
        return "No transaction in the last \(months) months."
    }
}

/// The phone's copy of the transactions (`TransactionMirror`, #57) for the account screens (#134): read from its
/// file at once, pulled from the feed cursor on refresh, kept as it is when a refresh fails. The window is the cache
/// window (`app.cache-window`, default 13 months) counted from today.
@MainActor
@Observable
public final class TransactionsModel {
    /// The last refresh error, nil after a successful one. A cancelled refresh leaves it as it was.
    public private(set) var error: APIError?
    public private(set) var isLoading = false
    /// Whether a refresh reached the backend: tells "nothing yet" from "not asked yet".
    public private(set) var hasSynced = false
    /// When the last refresh succeeded, kept with the transactions so the data age survives a relaunch; nil before
    /// the first one.
    public var lastSyncedAt: Date? { mirror.syncedAt }
    public let window: CacheWindow

    /// The copy itself, for the screens that look at every account at once (`SpendingModel`).
    private(set) var mirror: TransactionMirror
    private let client: APIClient
    private let store: any TransactionMirrorStore
    private let timeZone: TimeZone
    private let now: @Sendable () -> Date
    private let isCurrent: @MainActor () -> Bool

    /// - Parameter isCurrent: false once the setup changed (certificate removed, other backend) while a pull was in
    ///   flight: its answer is dropped and nothing is written, so a wipe of the file is never undone (#134).
    public init(
        client: APIClient, store: any TransactionMirrorStore, window: CacheWindow = .default,
        timeZone: TimeZone = .current, now: @escaping @Sendable () -> Date = Date.init,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        self.client = client
        self.store = store
        self.window = window
        self.timeZone = timeZone
        self.now = now
        self.isCurrent = isCurrent
        mirror = store.load() ?? TransactionMirror()
        moveWindowForward()
    }

    /// The window follows the calendar, forward only: a start earlier than the kept one (the clock set back, a
    /// time zone crossed westward) would make `setWindow` clear the copy and pull it all again; the rows just stay.
    private func moveWindowForward() {
        let start = window.start(today: LocalDay(now(), in: timeZone))
        if let kept = mirror.keepFrom, start.map({ $0 < kept }) ?? true { return }
        mirror.setWindow(from: start)
    }

    /// The transactions of one account on the phone, latest first.
    public func transactions(account: Int) -> [BankTransaction] {
        mirror.transactions.filter { $0.idAccount == account }
    }

    public func presentation(account: Int, currency: String, locale: Locale) -> AccountTransactionsPresentation {
        AccountTransactionsPresentation(
            transactions: mirror.transactions, account: account, currency: currency, window: window, locale: locale)
    }

    /// One sentence for the last error. It never carries a host or a body, and promises kept transactions only when
    /// there are some.
    public var banner: String? {
        guard let error else { return nil }
        let kept = !mirror.transactions.isEmpty
        switch error {
        case .unreachable, .timedOut:
            return kept
                ? "Backend unreachable. Showing the transactions kept on this iPhone."
                : "Backend unreachable. No transaction on this iPhone yet."
        case .certificateRequired, .certificateRefused:
            return "This iPhone's client certificate is missing or refused. The transactions were not updated."
        default:
            return kept
                ? "The transactions could not be updated. Showing the ones kept on this iPhone."
                : "The transactions could not be loaded."
        }
    }

    /// Pulls what changed since the cursor and keeps it. A call made while another runs does nothing: two pulls from
    /// the same cursor would apply the same pages over each other.
    public func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        moveWindowForward()
        let before = mirror
        var state = mirror
        var failure: APIError?
        do throws(APIError) {
            try await Self.pull(client, into: &state)
        } catch {
            failure = error
        }
        // The setup changed while pulling: this answer belongs to a session that no longer exists.
        guard isCurrent() else { return }
        if failure == nil { state.syncedAt = now() }
        // Pages pulled before a failure are kept too: the next refresh resumes after them.
        mirror = state
        if state != before { store.save(state) }
        switch failure {
        case nil:
            error = nil
            hasSynced = true
        case .cancelled:
            return
        case .some(let failure):
            error = failure
        }
    }

    /// Off the main actor: the pages are fetched and applied to a copy the caller then adopts.
    private nonisolated static func pull(_ client: APIClient, into mirror: inout TransactionMirror)
        async throws(APIError)
    {
        try await mirror.pull { cursor throws(APIError) in try await client.transactionFeed(after: cursor) }
    }
}
