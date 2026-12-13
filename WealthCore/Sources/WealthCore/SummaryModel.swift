import Foundation
import Observation

#if canImport(os)
    import os
#endif

/// State of the summary screen. The last values stay on screen when a refresh fails, with their age and the error
/// for the banner; with a cache they also survive a relaunch (docs/DECISIONS.md › app.cache).
@MainActor
@Observable
public final class SummaryModel {
    public private(set) var presentation: SummaryPresentation?
    /// The last refresh error, nil after a successful one. A cancelled refresh leaves it as it was.
    public private(set) var error: APIError?
    public private(set) var isLoading = false
    public private(set) var isSyncing = false
    /// Answer to "Refresh banks"; cleared by the next successful refresh, a dismiss, or a failed attempt (see `error`).
    public private(set) var syncMessage: String?

    private let client: APIClient
    private let cache: (any SummaryCache)?
    private let locale: Locale
    private let now: @Sendable () -> Date
    private let isCurrent: @MainActor () -> Bool
    private let onMismatch: @MainActor (String) -> Void
    private let didRefresh: @MainActor (Result<[Account], APIError>, Summary) -> Void
    private let pollInterval: Duration
    private let maxPolls: Int
    private let pause: @Sendable (Duration) async -> Void
    private var pollTask: Task<Void, Never>?
    /// The last accounts the phone has (cache, then every successful fetch): the source of the totals.
    private var accounts: [Account]?
    /// When `accounts` were fetched, and when the summary was: the accounts are stale when they are older.
    private var accountsFetchedAt: Date?
    private var summaryFetchedAt: Date?

    /// - Parameter cache: the last summary is shown from it at once, and every successful refresh is written to it.
    /// - Parameter isCurrent: false once the address or the certificate this model was built for has changed (or the
    ///   certificate was deleted): a refresh still in flight then drops its answer instead of showing it or writing
    ///   it back to the cache after the bank data was wiped.
    /// - Parameter onMismatch: called in DEBUG builds only, with a line for the log, when the totals computed on the
    ///   phone differ from `/api/summary`. Nothing is shown to the user (#19).
    /// - Parameter didRefresh: called after every successful refresh with the accounts it fetched (or the error) and
    ///   the summary: the other models that show the same accounts take them from here, so every screen shows the set
    ///   the totals use (`WealthSession`, #117).
    public init(
        client: APIClient, cache: (any SummaryCache)? = nil, locale: Locale = .current,
        now: @escaping @Sendable () -> Date = Date.init, isCurrent: @escaping @MainActor () -> Bool = { true },
        onMismatch: @escaping @MainActor (String) -> Void = { SummaryModel.log($0) },
        didRefresh: @escaping @MainActor (Result<[Account], APIError>, Summary) -> Void = { _, _ in },
        pollInterval: Duration = .seconds(5), maxPolls: Int = 36,
        pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.pollInterval = pollInterval
        self.maxPolls = maxPolls
        self.pause = pause
        self.didRefresh = didRefresh
        self.isCurrent = isCurrent
        self.onMismatch = onMismatch
        self.client = client
        self.cache = cache
        self.locale = locale
        self.now = now
        let cached = cache?.load()
        accounts = cached?.accounts
        summaryFetchedAt = cached?.fetchedAt
        accountsFetchedAt = cached?.accountsFetchedAt ?? cached?.fetchedAt
        // No cached accounts (a refresh could not get them, or a file from before they were kept): the backend's
        // totals, with the "not checked" line, as after the failed refresh itself (summary.accounts-fallback).
        presentation = cached.map { value in
            value.accounts.map { SummaryPresentation(value.summary, totals: AccountTotals($0), locale: locale) }
                ?? SummaryPresentation(accountsUnavailable: value.summary, locale: locale)
        }
    }

    /// A line under the totals when they come from accounts older than the summary beside them (the last refresh
    /// could not fetch the accounts): says how old the totals are. nil when the accounts are as fresh as the summary.
    public func accountsNotice(at date: Date) -> String? {
        guard accounts != nil, let accountsFetchedAt, let summaryFetchedAt, accountsFetchedAt < summaryFetchedAt
        else { return nil }
        return
            "Accounts could not be refreshed: the totals were last checked \(DataAge(from: accountsFetchedAt, to: date).phrase)."
    }

    /// Age of the data shown, from the backend's last webhook, now.
    public var dataAge: DataAge? { dataAge(at: now()) }

    /// Age of the data at `date`: for a view that redraws on a clock (`TimelineView`), so the age keeps moving while
    /// the screen stays open or comes back from the background.
    public func dataAge(at date: Date) -> DataAge? {
        presentation?.lastWebhookAt.map { DataAge(from: $0, to: date) }
    }

