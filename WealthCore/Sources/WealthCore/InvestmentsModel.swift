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
    private let isCurrent: @MainActor () -> Bool
    private var overrides: ClassificationOverrides
    /// False while the stored overrides exist and could not be read: nothing is saved over them. The changes made
    /// meanwhile are kept in `unsaved` and merged into the stored overrides once they can be read, which is tried
    /// again at every refresh and every change.
    private var storeWasRead: Bool
    /// True once the stored overrides turned out to be undecodable and were set aside, until a change is saved: the
    /// user's earlier choices are not applied, and the banner says so.
    private var storeWasSetAside = false
    private var unsaved: [@MainActor (inout ClassificationOverrides) -> Void] = []
    /// Number of the refresh started last: an older one that answers late changes nothing.
    private var generation = 0
    private var accounts: [Account] = []
    private var investments: [Investment] = []

    /// - Parameter isCurrent: false once the setup changed (certificate removed, other backend) while a refresh was in
    ///   flight: its answer is dropped.
    public init(
        client: APIClient, store: any ClassificationStore, isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        self.client = client
        self.isCurrent = isCurrent
        self.store = store
        switch store.read() {
        case .stored(let stored):
            overrides = stored
            storeWasRead = true
        case .setAside:
            overrides = ClassificationOverrides()
            storeWasRead = true
            storeWasSetAside = true
        case .unreadable:
            overrides = ClassificationOverrides()
            storeWasRead = false
        }
    }

    /// True while the classification stored on the phone cannot be read: the screen shows the default classes, and
    /// the count of items to classify includes what the user had already classified.
    public var overridesUnreadable: Bool { !storeWasRead }

    /// The envelope of an account: the user's own choice, else the default of its type. For the other screens that
    /// depend on it (#37); it changes with the choice made here.
    public func envelope(of account: Account) -> Envelope {
        Classifier(overrides: overrides).envelope(of: account)
    }

    /// Banner text: the stored classification that cannot be read, else the classification change that was not
    /// saved, else the last refresh error, else the stored classification that was set aside. It promises the last
    /// values only when some are on screen. Never a body, a token or a host.
    public var banner: String? {
        if overridesUnreadable {
            return "Your saved classification could not be read. Showing the default classes; "
                + "changes are kept until the app closes."
        }
        if saveFailed { return "Your change could not be saved on this iPhone. It will be lost when the app closes." }
        guard let error else {
            return storeWasSetAside
                ? "Your saved classification could not be read and was set aside. Showing the default classes." : nil
        }
        let text = error.userMessage
        guard portfolio != nil, error == .unreachable || error == .timedOut else { return text }
        return text + " Showing the last values."
    }

    /// Reads the stored classification again if it could not be read yet, and saves on it the changes made meanwhile.
    /// Nothing is asked to the backend: the Spending screen calls it too (#37).
    public func readClassificationIfNeeded() {
        guard readStoreAgain() else { return }
        if !unsaved.isEmpty { save() }
        unsaved = []
        if portfolio != nil { rebuild() }
    }

    /// Reads the accounts and the positions. The portfolio changes only when both arrived: never half of it.
    /// When two refreshes overlap, only the one started last changes the state.
    public func refresh() async {
        readClassificationIfNeeded()
        generation += 1
        let mine = generation
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            let accounts = try await client.accounts()
            let investments = try await client.investments()
            guard isCurrent(), mine == generation else { return }
            self.accounts = accounts
            self.investments = investments
            rebuild()
            error = nil
        } catch .cancelled {
            return
        } catch {
            guard isCurrent(), mine == generation else { return }
            self.error = error
        }
    }

    /// Sets the envelope of an account; nil goes back to the default. The unknown account has none to set.
    public func setEnvelope(_ envelope: Envelope?, for account: AccountHoldings) {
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
        if readStoreAgain() { unsaved = [] }
        change(&overrides)
        if storeWasRead {
            save()
        } else {
            unsaved.append(change)
            saveFailed = true
        }
        if portfolio != nil { rebuild() }
    }

    /// Once a change is saved, the file that was set aside is no longer worth a banner.
    private func save() {
        saveFailed = !store.save(overrides)
        if !saveFailed { storeWasSetAside = false }
    }

    /// While the stored overrides could not be read, tries again. Readable: the stored choices first, then this
    /// session's changes in order; the caller saves the result and forgets `unsaved`.
    /// - Returns: true when the stored overrides were read by this call.
    private func readStoreAgain() -> Bool {
        guard !storeWasRead else { return false }
        var stored = ClassificationOverrides()
        switch store.read() {
        case .stored(let overrides): stored = overrides
        case .setAside: storeWasSetAside = true
        case .unreadable: return false
        }
        for earlier in unsaved { earlier(&stored) }
        overrides = stored
        storeWasRead = true
        return true
    }

    private func rebuild() {
        portfolio = Portfolio(accounts: accounts, investments: investments, overrides: overrides)
    }
}
