import SwiftUI
import WealthCore

@main
struct WealthManagerApp: App {
    /// Set when the launch asks for the net worth history (`NetWorthHistoryScreen.launchModel`). Kept here so
    /// folding or unfolding an iPhone Duo keeps the data on screen.
    @State private var history = NetWorthHistoryScreen.launchModel()

    var body: some Scene {
        WindowGroup {
            if let history {
                NetWorthHistoryScreen(model: history)
            } else {
                RootView()
            }
        }
    }
}
