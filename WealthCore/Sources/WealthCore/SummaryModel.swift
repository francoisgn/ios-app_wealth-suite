import Foundation
import Observation

/// State of the summary screen. The last values stay on screen when a refresh fails, with their age and the error
/// for the banner. Held in memory only: no bank data is written to disk.
@MainActor
@Observable
public final class SummaryModel {
    public private(set) var presentation: SummaryPresentation?
    /// The last refresh error, nil after a successful one. A cancelled refresh leaves it as it was.
    public private(set) var error: APIError?
    public private(set) var isLoading = false
    public private(set) var isSyncing = false
    /// Answer to "Refresh banks", shown once; nil when the last attempt failed (see `error`).
    public private(set) var syncMessage: String?

    private let client: APIClient
    private let locale: Locale
    private let now: @Sendable () -> Date

    public init(client: APIClient, locale: Locale = .current, now: @escaping @Sendable () -> Date = Date.init) {
        self.client = client
        self.locale = locale
        self.now = now
    }

    /// Age of the data shown, from the backend's last webhook.
    public var dataAge: DataAge? {
        presentation?.lastWebhookAt.map { DataAge(from: $0, to: now()) }
    }

    public func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            presentation = SummaryPresentation(try await client.summary(), locale: locale)
            error = nil
        } catch .cancelled {
            return
        } catch {
            self.error = error
        }
    }

    /// Asks the backend to sync every bank. The new data arrives later by webhook, so this returns at once.
    public func refreshBanks() async {
        isSyncing = true
        defer { isSyncing = false }
        do {
            let ids = try await client.sync()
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
        case .unreachable: "Backend unreachable. Showing the last values."
        case .timedOut: "The backend did not answer in time. Showing the last values."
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
