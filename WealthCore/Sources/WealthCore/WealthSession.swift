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
    /// The positions and the user's classification of them (#32).
    public let investments: InvestmentsModel
    /// The net worth over time (#16).
    public let history: NetWorthHistoryModel
    /// Where the money went, by category (#38), over the transactions, the summary's accounts and the user data.
    public let spending: SpendingModel
    /// The user's properties and the credits set against them (#144).
    public let realEstate: RealEstateModel

    /// The stores of the edit queue, of the classification, of the history and of the accounts counted in the spending
    /// have no default: a caller that forgot one would lose what the user did at the next launch, in silence.
    /// - Parameter pause: the wait between two polls of the summary; for tests.
    public init(
        client: APIClient, orderStore: any AccountOrderStore, cache: (any SummaryCache)? = nil,
        transactionStore: any TransactionMirrorStore = InMemoryTransactionMirrorStore(),
        userDataStore: any UserDataStore = InMemoryUserDataStore(),
        editQueueStore: any EditQueueStore,
        classificationStore: any ClassificationStore, historyStore: any BalanceHistoryStore,
        spendingScopeStore: any AnalysisScopeStore, locale: Locale = .current,
        now: @escaping @Sendable () -> Date = Date.init,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        let accounts = AccountsModel(client: client, store: orderStore, locale: locale, now: now)
        self.accounts = accounts
        let transactions = TransactionsModel(client: client, store: transactionStore, now: now, isCurrent: isCurrent)
        self.transactions = transactions
        let userData = UserDataModel(
            client: client, store: userDataStore, queueStore: editQueueStore, now: now, isCurrent: isCurrent)
        self.userData = userData
        let investments = InvestmentsModel(client: client, store: classificationStore, isCurrent: isCurrent)
        self.investments = investments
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
                // The edits waiting are sent, then the user's own data is read again (#111).
                Task { await userData.sync() }
                // Tells whether the backend has a history, for the summary's entry (#16).
                Task { await history.refreshIfUnknown(isPolling: isPolling) }
            }, pause: pause, pending: pending)
        spending = SpendingModel(
            transactions: transactions, accounts: { [weak summary] in summary?.knownAccounts }, userData: userData,
            locale: locale, now: now, isCurrent: isCurrent, envelope: { investments.envelope(of: $0) },
            readEnvelopes: { investments.readClassificationIfNeeded() },
            scopeStore: spendingScopeStore)
        realEstate = RealEstateModel(
            client: client, userData: userData, accounts: { [weak summary] in summary?.knownAccounts },
            history: history, locale: locale, now: now, isCurrent: isCurrent)
        // The credit types and the properties the user sets move the worth tile of both screens at once (#143, #168).
        let follow = { @MainActor [weak summary, weak accounts, weak userData] in
            guard let userData else { return }
            let types = userData.creditTypes
            let properties = userData.propertyBook
            summary?.apply(creditTypes: types)
            summary?.apply(properties: properties)
            accounts?.apply(creditTypes: types)
            accounts?.apply(properties: properties)
        }
        userData.didChange = follow
        follow()
    }
}
