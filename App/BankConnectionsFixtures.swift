#if DEBUG
    import Foundation
    import SwiftUI
    import WealthCore

    /// The bank connections screen on invented data, for simulator screenshots without a backend. Launch arguments:
    /// `-bankConnectionsFixtures` opens it; `-bankConnectionsCallback <url>` makes every flow end at once with that
    /// callback instead of opening the browser (e.g. `patrimoine://powens-callback?connection_id=3` for the
    /// "syncing" notice, `…?error=server_error` for an error), and runs "Add a bank" once at launch so the result is on
    /// screen without a tap. `-bankConnectionsSyncing` adds one connection that is syncing for the first time and one
    /// that refreshes (#109), for screenshots of the loading rows. Without a callback argument, the flows open a
    /// fixture page in the real web authentication session.
    struct BankConnectionsFixtureRoot: View {
        static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-bankConnectionsFixtures") }

        @State private var model = BankConnectionsModel(
            client: APIClient(
                baseURL: try! BackendURL("https://backend.invalid"), transport: BankConnectionsFixtureTransport(),
                hasIdentity: { true }))

        var body: some View {
            NavigationStack { BankConnectionsView(model: model, simulatedSession: Self.simulatedSession) }
                .task {
                    if let session = Self.simulatedSession { await model.run(.connect, session: session) }
                }
        }

        private static var simulatedSession: ((URL) async -> WebSessionResult)? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-bankConnectionsCallback"), index + 1 < arguments.count,
                let url = URL(string: arguments[index + 1])
            else { return nil }
            return { _ in .callback(url) }
        }
    }

    /// Answers the routes the screen calls with invented values; never touches the network.
    private struct BankConnectionsFixtureTransport: Transport {
        /// Two syncing connections, with `-bankConnectionsSyncing`: a first sync and a refresh.
        private var syncingRows: String {
            guard ProcessInfo.processInfo.arguments.contains("-bankConnectionsSyncing") else { return "" }
            return """
                ,
                      {"id": 4, "connector": "New Bank", "state": null, "error": null, "last_update": null,
                       "syncing": true},
                      {"id": 5, "connector": "Refreshing Bank", "state": null, "error": null,
                       "last_update": "2026-12-12 18:00:00", "syncing": true}
                """
        }

        func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
            try? await Task.sleep(for: .milliseconds(300))
            let body: String
            switch request.url.path {
            case "/api/summary":
                body = """
                    {"net_worth": {"EUR": 1000}, "accounts": 3, "last_webhook_at": null, "connections": [
                      {"id": 1, "connector": "Example Bank", "state": null, "error": null,
                       "last_update": "2026-12-08 09:30:00"},
                      {"id": 2, "connector": "Sample Broker", "state": "SCARequired", "error": null, "last_update": null},
                      {"id": 3, "connector": "Demo Savings", "state": null, "error": "wrongpass",
                       "last_update": "2026-12-01 07:00:00"}\(syncingRows)]}
                    """
            case let path where path.hasPrefix("/api/webview/"):
                // A harmless page: there is no Powens behind the fixtures, so close the sheet to come back.
                body = #"{"url": "https://example.com/"}"#
            case "/api/sync":
                return HTTPReply(status: 202, body: Data(#"{"syncing": [1, 2, 3]}"#.utf8))
            default:
                return HTTPReply(status: 404, body: Data())
            }
            return HTTPReply(status: 200, body: Data(body.utf8))
        }
    }
#endif
