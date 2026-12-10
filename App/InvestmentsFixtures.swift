#if DEBUG
    import SwiftUI
    import WealthCore

    /// Synthetic backend for simulator screenshots of the investments screen (`-investmentsFixtures` launch
    /// argument; put it after `-investmentsScenario <name>`, or it is read as that option's value). Invented values only, no backend, no certificate; overrides stay in memory.
    /// `-investmentsScenario <name>` picks the state: `full` (default, a backend with #18's fields), `legacy` (today's
    /// backend: no asset category), `classified` (nothing left to classify), `empty` (no savings account),
    /// `unreachable`. `-investmentsPositions` opens scrolled to the positions, `-investmentsEditor` with the
    /// classification editor up (a simulator screenshot cannot scroll or tap).
    struct InvestmentsFixtureRoot: View {
        @State private var model = InvestmentsModel(
            client: InvestmentsFixtureTransport.client(), store: MemoryClassificationStore())

        static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-investmentsFixtures") }

        var body: some View {
            let arguments = ProcessInfo.processInfo.arguments
            InvestmentsView(
                model: model, startsAtPositions: arguments.contains("-investmentsPositions"),
                startsInEditor: arguments.contains("-investmentsEditor"))
        }
    }

    private final class MemoryClassificationStore: ClassificationStore, @unchecked Sendable {
        private let lock = NSLock()
        private var overrides = ClassificationOverrides()

        init() {
            if InvestmentsFixtureTransport.scenario == "classified" {
                overrides.setEnvelope(.crowdlending, forAccount: 7)
                overrides.setAssetClass(.bonds, forAccount: 7)
                overrides.setAssetClass(.equities, forAccount: 6)
                overrides.setAssetClass(.equities, forInvestment: 32)
                overrides.setAssetClass(.equities, forInvestment: 52)
            }
        }

        func load() -> ClassificationOverrides? { lock.withLock { overrides } }

        func save(_ overrides: ClassificationOverrides) -> Bool {
            lock.withLock { self.overrides = overrides }
            return true
        }
    }

    private struct InvestmentsFixtureTransport: Transport {
        static var scenario: String { UserDefaults.standard.string(forKey: "investmentsScenario") ?? "full" }

        static func client() -> APIClient {
            // swift-format-ignore: NeverUseForceTry
            let url = try! BackendURL("https://fixtures.invalid")  // constant, valid https URL
            return APIClient(baseURL: url, transport: InvestmentsFixtureTransport(), hasIdentity: { true })
        }

        func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
            try? await Task.sleep(for: .milliseconds(300))
            let scenario = Self.scenario
            if scenario == "unreachable" { throw .unreachable }
            switch request.url.path {
            case "/api/accounts":
                return HTTPReply(status: 200, body: Data((scenario == "empty" ? Self.currentOnly : Self.accounts).utf8))
            case "/api/investments":
                let body =
                    switch scenario {
                    case "empty": #"{"investments": []}"#
                    case "legacy": Self.investments.replacingOccurrences(of: "\"asset_category\"", with: "\"ignored\"")
                    default: Self.investments
                    }
                return HTTPReply(status: 200, body: Data(body.utf8))
            default: return HTTPReply(status: 404, body: Data())
            }
        }

        private static let currentOnly = #"""
            {"accounts": [
              {"id": 1, "name": "Compte courant", "type": "checking", "balance": 1840.22, "currency": "EUR",
               "connector": "Banque Exemple"}]}
            """#

        private static let accounts = #"""
            {"accounts": [
              {"id": 1, "name": "Compte courant", "type": "checking", "balance": 1840.22, "currency": "EUR",
               "connector": "Banque Exemple"},
              {"id": 2, "name": "Livret A", "type": "livret_a", "balance": 12500, "currency": "EUR",
               "connector": "Banque Exemple"},
              {"id": 3, "name": "PEA Exemple", "type": "pea", "balance": 18420.5, "currency": "EUR",
               "connector": "Courtier Test"},
              {"id": 4, "name": "Assurance vie Horizon", "type": "lifeinsurance", "balance": 23100, "currency": "EUR",
               "connector": "Assureur Fictif"},
              {"id": 5, "name": "Compte-titres", "type": "market", "balance": 6480.4, "currency": "EUR",
               "connector": "Courtier Test"},
              {"id": 6, "name": "PER Entreprise", "type": "per", "balance": 4200, "currency": "EUR",
               "connector": "Assureur Fictif"},
              {"id": 7, "name": "Prêts participatifs", "type": "some_new_type", "balance": 1500, "currency": "EUR",
               "connector": "Plateforme Test"},
              {"id": 8, "name": "Prêt immobilier", "type": "loan", "balance": -164000, "currency": "EUR",
               "connector": "Banque Exemple"}]}
            """#

        private static let investments = #"""
            {"investments": [
              {"id": 31, "id_account": 3, "label": "ETF Monde Test", "code": "FR0000000031", "quantity": 42,
               "unitvalue": 310.25, "valuation": 13030.5, "diff": 1820.4, "asset_category": "Actions"},
              {"id": 32, "id_account": 3, "label": "Fonds Mystère", "code": "FR0000000032", "quantity": 18.5,
               "unitvalue": 200, "valuation": 3700, "diff": -212.35, "asset_category": "Diversifié"},
              {"id": 33, "id_account": 3, "label": "Monétaire Test", "code": "FR0000000033", "quantity": 16,
               "unitvalue": 105.625, "valuation": 1690, "diff": 12.1, "asset_category": "Monétaire"},
              {"id": 41, "id_account": 4, "label": "Fonds en euros Sérénité", "code": null, "quantity": null,
               "unitvalue": null, "valuation": 15100, "diff": 640, "asset_category": "Fonds en euros"},
              {"id": 42, "id_account": 4, "label": "SCPI Pierre Exemple", "code": "FR0000000042", "quantity": 20,
               "unitvalue": 200, "valuation": 4000, "diff": -80, "asset_category": "SCPI"},
              {"id": 43, "id_account": 4, "label": "Obligations Europe Test", "code": "FR0000000043", "quantity": 40,
               "unitvalue": 100, "valuation": 4000, "diff": 55.5, "asset_category": "Obligations"},
              {"id": 51, "id_account": 5, "label": "Action Exemple SA", "code": "FR0000000051", "quantity": 60,
               "unitvalue": 88.34, "valuation": 5300.4, "diff": 402.9, "asset_category": "Actions françaises"},
              {"id": 52, "id_account": 5, "label": null, "code": "FR0000000052", "quantity": 10, "unitvalue": 118,
               "valuation": 1180, "diff": 0, "asset_category": null},
              {"id": 53, "id_account": 5, "label": "Ligne vendue", "code": "FR0000000053", "quantity": 25,
               "unitvalue": 12, "valuation": 300, "diff": 18, "asset_category": "Actions", "deleted": true,
               "deleted_at": "2026-11-30T08:00:00+00:00"}]}
            """#
    }
#endif