    /// Banner text for the last error: it promises the last values only when some are on screen.
    public var banner: String? {
        guard let error else { return nil }
        guard presentation != nil, error == .unreachable || error == .timedOut else { return error.userMessage }
        return error.userMessage + " Showing the last values."
    }

    public func dismissSyncMessage() { syncMessage = nil }

    public func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let summary = try await client.summary()
            guard isCurrent() else { return }
            // The totals come from the accounts (docs/DECISIONS.md › suite.architecture). When they cannot be had,
            // the cached ones stand in; with none, the backend's totals are shown as such (summary.accounts-fallback).
            var fetched = false
            var fetchResult: Result<[Account], APIError> = .failure(.unreachable)
            do {
                let rows = try await client.accounts()
                accounts = rows
                fetched = true
                fetchResult = .success(rows)
            } catch .cancelled {
                return
            } catch {
                fetchResult = .failure(error)
            }
            guard isCurrent() else { return }
            if let accounts {
                let totals = AccountTotals(accounts)
                presentation = SummaryPresentation(summary, totals: totals, locale: locale)
                #if DEBUG
                    if fetched, let line = totals.mismatchDescription(summary) { onMismatch(line) }
                #endif
            } else {
                presentation = SummaryPresentation(accountsUnavailable: summary, locale: locale)
            }
            let stamp = now()
            summaryFetchedAt = stamp
            if fetched { accountsFetchedAt = stamp }  // else the accounts keep the time they were really fetched
            if accounts == nil { accountsFetchedAt = nil }
            cache?.save(
                CachedSummary(
                    summary: summary, fetchedAt: stamp, accounts: accounts, accountsFetchedAt: accountsFetchedAt))
            error = nil
            syncMessage = nil
            didRefresh(fetchResult, summary)
        } catch .cancelled {
            return
        } catch {
            if isCurrent() { self.error = error }
        }
    }

    /// Reloads, then watches the connections the backend is syncing (#109): the same bounds as the Banks screen.
    public func refreshAndWatch() async {
        await refresh()
        // A refresh cancelled by the screen leaving must not start a poll nothing would stop.
        guard !Task.isCancelled else { return }
        startPollingIfSyncing()
    }

    /// Reloads every `pollInterval` while a connection syncs, at most `maxPolls` times; stops when none does.
    public func startPollingIfSyncing() {
        pollTask?.cancel()
        guard isWatching else {
            pollTask = nil
            return
        }
        let (interval, bound, pause) = (pollInterval, maxPolls, pause)
        pollTask = Task { [weak self] in
            for _ in 0..<bound {
                guard let model = self, model.isWatching else { return }
                await pause(interval)
                guard !Task.isCancelled, let model = self else { return }
                await model.refresh()
                guard !Task.isCancelled else { return }
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Waits for the running polling to end; for tests.
    public func finishPolling() async { await pollTask?.value }

    private var isWatching: Bool { presentation?.syncing.isEmpty == false }

    /// The DEBUG log line of a mismatch: counts and currency codes only, never an amount.
    public static func log(_ line: String) {
        #if DEBUG
            #if canImport(os)
                Logger(subsystem: "WealthCore", category: "summary").debug("\(line, privacy: .public)")
            #else
                print(line)
            #endif
        #endif
    }

    /// Asks the backend to sync every bank. The new data arrives later by webhook, so this returns at once.
    public func refreshBanks() async {
        isSyncing = true
        defer { isSyncing = false }
        do {
            let ids = try await client.sync()
            error = nil
            let message =
                ids.isEmpty
                ? "No bank connection to refresh."
                : "Refresh started for \(ids.count) connection\(ids.count == 1 ? "" : "s"). New data arrives in a few minutes."
            syncMessage = message
            // The backend now lists them as syncing: reload to show it, keeping the answer above the reload.
            await refresh()
            guard !Task.isCancelled else { return }
            if error == nil { syncMessage = message }
            startPollingIfSyncing()
        } catch .cancelled {
            return
        } catch {
            syncMessage = nil
            self.error = error
        }
    }
}

extension APIError {
    /// One sentence for a banner: what happened and what to do. Never a body, a token or a host.
    public var userMessage: String {
        switch self {
        case .certificateRequired: "No client certificate on this iPhone. Import your .p12 in Settings."
        case .certificateRefused: "The backend refused this iPhone's certificate. Import a valid .p12."
        case .unreachable: "Backend unreachable."
        case .timedOut: "The backend did not answer in time."
        case .serverCertificateInvalid: "The backend's certificate is not trusted. Check its domain and certificate."
        case .secureConnectionFailed: "Secure connection to the backend failed."
        case .cancelled: "Refresh cancelled."
        case .protocolFailure: "The backend answered in a way the app does not understand."
        case .server(_, let status): "The backend returned an error (HTTP \(status))."
        case .badResponse: "The backend's answer could not be read. Is the app up to date?"
        case .invalidBaseURL: "The backend address must start with https://."
        }
    }
}
