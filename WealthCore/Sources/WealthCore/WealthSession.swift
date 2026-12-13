import Foundation

/// The models of the screens that share one backend client, built together so no screen keeps another backend's data
/// (#47, #76) and so a refresh of the summary reaches the accounts too (#117).
@MainActor
public final class WealthSession {
    public let summary: SummaryModel
    public let banks: BankConnectionsModel
    public let accounts: AccountsModel

    public init(
        client: APIClient, orderStore: any AccountOrderStore, cache: (any SummaryCache)? = nil,
        locale: Locale = .current, now: @escaping @Sendable () -> Date = Date.init,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        let accounts = AccountsModel(client: client, store: orderStore, locale: locale, now: now)
        self.accounts = accounts
        // One pending add for both screens, outliving either (#109).
        let pending = PendingBankAdd(now: now)
        banks = BankConnectionsModel(client: client, pending: pending)
        summary = SummaryModel(
            client: client, cache: cache, locale: locale, now: now, isCurrent: isCurrent,
            didRefresh: { rows, summary in accounts.apply(rows, summary: summary) }, pending: pending)
    }
}
