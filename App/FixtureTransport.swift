#if DEBUG
    import Foundation
    import WealthCore

    /// Synthetic backend for simulator screenshots (`-fixtures` launch argument). Invented values only.
    /// `-fixtureScenario <name>` picks the state: `attention` (default), `allGood`, `waiting` (no webhook yet),
    /// `noAccounts`, `currencies` (several currencies and an unknown one), `accountsUnavailable` (the `currencies`
    /// summary while `/api/accounts` answers 503), `unreachable`. `attention` and `allGood` serve a 24-month synthetic
    /// household on every `GET` route (`SyntheticBackend`, #53).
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
            case "/api/accounts":
                // `accountsUnavailable`: the summary answers, the accounts do not (summary.accounts-fallback).
                return scenario == "accountsUnavailable"
                    ? HTTPReply(status: 503, body: Data()) : HTTPReply(status: 200, body: Data(accounts.utf8))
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

        /// The accounts behind `summary` for the states without a household: the phone computes the totals from
        /// them (#19), so they add up to the summary's (`currencies`: EUR 48230.17, USD 1204.50, unknown -12.40, six
        /// accounts). `waiting` and `noAccounts` have none.
        private var accounts: String {
            guard scenario == "currencies" else { return #"{"accounts": []}"# }
            return """
                {"accounts": [
                {"id": 1, "name": "Compte 1", "type": "checking", "balance": 20000, "currency": "EUR", "disabled": false},
                {"id": 2, "name": "Compte 2", "type": "savings", "balance": 15000, "currency": "EUR", "disabled": false},
                {"id": 3, "name": "Compte 3", "type": "savings", "balance": 8000, "currency": "EUR", "disabled": false},
                {"id": 4, "name": "Compte 4", "type": "checking", "balance": 5230.17, "currency": "EUR", "disabled": false},
                {"id": 5, "name": "Compte 5", "type": "checking", "balance": 1204.5, "currency": "USD", "disabled": false},
                {"id": 6, "name": "Compte 6", "type": "checking", "balance": -12.4, "currency": null, "disabled": false}
                ]}
                """
        }

        /// The states without a household (`waiting`, `noAccounts`, `currencies`).
        private var summary: String {
            let twoHoursAgo = #""\#(Date.now.addingTimeInterval(-7200).formatted(.iso8601))""#
            let bank = #"{"id": 1, "connector": "Banque Exemple", "state": null, "error": null}"#
            if scenario == "waiting" {
                return #"{"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": []}"#
            }
            if scenario == "currencies" || scenario == "accountsUnavailable" {
                let totals = #"{"EUR": 48230.17, "USD": 1204.5, "?": -12.4}"#
                return
                    #"{"net_worth": \#(totals), "accounts": 6, "last_webhook_at": \#(twoHoursAgo), "connections": [\#(bank)]}"#
            }
            return #"{"net_worth": {}, "accounts": 0, "last_webhook_at": \#(twoHoursAgo), "connections": [\#(bank)]}"#
        }
    }
#endif
