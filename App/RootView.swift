import SwiftUI
import WealthCore

/// Chooses the first screen: the summary when a backend address and a client certificate are set, the setup
/// placeholder otherwise (settings screen: #5, #6). The summary model lives here, so folding or unfolding an iPhone
/// Duo (a size-class change) keeps the data on screen.
struct RootView: View {
    @State private var model: SummaryModel? = RootView.makeModel()

    var body: some View {
        if let model {
            SummaryView(model: model)
        } else {
            SetupView()
        }
    }

    /// UserDefaults key of the backend address; set by the settings screen (#6). Not a secret: the hostname stays on the
    /// device, never in git.
    static let backendURLKey = "backendURL"

    private static func makeModel() -> SummaryModel? {
        #if DEBUG
            // `-fixtures` launch argument: synthetic data for simulator screenshots, no backend, no certificate.
            if ProcessInfo.processInfo.arguments.contains("-fixtures") {
                return SummaryModel(client: FixtureTransport.client())
            }
        #endif
        let cache = FileSummaryCache(directory: URL.applicationSupportDirectory)
        let store = KeychainIdentityStore()
        // Bank data goes with the certificate: no certificate, no cached summary left on the phone. Only when the
        // Keychain says there is none: while it gives no answer (phone locked, error), or holds a certificate the app
        // cannot read, the cache stays (the certificate still exists) and the setup screen shows.
        if store.presence() == .absent { cache.clear() }
        guard store.load() != nil else { return nil }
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
