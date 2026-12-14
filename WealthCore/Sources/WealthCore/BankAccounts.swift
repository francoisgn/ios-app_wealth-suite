import Foundation

/// What the screen of one bank shows (#123): that bank's accounts, built by `AccountsPresentation` (same groups,
/// order, rows and greying as the Accounts screen, filtered by `id_connection`), and a sentence when there is none.
public struct BankAccounts: Equatable, Sendable {
    /// nil until the accounts have been loaded once; a failed reload keeps the last one.
    public let presentation: AccountsPresentation?
    /// Said instead of the list when the bank has no account: a first sync that is running, or a bank with none.
    /// nil when there are accounts, or nothing was loaded yet (the screen then waits, or shows the load error).
    public let emptyText: String?

    static let firstSyncText = "First sync running: accounts appear when it ends."
    static let noAccountText = "No account for this bank."
}

extension AccountsModel {
    /// The accounts of one bank from the list this model already holds (no request of its own), so the figures are
    /// the ones of the Accounts screen and a failed reload leaves the last list in place.
    /// - Parameter syncStatus: the bank's `Connection.syncStatus`, nil when it is not syncing or not listed.
    public func bankAccounts(connectionID: Int, syncStatus: SyncStatus?) -> BankAccounts {
        guard let presentation = presentation(forConnection: connectionID) else {
            return BankAccounts(presentation: nil, emptyText: nil)
        }
        guard presentation.groups.isEmpty else { return BankAccounts(presentation: presentation, emptyText: nil) }
        let text = syncStatus?.kind == .firstSync ? BankAccounts.firstSyncText : BankAccounts.noAccountText
        return BankAccounts(presentation: presentation, emptyText: text)
    }
}

/// The state of one bank's screen (#123). It watches the sync of its connection through the Banks model (`appear()`
/// loads and polls with the same bound and guards as the Banks screen, #109), and reloads the accounts when the
/// connection stops syncing, so a first sync that ends fills the list without a pull. Pushing this screen stops the
/// Banks screen's own polling (its `onDisappear`): this model takes the watch over.
@MainActor
public final class BankAccountsModel {
    public let connectionID: Int
    private let accounts: AccountsModel
    private let banks: BankConnectionsModel
    private var wasSyncing = false
    private var reloads: [Task<Void, Never>] = []

    public init(connectionID: Int, accounts: AccountsModel, banks: BankConnectionsModel) {
        self.connectionID = connectionID
        self.accounts = accounts
        self.banks = banks
    }

    public var connection: Connection? { banks.connections.first { $0.id == connectionID } }

    /// What the screen shows now.
    public var content: BankAccounts {
        accounts.bankAccounts(connectionID: connectionID, syncStatus: connection?.syncStatus)
    }

    /// The screen appeared: reloads the connections (and polls while one syncs) and the accounts.
    public func appear() {
        wasSyncing = connection?.syncing ?? false
        banks.didLoad = { [weak self] in self?.connectionsLoaded() }
        banks.appear()
        reload()
    }

    /// The screen was left: no poll goes on, and a sync that ends later reloads nothing.
    public func disappear() {
        banks.didLoad = nil
        banks.disappear()
    }

    /// Pull to refresh: the connections, then the accounts.
    public func refresh() async {
        await banks.load()
        await accounts.refresh()
    }

    /// Waits for the reloads started so far; for tests.
    public func finishReload() async {
        for task in reloads { await task.value }
    }

    private func connectionsLoaded() {
        let syncing = connection?.syncing ?? false
        defer { wasSyncing = syncing }
        if wasSyncing && !syncing { reload() }
    }

    private func reload() {
        reloads.append(Task { [accounts] in await accounts.refresh() })
    }
}
