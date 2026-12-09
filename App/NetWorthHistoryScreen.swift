import SwiftUI
import WealthCore

/// Entry to the net worth history (issue #16) until the summary screen (#7) links to it: the launch argument
/// `-screen history` opens it instead of the first screen. When the backend has no history endpoint the screen is
/// hidden and the first screen shows, as if the argument was not given.
struct NetWorthHistoryScreen: View {
    let model: NetWorthHistoryModel

    var body: some View {
        if model.isAvailable {
            NavigationStack { NetWorthHistoryView(model: model) }
        } else {
            RootView()
        }
    }

    /// UserDefaults key of the backend address, the one the summary screen reads (#7; set by the settings screen,
    /// #6, or passed as `-backendURL https://…`). Not a secret: the hostname stays on the device, never in git.
    private static let backendURLKey = "backendURL"

    /// The model of the screen when the launch asks for it and a backend address and a certificate are set; nil
    /// otherwise. Called at every launch, because it also keeps the rule that bank data goes with the
    /// certificate: no certificate, no balance history left on the phone. The history is removed only when the
    /// Keychain says there is none; while it gives no answer (phone locked) the history stays and no screen is built.
    @MainActor
    static func launchModel() -> NetWorthHistoryModel? {
        let wanted = UserDefaults.standard.string(forKey: "screen") == "history"
        #if DEBUG
            // `-fixtures` launch argument: synthetic data for simulator screenshots, no backend, no certificate.
            if ProcessInfo.processInfo.arguments.contains("-fixtures") {
                let scenario = UserDefaults.standard.string(forKey: "fixtureScenario") ?? "history"
                return wanted ? NetWorthHistoryFixtures.model(scenario: scenario) : nil
            }
        #endif
        let history = FileBalanceHistoryStore(directory: URL.applicationSupportDirectory)
        let identity = KeychainIdentityStore()
        let presence = identity.presence()
        history.clearIfNoCertificate(presence)
        guard presence == .present, wanted, let text = UserDefaults.standard.string(forKey: backendURLKey),
            let backend = try? BackendURL(text)
        else { return nil }
        let client = APIClient(
            baseURL: backend, transport: URLSessionTransport(backend: backend, store: identity),
            hasIdentity: { identity.load() != nil })
        return NetWorthHistoryModel(client: client, store: history)
    }
}
