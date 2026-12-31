import SwiftUI
import WealthCore

/// Chooses the first screen: the summary when a backend address and a client certificate are set, the welcome screen
/// otherwise (#90), which opens the first-launch setup (#5, #6). The models of the summary, the accounts and the banks
/// screens live here, so folding or unfolding an iPhone Duo (a size-class
/// change) keeps the data on screen; it is rebuilt, with no relaunch, whenever the setup changes the address or the
/// certificate.
struct RootView: View {
    @State private var setup: SetupModel
    @State private var session: WealthSession?
    @State private var router = FirstScreenRouter()
    #if DEBUG
        @State private var accountsModel: AccountsModel? = RootView.fixtureAccountsModel()
    #endif

    init() {
        let setup = RootView.makeSetup()
        _setup = State(initialValue: setup)
        _session = State(initialValue: RootView.makeSession(setup))
    }

    var body: some View {
        Group {
            #if DEBUG
                // `-accounts` launch argument (with `-fixtures`): the accounts screen of #36, until the navigation of #35
                // gives it a place. `-accountsTab current|savings|investments|credit|toClassify` and `-accountsReorder`
                // open it on a tab or on the reorder sheet, for screenshots.
                if let accountsModel {
                    NavigationStack {
                        AccountsView(
                            model: accountsModel, tab: Self.fixtureAccountsTab,
                            isReordering: ProcessInfo.processInfo.arguments.contains("-accountsReorder")
                        )
                        .navigationDestination(for: AccountTransactionsDestination.self) { destination in
                            AccountTransactionsView(
                                destination: destination, transactions: Self.fixtureTransactions,
                                userData: Self.fixtureUserData)
                        }
                        .navigationDestination(for: UnknownCreditsDestination.self) { _ in
                            UnknownCreditsView(credits: accountsModel.presentation?.unknownCredits ?? [])
                        }
                    }
                } else {
                    summary
                }
            #else
                summary
            #endif
        }
        .onChange(of: setup.revision) {
            session = Self.makeSession(setup)
            router.backendChanged(hasBackend: session != nil)
        }
    }

    /// The summary once a backend is configured; otherwise the welcome screen and the flow it opened (#90).
    @ViewBuilder private var summary: some View {
        switch router.screen(hasBackend: session != nil) {
        case .summary:
            if let session {
                SummaryView(
                    model: session.summary, setup: setup, banks: session.banks, accounts: session.accounts,
                    transactions: session.transactions, userData: session.userData,
                    investments: session.investments, history: session.history, spending: session.spending,
                    realEstate: session.realEstate)
            }
        case .welcome:
            WelcomeView(onAddBackend: { router.choose(.addBackend) })
        case .addBackend:
            SetupView(
                model: setup,
                onBack: {
                    // The picked file bytes do not outlive the flow.
                    setup.clearSelection()
                    setup.dismissNotice()
                    router.back()
                })
        }
    }

    /// UserDefaults key of the backend address; set by the settings screen (#6). Not a secret: the hostname stays on the
    /// device, never in git.
    static let backendURLKey = "backendURL"

    private static func makeSetup() -> SetupModel {
        SetupModel(
            manager: ClientCertificateManager(importer: SecurityPKCS12Importer(), store: KeychainIdentityStore()),
            addresses: UserDefaultsAddressStore(key: backendURLKey),
            // Bank data goes with the certificate (CLAUDE.md › On-device data).
            wipeBankData: { OnDeviceBankData.wipe(in: URL.applicationSupportDirectory) },
            wipeBackendData: { OnDeviceBankData.wipeBackendData(in: URL.applicationSupportDirectory) })
    }

    #if DEBUG
        /// The order of the fixtures lives in its own folder, so a screenshot run never touches a real saved order.
        private static func fixtureAccountsModel() -> AccountsModel? {
            let arguments = ProcessInfo.processInfo.arguments
            guard arguments.contains("-fixtures"), arguments.contains("-accounts") else { return nil }
            let directory = URL.applicationSupportDirectory.appending(path: "fixtures")
            return AccountsModel(
                client: FixtureTransport.client(), store: FileAccountOrderStore(directory: directory))
        }

        /// The fixtures' transactions, kept in memory only (#134).
        private static let fixtureTransactions = TransactionsModel(
            client: FixtureTransport.client(), store: InMemoryTransactionMirrorStore())

        /// The fixtures' own data, kept in memory only (#111). Alone here: the worth tile of this screen does not
        /// follow it, the one of the whole app (`-fixtures` without `-accounts`) does.
        private static let fixtureUserData = UserDataModel(
            client: FixtureTransport.client(), store: InMemoryUserDataStore(), queueStore: InMemoryEditQueueStore())

        private static var fixtureAccountsTab: AccountsPresentation.Tab {
            UserDefaults.standard.string(forKey: "accountsTab").flatMap(AccountGroup.init(rawValue:)).map { .group($0) }
                ?? .all
        }
    #endif

    private static func makeSession(_ setup: SetupModel) -> WealthSession? {
        let directory = URL.applicationSupportDirectory
        #if DEBUG
            // `-fixtures` launch argument: synthetic data for simulator screenshots, no backend, no certificate. The
            // order, the classification and the accounts counted live in their own folder, so a screenshot run never touches a real saved file.
            if ProcessInfo.processInfo.arguments.contains("-fixtures") {
                let client = FixtureTransport.client()
                let fixtures = directory.appending(path: "fixtures")
                return WealthSession(
                    client: client, orderStore: FileAccountOrderStore(directory: fixtures),
                    editQueueStore: InMemoryEditQueueStore(FixtureTransport.editQueue()),
                    classificationStore: FileClassificationStore(directory: fixtures),
                    historyStore: InMemoryBalanceHistoryStore(),
                    spendingScopeStore: FileAnalysisScopeStore(directory: fixtures))
            }
        #endif
        let cache = FileSummaryCache(directory: directory)
        let store = KeychainIdentityStore()
        // Bank data goes with the certificate: no certificate, no cached summary or transactions left on the phone. Only when the
        // Keychain says there is none: while it gives no answer (phone locked, error), or holds a certificate the app
        // cannot read, the cache stays (the certificate still exists) and the welcome screen shows.
        if store.presence() == .absent { OnDeviceBankData.wipe(in: directory) }
        guard store.load() != nil else { return nil }
        guard let text = UserDefaults.standard.string(forKey: backendURLKey),
            let backend = try? BackendURL(text)
        else { return nil }
        let client = APIClient(
            baseURL: backend, transport: URLSessionTransport(backend: backend, store: store),
            hasIdentity: { store.load() != nil })
        // A refresh still in flight when the setup changes again (new address, certificate deleted) drops its answer.
        let revision = setup.revision
        // The order lives in the same folder `OnDeviceBankData.wipe` cleans: it goes with the certificate.
        return WealthSession(
            client: client, orderStore: FileAccountOrderStore(directory: directory), cache: cache,
            transactionStore: FileTransactionMirrorStore(directory: directory),
            userDataStore: FileUserDataStore(directory: directory),
            editQueueStore: FileEditQueueStore(directory: directory),
            // The user's corrections: `OnDeviceBankData.wipe` leaves them (#32).
            classificationStore: FileClassificationStore(directory: directory),
            historyStore: FileBalanceHistoryStore(directory: directory),
            spendingScopeStore: FileAnalysisScopeStore(directory: directory),
            isCurrent: { setup.revision == revision })
    }
}

#Preview {
    RootView()
}
