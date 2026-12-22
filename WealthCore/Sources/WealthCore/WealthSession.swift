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
    /// The user's own data and the edits on their way to the backend (#111).
    public let userData: UserDataModel

    public init(
        client: APIClient, orderStore: any AccountOrderStore, cache: (any SummaryCache)? = nil,
        transactionStore: any TransactionMirrorStore = InMemoryTransactionMirrorStore(),
        userDataStore: any UserDataStore = InMemoryUserDataStore(),
        editQueueStore: any EditQueueStore = InMemoryEditQueueStore(), locale: Locale = .current,
        now: @escaping @Sendable () -> Date = Date.init,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        let accounts = AccountsModel(client: client, store: orderStore, locale: locale, now: now)
        self.accounts = accounts
        let transactions = TransactionsModel(client: client, store: transactionStore, now: now, isCurrent: isCurrent)
        self.transactions = transactions
        let userData = UserDataModel(
            client: client, store: userDataStore, queueStore: editQueueStore, now: now, isCurrent: isCurrent)
        self.userData = userData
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
                // The edits waiting are sent, then the user's own data is read again (#111).
                Task { await userData.sync() }
            }, pending: pending)
        // The credit types the user sets move the worth tile of both screens at once (#143).
        let follow = { @MainActor [weak summary, weak accounts, weak userData] in
            guard let types = userData?.creditTypes else { return }
            summary?.apply(creditTypes: types)
            accounts?.apply(creditTypes: types)
        }
        userData.didChange = follow
        follow()
    }
}
