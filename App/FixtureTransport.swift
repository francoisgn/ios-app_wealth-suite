#if DEBUG
    import Foundation
    import WealthCore

    /// Synthetic backend for simulator screenshots (`-fixtures` launch argument). Invented values only.
    /// `-fixtureScenario <name>` picks the state: `attention` (default), `allGood`, `waiting` (no webhook yet),
    /// `noAccounts`, `unreachable`.
    struct FixtureTransport: Transport {
        let scenario = UserDefaults.standard.string(forKey: "fixtureScenario") ?? "attention"

        static func client() -> APIClient {
            // swift-format-ignore: NeverUseForceTry (constant, valid https URL)
            let url = try! BackendURL("https://fixtures.invalid")
            return APIClient(baseURL: url, transport: FixtureTransport(), hasIdentity: { true })
        }

        func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
            try? await Task.sleep(for: .milliseconds(400))
            if scenario == "unreachable" { throw .unreachable }
            switch request.url.path {
            case "/api/summary": return HTTPReply(status: 200, body: Data(summary.utf8))
            case "/api/sync": return HTTPReply(status: 202, body: Data(#"{"syncing": [1, 2]}"#.utf8))
            default: return HTTPReply(status: 404, body: Data())
            }
        }

        private var summary: String {
            let twoHoursAgo = #""\#(Date.now.addingTimeInterval(-7200).formatted(.iso8601))""#
            let bank = #"{"id": 1, "connector": "Banque Exemple", "state": null, "error": null}"#
            let broker = #"{"id": 2, "connector": "Courtier Test", "state": "SCARequired", "error": null}"#
            let totals = #"{"EUR": 48230.17, "USD": 1204.5, "?": -12.4}"#
            switch scenario {
            case "waiting":
                return #"{"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": []}"#
            case "noAccounts":
                return
                    #"{"net_worth": {}, "accounts": 0, "last_webhook_at": \#(twoHoursAgo), "connections": [\#(bank)]}"#
            case "allGood":
                return
                    #"{"net_worth": \#(totals), "accounts": 6, "last_webhook_at": \#(twoHoursAgo), "connections": [\#(bank)]}"#
            default:
                return #"""
                    {"net_worth": \#(totals), "accounts": 6, "last_webhook_at": \#(twoHoursAgo),
                     "connections": [\#(bank), \#(broker)]}
                    """#
            }
        }
    }
#endif
