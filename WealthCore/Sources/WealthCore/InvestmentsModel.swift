import Foundation
import Observation

/// State of the investments screen (#25). The last portfolio stays on screen when a refresh fails; the user's
/// classification changes apply at once and are written to the store.
@MainActor
@Observable
public final class InvestmentsModel {
    public private(set) var portfolio: Portfolio?
    /// The last refresh error, nil after a successful one. A cancelled refresh leaves it as it was.
    public private(set) var error: APIError?
    public private(set) var isLoading = false
    /// True when the last classification change could not be written to the phone.
    public private(set) var saveFailed = false

    private let client: APIClient
    private let store: any ClassificationStore
    private var overrides: ClassificationOverrides
    /// False while the stored overrides exist and could not be read: nothing is saved over them. The changes made
    /// meanwhile are kept in `unsaved` and merged into the stored overrides once they can be read.
    private var storeWasRead: Bool
    private var unsaved: [@MainActor (inout ClassificationOverrides) -> Void] = []
    /// Number of the refresh started last: an older one that answers late changes nothing.
    private var generation = 0
    private var accounts: [Account] = []
    private var investments: [Investment] = []

    public init(client: APIClient, store: any ClassificationStore) {
        self.client = client
        self.store = store
        let stored = store.load()
        overrides = stored ?? ClassificationOverrides()
        storeWasRead = stored != nil
    }

    /// Banner text: the classification change that was not saved, else the last refresh error. It promises the last
    /// values only when some are on screen. Never a body, a token or a host.
    public var banner: String? {
        if saveFailed { return "Your change could not be saved on this iPhone. It will be lost when the app closes." }
        guard let error else { return nil }
        let text = Self.message(for: error)
        guard portfolio != nil, error == .unreachable || error == .timedOut else { return text }
        return text + " Showing the last values."
    }

    /// Reads the accounts and the positions. The portfolio changes only when both arrived: never half of it.
    /// When two refreshes overlap, only the one started last changes the state.
    public func refresh() async {
        generation += 1
        let mine = generation
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            let accounts = try await client.accounts()
            let investments = try await client.investments()
            guard mine == generation else { return }
            self.accounts = accounts
            self.investments = investments
            rebuild()
            error = nil
        } catch .cancelled {
            return
        } catch {
            guard mine == generation else { return }
            self.error = error
        }
    }

    /// Sets the envelope of an account; nil goes back to the default. The unknown account has none to set.
    public func setEnvelope(_ envelope: Envelope?, for account: PortfolioAccount) {
        guard let id = account.accountID else { return }
        commit { $0.setEnvelope(envelope, forAccount: id) }
    }

    /// Sets the asset class of a line; nil goes back to the default.
    public func setAssetClass(_ assetClass: AssetClass?, for line: PortfolioLine) {
        switch line.source {
        case .position(let id): commit { $0.setAssetClass(assetClass, forInvestment: id) }
        case .account(let id): commit { $0.setAssetClass(assetClass, forAccount: id) }
        }
    }

    /// Applies a change and saves. While the stored overrides cannot be read, the change only applies in memory:
    /// saving would erase the choices already on the phone.
    private func commit(_ change: @escaping @MainActor (inout ClassificationOverrides) -> Void) {
        if !storeWasRead, var stored = store.load() {
            // Readable again: the stored choices first, then this session's changes in order.
            for earlier in unsaved { earlier(&stored) }
            overrides = stored
            unsaved = []
            storeWasRead = true
        }
        change(&overrides)
        if storeWasRead {
            saveFailed = !store.save(overrides)
        } else {
            unsaved.append(change)
            saveFailed = true
        }
        if portfolio != nil { rebuild() }
    }

    private func rebuild() {
        portfolio = Portfolio(accounts: accounts, investments: investments, overrides: overrides)
    }

    /// One sentence per error, the wording of the summary screen (PR #15, `APIError.userMessage`): to be replaced by
    /// that property once it is on the integration branch.
    private static func message(for error: APIError) -> String {
        switch error {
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
