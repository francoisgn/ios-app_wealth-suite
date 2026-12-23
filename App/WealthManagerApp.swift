import SwiftUI
import WealthCore

@main
struct WealthManagerApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
                // `-bankConnectionsFixtures`: the bank connections screen (#34) on invented data, for screenshots.
                // `-investmentsFixtures`: the investments screen (#25) on synthetic data, for simulator screenshots.
                // `-fixtures -screen history`: the net worth history (#16) on synthetic data, for simulator screenshots.
                if BankConnectionsFixtureRoot.isRequested {
                    BankConnectionsFixtureRoot()
                } else if InvestmentsFixtureRoot.isRequested {
                    InvestmentsFixtureRoot()
                } else if SpendingFixtureRoot.isRequested {  // `-spendingFixtures`: the spending screen (#38)
                    SpendingFixtureRoot()
                } else if NetWorthHistoryFixtureRoot.isRequested {
                    NetWorthHistoryFixtureRoot()
                } else {
                    RootView()
                }
            #else
                RootView()
            #endif
        }
    }
}
