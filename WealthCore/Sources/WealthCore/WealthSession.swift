import Foundation

/// The models of the screens that share one backend client, built together so no screen keeps another backend's data
/// (#47, #76) and so a refresh of the summary reaches the accounts too (#117).
@MainActor
public final class WealthSession {
    public let summary: SummaryModel
    public let banks: BankConnectionsModel
    public let accounts: AccountsModel
    /// The phone's copy of the transactions, for the account screens (#134).
    public let transactions: TransactionsModel

    public init(
        client: APIClient, orderStore: any AccountOrderStore, cache: (any SummaryCache)? = nil,
        transactionStore: any TransactionMirrorStore = InMemoryTransactionMirrorStore(), locale: Locale = .current,
        now: @escaping @Sendable () -> Date = Date.init,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        let accounts = AccountsModel(client: client, store: orderStore, locale: locale, now: now)
        self.accounts = accounts
        let transactions = TransactionsModel(client: client, store: transactionStore, now: now, isCurrent: isCurrent)
        self.transactions = transactions
        // One pending add for both screens, outliving either (#109).
        let pending = PendingBankAdd(now: now)
        banks = BankConnectionsModel(client: client, pending: pending)
        summary = SummaryModel(
            client: client, cache: cache, locale: locale, now: now, isCurrent: isCurrent,
            didRefresh: { rows, summary in
                accounts.apply(rows, summary: summary)
                // Every summary refresh (appear, pull, Refresh banks, polling) brings the transactions too (#134);
                // a pull already running makes this one return at once.
                Task { await transactions.refresh() }
            }, pending: pending)
    }
}
