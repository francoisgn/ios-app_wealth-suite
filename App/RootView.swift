import SwiftUI
import WealthCore

/// Chooses the first screen: the summary when a backend address and a client certificate are set, the first-launch
/// setup otherwise (#5, #6). The summary model lives here, so folding or unfolding an iPhone Duo (a size-class
/// change) keeps the data on screen; it is rebuilt, with no relaunch, whenever the setup changes the address or the
/// certificate.
struct RootView: View {
    @State private var setup = RootView.makeSetup()
    @State private var model: SummaryModel? = RootView.makeModel()

    var body: some View {
        Group {
            if let model {
                SummaryView(model: model, setup: setup)
            } else {
                SetupView(model: setup)
            }
        }
        .onChange(of: setup.revision) { model = Self.makeModel() }
    }

    /// UserDefaults key of the backend address; set by the settings screen (#6). Not a secret: the hostname stays on the
    /// device, never in git.
    static let backendURLKey = "backendURL"

    private static func makeSetup() -> SetupModel {
        SetupModel(
            manager: ClientCertificateManager(importer: SecurityPKCS12Importer(), store: KeychainIdentityStore()),
            addresses: UserDefaultsAddressStore(key: backendURLKey),
            // Bank data goes with the certificate (CLAUDE.md › On-device data).
            wipeBankData: { FileSummaryCache(directory: URL.applicationSupportDirectory).clear() })
    }

    private static func makeModel() -> SummaryModel? {
        #if DEBUG
            // `-fixtures` launch argument: synthetic data for simulator screenshots, no backend, no certificate.
            if ProcessInfo.processInfo.arguments.contains("-fixtures") {
                return SummaryModel(client: FixtureTransport.client())
            }
        #endif
        let cache = FileSummaryCache(directory: URL.applicationSupportDirectory)
        let store = KeychainIdentityStore()
        // Bank data goes with the certificate: no certificate, no cached summary left on the phone.
        guard store.load() != nil else {
            cache.clear()
            return nil
        }
        guard let text = UserDefaults.standard.string(forKey: backendURLKey),
            let backend = try? BackendURL(text)
        else { return nil }
        let client = APIClient(
            baseURL: backend, transport: URLSessionTransport(backend: backend, store: store),
            hasIdentity: { store.load() != nil })
        return SummaryModel(client: client, cache: cache)
    }
}

#Preview {
    RootView()
}
