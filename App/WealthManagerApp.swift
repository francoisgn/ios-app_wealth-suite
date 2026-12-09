import SwiftUI

@main
struct WealthManagerApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
                // `-bankConnectionsFixtures`: the bank connections screen (#34) on invented data, for screenshots.
                if BankConnectionsFixtureRoot.isRequested { BankConnectionsFixtureRoot() } else { RootView() }
            #else
                RootView()
            #endif
        }
    }
}
