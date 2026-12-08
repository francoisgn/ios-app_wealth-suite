import SwiftUI

@main
struct WealthManagerApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
                // `-investmentsFixtures`: the investments screen (#25) on synthetic data, for simulator screenshots.
                if InvestmentsFixtureRoot.isRequested { InvestmentsFixtureRoot() } else { RootView() }
            #else
                RootView()
            #endif
        }
    }
}
