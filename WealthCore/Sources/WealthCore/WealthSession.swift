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
    /// The positions and the user's classification of them (#32).
    public let investments: InvestmentsModel
    /// The net worth over time (#16).
    public let history: NetWorthHistoryModel

    /// The stores of the classification and of the history have no default: a caller that forgot the first would lose
    /// the user's corrections at the next launch, in silence.
    /// - Parameter pause: the wait between two polls of the summary; for tests.
    public init(
        client: APIClient, orderStore: any AccountOrderStore, cache: (any SummaryCache)? = nil,
        transactionStore: any TransactionMirrorStore = InMemoryTransactionMirrorStore(),
        classificationStore: any ClassificationStore, historyStore: any BalanceHistoryStore, locale: Locale = .current,
        now: @escaping @Sendable () -> Date = Date.init,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        let accounts = AccountsModel(client: client, store: orderStore, locale: locale, now: now)
        self.accounts = accounts
        let transactions = TransactionsModel(client: client, store: transactionStore, now: now, isCurrent: isCurrent)
        self.transactions = transactions
        investments = InvestmentsModel(client: client, store: classificationStore, isCurrent: isCurrent)
        let history = NetWorthHistoryModel(client: client, store: historyStore, now: now, isCurrent: isCurrent)
        self.history = history
        // One pending add for both screens, outliving either (#109).
        let pending = PendingBankAdd(now: now)
        banks = BankConnectionsModel(client: client, pending: pending)
        summary = SummaryModel(
            client: client, cache: cache, locale: locale, now: now, isCurrent: isCurrent,
            didRefresh: { rows, summary, isPolling in
                accounts.apply(rows, summary: summary)
                // Every summary refresh (appear, pull, Refresh banks, polling) brings the transactions too (#134);
                // a pull already running makes this one return at once.
                Task { await transactions.refresh() }
                // Tells whether the backend has a history, for the summary's entry (#16).
                Task { await history.refreshIfUnknown(isPolling: isPolling) }
            }, pause: pause, pending: pending)
    }
}
