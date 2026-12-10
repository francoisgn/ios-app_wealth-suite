import Foundation
import Observation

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

    /// - Parameter cache: the last summary is shown from it at once, and every successful refresh is written to it.
    /// - Parameter isCurrent: false once the address or the certificate this model was built for has changed (or the
    ///   certificate was deleted): a refresh still in flight then drops its answer instead of showing it or writing
    ///   it back to the cache after the bank data was wiped.
    public init(
        client: APIClient, cache: (any SummaryCache)? = nil, locale: Locale = .current,
        now: @escaping @Sendable () -> Date = Date.init, isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        self.isCurrent = isCurrent
        self.client = client
        self.cache = cache
        self.locale = locale
        self.now = now
        presentation = cache?.load().map { SummaryPresentation($0.summary, locale: locale) }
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
            presentation = SummaryPresentation(summary, locale: locale)
            cache?.save(CachedSummary(summary: summary, fetchedAt: now()))
            error = nil
            syncMessage = nil
        } catch .cancelled {
            return
        } catch {
            if isCurrent() { self.error = error }
        }
    }

    /// Asks the backend to sync every bank. The new data arrives later by webhook, so this returns at once.
    public func refreshBanks() async {
        isSyncing = true
        defer { isSyncing = false }
        do {
            let ids = try await client.sync()
            error = nil
            syncMessage =
                ids.isEmpty
                ? "No bank connection to refresh."
                : "Refresh started for \(ids.count) connection\(ids.count == 1 ? "" : "s"). New data arrives in a few minutes."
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
