import SwiftUI
import WealthCore

/// Chooses the first screen: the summary when a backend address and a client certificate are set, the welcome screen
/// otherwise (#90), which opens the first-launch setup (#5, #6). The summary model lives here, so folding or unfolding an iPhone Duo (a size-class
/// change) keeps the data on screen; it is rebuilt, with no relaunch, whenever the setup changes the address or the
/// certificate.
struct RootView: View {
    @State private var setup: SetupModel
    @State private var model: SummaryModel?
    @State private var router = FirstScreenRouter()
    #if DEBUG
        @State private var accountsModel: AccountsModel? = RootView.fixtureAccountsModel()
    #endif

    init() {
        let setup = RootView.makeSetup()
        _setup = State(initialValue: setup)
        _model = State(initialValue: RootView.makeModel(setup))
    }

    var body: some View {
        Group {
            #if DEBUG
                // `-accounts` launch argument (with `-fixtures`): the accounts screen of #36, until the navigation of #35
                // gives it a place. `-accountsTab current|savings|investments|credit|toClassify` and `-accountsReorder`
                // open it on a tab or on the reorder sheet, for screenshots.
                if let accountsModel {
                    AccountsView(
                        model: accountsModel, tab: Self.fixtureAccountsTab,
                        isReordering: ProcessInfo.processInfo.arguments.contains("-accountsReorder"))
                } else {
                    summary
                }
            #else
                summary
            #endif
        }
        .onChange(of: setup.revision) {
            model = Self.makeModel(setup)
            router.backendChanged(hasBackend: model != nil)
        }
    }

    /// The summary once a backend is configured; otherwise the welcome screen and the flow it opened (#90).
    @ViewBuilder private var summary: some View {
        switch router.screen(hasBackend: model != nil) {
        case .summary:
            if let model { SummaryView(model: model, setup: setup) }
        case .welcome:
            WelcomeView(onAddBackend: { router.choose(.addBackend) })
        case .addBackend:
            SetupView(
                model: setup,
                onBack: {
                    // The picked file bytes do not outlive the flow.
                    setup.clearSelection()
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

        private static var fixtureAccountsTab: AccountsPresentation.Tab {
            UserDefaults.standard.string(forKey: "accountsTab").flatMap(AccountGroup.init(rawValue:)).map { .group($0) }
                ?? .all
        }
    #endif

    private static func makeModel(_ setup: SetupModel) -> SummaryModel? {
        #if DEBUG
            // `-fixtures` launch argument: synthetic data for simulator screenshots, no backend, no certificate.
            if ProcessInfo.processInfo.arguments.contains("-fixtures") {
                return SummaryModel(client: FixtureTransport.client())
            }
        #endif
        let cache = FileSummaryCache(directory: URL.applicationSupportDirectory)
        let store = KeychainIdentityStore()
        // Bank data goes with the certificate: no certificate, no cached summary or transactions left on the phone. Only when the
        // Keychain says there is none: while it gives no answer (phone locked, error), or holds a certificate the app
        // cannot read, the cache stays (the certificate still exists) and the setup screen shows.
        if store.presence() == .absent { OnDeviceBankData.wipe(in: URL.applicationSupportDirectory) }
        guard store.load() != nil else { return nil }
        guard let text = UserDefaults.standard.string(forKey: backendURLKey),
            let backend = try? BackendURL(text)
        else { return nil }
        let client = APIClient(
            baseURL: backend, transport: URLSessionTransport(backend: backend, store: store),
            hasIdentity: { store.load() != nil })
        // A refresh still in flight when the setup changes again (new address, certificate deleted) drops its answer.
        let revision = setup.revision
        return SummaryModel(client: client, cache: cache, isCurrent: { setup.revision == revision })
    }
}

#Preview {
    RootView()
}
