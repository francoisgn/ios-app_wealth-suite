import Foundation
import Observation

/// State of the net worth history screen (issue #16). The rows kept on the phone are shown at once; a refresh
/// pulls what is new, and when it fails the screen keeps what it has, with the error for a banner.
@MainActor
@Observable
public final class NetWorthHistoryModel {
    /// The span of the chart.
    public var range: HistoryRange = .quarter
    /// The currency the user chose; nil, or a currency that left the history, shows `defaultCurrency`.
    public var currency: String?
    /// False once the backend answered that it does not have the endpoint (a version from before it): the app
    /// hides the screen. A later refresh that succeeds brings it back.
    public private(set) var isAvailable = true
    /// Whether the summary shows the entry to this screen (#16): never on a backend without the endpoint, and not
    /// before something is known of it (a history on the phone, or an answer), so the entry does not appear and then
    /// vanish. Any other error shows it: the screen explains the error.
    public var isOffered: Bool { isAvailable && (hasSynced || error != nil || !series.isEmpty) }
    /// The last refresh error, nil after a successful one. A cancelled refresh leaves it as it was.
    public private(set) var error: APIError?
    public private(set) var isLoading = false
    /// Whether a refresh reached the backend since the screen opened: tells "nothing yet" from "not asked yet".
    public private(set) var hasSynced = false

    /// The balances the phone keeps, for the equity of the properties (#144).
    private(set) var observations: [BalanceObservation] = []
    private var series: [String: [NetWorthPoint]] = [:]
    private let client: APIClient
    private let store: any BalanceHistoryStore
    private let timeZone: TimeZone
    private let now: @Sendable () -> Date
    private let isCurrent: @MainActor () -> Bool

    /// - Parameter isCurrent: false once the setup changed (certificate removed, other backend) while a pull was in
    ///   flight: its answer is dropped and nothing is written, so a wipe of the file is never undone.
    public init(
        client: APIClient, store: any BalanceHistoryStore, timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = Date.init,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        self.client = client
        self.store = store
        self.timeZone = timeZone
        self.now = now
        self.isCurrent = isCurrent
        observations = store.load().rows
        series = NetWorthSeries.daily(observations, through: now(), timeZone: timeZone)
    }

    /// The currencies of the history, the unknown one last.
    public var currencies: [String] { NetWorthSeries.ordered(series.keys) }

    /// The currency the screen opens on: the one with the largest net worth today in absolute value (the main
    /// currency of the household, whatever its code), the first of `currencies` when several are equal.
    private var defaultCurrency: String? {
        func size(_ code: String) -> Decimal { abs(series[code]?.last?.netWorth ?? 0) }
        var best: String?
        // Strictly larger only: of equal currencies the first listed stays.
        for code in currencies where best.map({ size(code) > size($0) }) ?? true {
            best = code
        }
        return best
    }

    /// What to draw: the chosen currency over the chosen range; nil while the phone holds no observation.
    public var history: NetWorthHistory? {
        guard let shown = currency.flatMap({ series[$0] == nil ? nil : $0 }) ?? defaultCurrency else { return nil }
        return NetWorthHistory(
            currency: shown, series: series[shown] ?? [], range: range, now: now(), timeZone: timeZone)
    }

    /// One sentence for the last error. It never carries a host or a body, and promises the stored history only
    /// when there is one. Nothing for a backend without the endpoint: the screen is hidden instead.
    public var banner: String? {
        guard let error, isAvailable else { return nil }
        let kept = !series.isEmpty
        switch error {
        case .unreachable, .timedOut:
            return kept
                ? "Backend unreachable. Showing the history kept on this iPhone."
                : "Backend unreachable. No history on this iPhone yet."
        case .certificateRequired, .certificateRefused:
            return "This iPhone's client certificate is missing or refused. The history was not updated."
        default:
            return kept
                ? "The history could not be updated. Showing the one kept on this iPhone."
                : "The history could not be loaded."
        }
    }

    /// Asks the backend only while it is not known to have the endpoint: called after every summary refresh, it tells
    /// whether to offer the screen without the user opening it. Once a pull succeeded, and until one fails, the
    /// screen does its own.
    /// - Parameter isPolling: a poll tick of the summary, which asks only while nothing was answered. After a 404 or
    ///   another error, the next appearance of the summary or the user's next refresh asks again.
    public func refreshIfUnknown(isPolling: Bool) async {
        guard !hasSynced || !isAvailable || error != nil else { return }
        if isPolling, !isAvailable || error != nil { return }
        await refresh()
    }

    /// Pulls the observations the phone does not have yet, keeps them and redraws. A call made while another is
    /// running does nothing (the screen asks at launch, on return to the foreground and on pull to refresh): two
    /// pulls from the same cursor would write the same rows twice over each other.
    public func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let before = store.load()
        var state = before
        var failure: APIError?
        do throws(APIError) {
            try await BalanceHistorySync.pull(client, into: &state)
        } catch {
            failure = error
        }
        guard isCurrent() else { return }
        // Pages pulled before a failure are kept too: the next refresh resumes after them.
        if state != before { store.save(state) }
        observations = state.rows
        series = NetWorthSeries.daily(observations, through: now(), timeZone: timeZone)
        switch failure {
        case nil:
            error = nil
            isAvailable = true
            hasSynced = true
        case .cancelled:
            return
        case .server(BalanceHistorySync.route, 404):
            isAvailable = false
        case .some(let failure):
            error = failure
        }
    }
}
