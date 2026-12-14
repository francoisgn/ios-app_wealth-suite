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
