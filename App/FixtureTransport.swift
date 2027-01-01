#if DEBUG
    import Foundation
    import WealthCore

    /// Synthetic backend for simulator screenshots (`-fixtures` launch argument). Invented values only.
    /// `-fixtureScenario <name>` picks the state: `attention` (default), `allGood`, `waiting` (no webhook yet),
    /// `noAccounts`, `currencies` (several currencies and an unknown one), `accountsUnavailable` (the `currencies`
    /// summary while `/api/accounts` answers 503), `unreachable`. `attention` and `allGood` serve a 24-month synthetic
    /// household on every `GET` route (`SyntheticBackend`, #53). `twoBanks` (#123): two banks with accounts, one of
    /// them needing a repair, and a third in its first sync with no account yet, for the per-bank accounts screen.
    /// `credits` (#143): the household with two credits of unknown type; `creditsOffline` where the edits do not reach
    /// the backend, `creditsRefused` where it refuses them, `creditsMoved` with one unsent edit made for another
    /// address.
    /// `realEstate` (#144): the household with a property, its mortgage and two market values; `realEstateUnsupported`
    /// where the backend does not know properties yet.
    /// `noEndpoint` (#16): `allGood` from a backend without the balance history route, so the summary has no history entry.
    /// `noUserData` (#38): `allGood` without the user-data routes, so no spending entry. `categoriesRefused` (#38):
    /// `allGood` that takes the categories and refuses to put a transaction in one.
    struct FixtureTransport: Transport {
        let scenario = UserDefaults.standard.string(forKey: "fixtureScenario") ?? "attention"

        /// The edits already on the phone at launch.
        static func editQueue() -> EditQueue {
            let scenario = FixtureTransport().scenario
            if scenario == "realEstate" { return EditQueue(pending: propertyEdits) }
            guard scenario == "creditsMoved" else { return EditQueue() }
            let edit = Edit(
                id: "fixture-held", kind: "account", item: .number(109), field: "loan_type", op: .set,
                value: .string("mortgage"), madeAt: "2026-12-09T10:00:00Z")
            return EditQueue(pending: [edit], backend: "https://before.invalid")
        }

        /// One invented property, entered three months ago and valued again ten days ago, with the household's mortgage.
        private static var propertyEdits: [Edit] {
            func edit(_ id: String, daysAgo: Int, market: Decimal) -> Edit {
                Edit(
                    id: id, kind: "property", item: .string("fixture-home"), field: "data", op: .set,
                    value: .object([
                        "label": .string("Maison Exemple"), "currency": .string("EUR"),
                        "purchase_value": .number(300_000), "market_value": .number(market),
                        "surface_m2": .number(80), "share": .number(60), "credits": .array([.number(108)]),
                    ]),
                    madeAt: Date.now.addingTimeInterval(-86_400 * Double(daysAgo)).formatted(.iso8601))
            }
            return [
                edit("fixture-home-1", daysAgo: 90, market: 340_000),
                edit("fixture-home-2", daysAgo: 10, market: 360_000),
            ]
        }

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
            if scenario == "noUserData" {
                return path == "/api/user-data" || path == "/api/edits"
                    ? HTTPReply(status: 404, body: Data()) : Self.allGoodHousehold.reply(to: request)
            }
            if scenario == "categoriesRefused" {
                return path == "/api/edits"
                    ? await Self.refusingTransactions(request) : Self.allGoodHousehold.reply(to: request)
            }
            if scenario.hasPrefix("realEstate") {
                return path == "/api/edits" && scenario == "realEstateUnsupported"
                    ? Self.refused(request, reason: "unknown kind or field")
                    : Self.creditsHousehold.reply(to: request)
            }
            if scenario.hasPrefix("credits") {
                if path == "/api/edits", scenario == "creditsOffline" { throw .unreachable }
                if path == "/api/edits", scenario == "creditsRefused" { return Self.refused(request) }
                return Self.creditsHousehold.reply(to: request)
            }
            if scenario == "attention" || scenario == "allGood"
                || (scenario == "noEndpoint" && path != "/api/balances/history")
            {
                return Self.household(attention: scenario == "attention").reply(to: request)
            }
            // The user's own data works in every scenario (#111), empty at first.
            if path == "/api/user-data" || path == "/api/edits" { return Self.allGoodHousehold.reply(to: request) }
            switch path {
            case "/api/summary": return HTTPReply(status: 200, body: Data(summary.utf8))
            case "/api/accounts":
                // `accountsUnavailable`: the summary answers, the accounts do not (summary.accounts-fallback).
                return scenario == "accountsUnavailable"
                    ? HTTPReply(status: 503, body: Data()) : HTTPReply(status: 200, body: Data(accounts.utf8))
            // No position without a household: the empty state of Investments (#32).
            case "/api/investments": return HTTPReply(status: 200, body: Data(#"{"investments": []}"#.utf8))
            default: return HTTPReply(status: 404, body: Data())
            }
        }

        /// Built once per scenario: 24 months up to today, in the device's time zone.
        private static let attentionHousehold = SyntheticBackend(
            today: LocalDay(.now, in: .current), connectionNeedingAttention: true)
        private static let allGoodHousehold = SyntheticBackend(today: LocalDay(.now, in: .current))

        private static let creditsHousehold = SyntheticBackend(
            today: LocalDay(.now, in: .current), untypedCredits: true)

        /// Every edit of the batch refused, as the backend refuses a credit type on an account it does not take for one.
        private static func refused(_ request: URLRequestSpec, reason: String = "not a credit") -> HTTPReply {
            struct Batch: Decodable { let edits: [Edit] }
            let edits = (try? JSONDecoder().decode(Batch.self, from: request.body ?? Data()).edits) ?? []
            let results = edits.map { EditResult(id: $0.id, status: "rejected", reason: reason) }
            return HTTPReply(status: 200, body: (try? JSONEncoder().encode(["results": results])) ?? Data())
        }

        /// Each edit applied by the household, but those of a transaction: refused as one the bank removed.
        private static func refusingTransactions(_ request: URLRequestSpec) async -> HTTPReply {
            struct Batch: Decodable { let edits: [Edit] }
            struct Household: Transport {
                let backend: SyntheticBackend
                func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply { backend.reply(to: request) }
            }
            let edits = (try? JSONDecoder().decode(Batch.self, from: request.body ?? Data()).edits) ?? []
            let accepted = edits.filter { $0.kind != "transaction" }
            // swift-format-ignore: NeverUseForceTry (constant, valid https URL)
            let url = try! BackendURL("https://fixtures.invalid")
            let household = APIClient(
                baseURL: url, transport: Household(backend: allGoodHousehold), hasIdentity: { true })
            var results = accepted.isEmpty ? [] : (try? await household.sendEdits(accepted)) ?? []
            results += edits.filter { $0.kind == "transaction" }.map {
                EditResult(id: $0.id, status: "rejected", reason: "unknown item")
            }
            return HTTPReply(status: 200, body: (try? JSONEncoder().encode(["results": results])) ?? Data())
        }

        private static func household(attention: Bool) -> SyntheticBackend {
            attention ? attentionHousehold : allGoodHousehold
        }

        /// The accounts behind `summary` for the states without a household: the phone computes the totals from
        /// them (#19), so they add up to the summary's (`currencies`: EUR 48230.17, USD 1204.50, unknown -12.40, six
        /// accounts). `waiting` and `noAccounts` have none.
        private var accounts: String {
            if scenario == "twoBanks" {
                // Connection 1 holds a disabled account and a hidden one (greyed); connection 3 has none (first sync).
                return """
                    {"accounts": [
                    {"id": 1, "id_connection": 1, "connector": "Banque Exemple", "name": "Compte courant",
                     "type": "checking", "balance": 2450.8, "currency": "EUR", "disabled": false, "display": true},
                    {"id": 2, "id_connection": 1, "connector": "Banque Exemple", "name": "Livret A",
                     "type": "livret_a", "balance": 12000, "currency": "EUR", "disabled": false, "display": true},
                    {"id": 3, "id_connection": 1, "connector": "Banque Exemple", "name": "Ancien compte",
                     "type": "checking", "balance": 150, "currency": "EUR", "disabled": true, "display": true},
                    {"id": 4, "id_connection": 1, "connector": "Banque Exemple", "name": "Compte masque",
                     "type": "checking", "balance": 310, "currency": "EUR", "disabled": false, "display": false},
                    {"id": 5, "id_connection": 2, "connector": "Courtier Exemple", "name": "PEA",
                     "type": "pea", "balance": 18500.25, "currency": "EUR", "disabled": false, "display": true}
                    ]}
                    """
            }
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
            if scenario == "twoBanks" {
                let connections = """
                    [{"id": 1, "connector": "Banque Exemple", "state": null, "error": null,
                      "last_update": "2026-12-08 09:30:00"},
                     {"id": 2, "connector": "Courtier Exemple", "state": "SCARequired", "error": null,
                      "last_update": "2026-12-01 07:00:00"},
                     {"id": 3, "connector": "Nouvelle Banque", "state": null, "error": null, "last_update": null,
                      "syncing": true}]
                    """
                return
                    #"{"net_worth": {"EUR": 33261.05}, "accounts": 4, "last_webhook_at": \#(twoHoursAgo), "connections": \#(connections)}"#
            }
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
