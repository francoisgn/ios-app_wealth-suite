import SwiftUI
import WealthCore

@main
struct WealthManagerApp: App {
    /// Set when the launch asks for the net worth history (`NetWorthHistoryScreen.launchModel`). Kept here so
    /// folding or unfolding an iPhone Duo keeps the data on screen.
    @State private var history = NetWorthHistoryScreen.launchModel()

    var body: some Scene {
        WindowGroup {
            #if DEBUG
                // `-bankConnectionsFixtures`: the bank connections screen (#34) on invented data, for screenshots.
                // `-investmentsFixtures`: the investments screen (#25) on synthetic data, for simulator screenshots.
                if BankConnectionsFixtureRoot.isRequested {
                    BankConnectionsFixtureRoot()
                } else if InvestmentsFixtureRoot.isRequested {
                    InvestmentsFixtureRoot()
                } else if SpendingFixtureRoot.isRequested {  // `-spendingFixtures`: the spending screen (#38)
                    SpendingFixtureRoot()
                } else {
                    root
                }
            #else
                root
            #endif
        }
    }

    @ViewBuilder private var root: some View {
        if let history {
            NetWorthHistoryScreen(model: history)
        } else {
            RootView()
        }
    }
}
