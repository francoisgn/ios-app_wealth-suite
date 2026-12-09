#if DEBUG
    import Foundation
    import WealthCore

    /// Synthetic backend for simulator screenshots (`-fixtures` launch argument). Invented values only.
    /// `-fixtureScenario <name>` picks the state: `attention` (default), `allGood`, `waiting` (no webhook yet),
    /// `noAccounts`, `currencies` (summary only: several currencies and an unknown one), `unreachable`. `attention` and `allGood` serve a 24-month synthetic household on every `GET`
    /// route (`SyntheticBackend`, #53).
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
            let path = request.url.path
            if path == "/api/sync" { return HTTPReply(status: 202, body: Data(#"{"syncing": [1, 2, 3]}"#.utf8)) }
            if scenario == "attention" || scenario == "allGood" {
                let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
                let reply = Self.household(attention: scenario == "attention").reply(path: path, query: query)
                return HTTPReply(status: reply.status, body: reply.body)
            }
            switch path {
            case "/api/summary": return HTTPReply(status: 200, body: Data(summary.utf8))
            default: return HTTPReply(status: 404, body: Data())
            }
        }

        /// Built once per scenario: 24 months up to today, in the device's time zone.
        private static let attentionHousehold = SyntheticBackend(
            today: LocalDay(.now, in: .current), connectionNeedingAttention: true)
        private static let allGoodHousehold = SyntheticBackend(today: LocalDay(.now, in: .current))

        private static func household(attention: Bool) -> SyntheticBackend {
            attention ? attentionHousehold : allGoodHousehold
        }

        /// The states without a household (`waiting`, `noAccounts`, `currencies`).
        private var summary: String {
            let twoHoursAgo = #""\#(Date.now.addingTimeInterval(-7200).formatted(.iso8601))""#
            let bank = #"{"id": 1, "connector": "Banque Exemple", "state": null, "error": null}"#
            if scenario == "waiting" {
                return #"{"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": []}"#
            }
            if scenario == "currencies" {
                let totals = #"{"EUR": 48230.17, "USD": 1204.5, "?": -12.4}"#
                return
                    #"{"net_worth": \#(totals), "accounts": 6, "last_webhook_at": \#(twoHoursAgo), "connections": [\#(bank)]}"#
            }
            return #"{"net_worth": {}, "accounts": 0, "last_webhook_at": \#(twoHoursAgo), "connections": [\#(bank)]}"#
        }
    }
#endif
