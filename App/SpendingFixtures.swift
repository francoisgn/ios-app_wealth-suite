#if DEBUG
    import SwiftUI
    import WealthCore

    /// The spending screen (#38) on the synthetic household, for simulator screenshots (`-spendingFixtures`; put it
    /// after the options below, or it is read as their value). Nothing is sent or written; edits stay in memory.
    /// `-spendingScenario <name>`: `categories` (default), `noCategory` (a new user), `empty` (no transaction),
    /// `unreachable`, `certificate` (refused, with "Open Settings"), `refused` (the backend refused an edit),
    /// `emptyNoCategory` (a new user without any transaction), `allCategorised` (nothing left uncategorised),
    /// `refund` (a category with a net refund), `currencies` (an account in dollars, one without a currency). `-spendingPeriod <SpendingPeriod>`,
    /// `-spendingSide income`, `-spendingChart bars`, `-spendingOpen <category id>|uncategorised` (its transactions),
    /// and with `-spendingOpen`, `-spendingSheet picker|new` (a simulator screenshot cannot tap).
    struct SpendingFixtureRoot: View {
        static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-spendingFixtures") }

        private static func option(_ name: String) -> String? { UserDefaults.standard.string(forKey: name) }

        @State private var model: SpendingModel?
        @State private var path: [SpendingDestination] = []
        @State private var showsSettings = false
        @State private var sheetRow: SpendingDetail.TransactionRow?

        var body: some View {
            NavigationStack(path: $path) {
                if let model {
                    SpendingView(
                        model: model, chart: Self.option("spendingChart") == "bars" ? .bars : .donut,
                        openSettings: { showsSettings = true })
                } else {
                    ProgressView()
                }
            }
            .tint(.accentColor)
            .task { await start() }
            .sheet(isPresented: $showsSettings) { Text("The app's settings open here.") }
            .sheet(item: $sheetRow) { row in
                if let model, Self.option("spendingSheet") == "new" {
                    NavigationStack {
                        NewCategoryView(model: model, transaction: row.id, kind: .spending) { sheetRow = nil }
                    }
                } else if let model {
                    CategoryPickerView(model: model, transaction: row)
                }
            }
        }

        private func start() async {
            guard model == nil else { return }
            let client = SpendingFixtureTransport.client()
            let accounts = (try? await client.accounts()) ?? []
            let household = (try? await client.transactionFeed(after: 0, limit: 5000).rows) ?? []
            let book =
                ["noCategory", "emptyNoCategory"].contains(Self.option("spendingScenario"))
                ? CategoryBook() : Self.book(household)
            let userData = InMemoryCategoryUserData(book: book)
            let model = SpendingModel(
                transactions: TransactionsModel(client: client, store: InMemoryTransactionMirrorStore()),
                accounts: { accounts }, userData: userData)
            model.period = Self.option("spendingPeriod").flatMap(SpendingPeriod.init) ?? .currentMonth
            model.side = Self.option("spendingSide").flatMap(SpendingSide.init) ?? .spending
            if Self.option("spendingScenario") == "refused", let first = household.last {
                model.recategorise(first.id, to: "leisure")
                userData.settle(refusing: [userData.pending.first?.id ?? "": "unknown item"])
            }
            self.model = model
            guard let open = Self.option("spendingOpen") else { return }
            let row = open == "uncategorised" ? SpendingRowID.uncategorised : .category(open)
            path = [SpendingDestination(row: row, side: model.side)]
            // Covered by the pushed screen, the first one does not load.
            await model.refresh()
            guard Self.option("spendingSheet") != nil else { return }
            sheetRow = model.detail(row, side: model.side)?.days.first?.rows.first
        }

        /// Invented categories, put on the household's transactions by their wording; a few are left without one.
        private static func book(_ rows: [TransactionChange]) -> CategoryBook {
            let categories = [
                UserCategory(id: "home", label: "Home", kind: .spending),
                UserCategory(id: "energy", label: "Energy", kind: .spending, parent: "home"),
                UserCategory(id: "mortgage", label: "Mortgage", kind: .spending, parent: "home"),
                UserCategory(id: "insurance", label: "Insurance", kind: .spending),
                UserCategory(id: "groceries", label: "Groceries", kind: .spending),
                UserCategory(id: "cards", label: "Shopping", kind: .spending),
                UserCategory(id: "leisure", label: "Leisure", kind: .spending),
                UserCategory(id: "phone", label: "Phone and internet", kind: .spending),
                UserCategory(id: "salary", label: "Salary", kind: .income),
                UserCategory(id: "partner", label: "Partner's share", kind: .income),
            ]
            let known = [
                "ECHEANCE PRET": "mortgage", "FOURNISSEUR ENERGIE": "energy", "ASSURANCE HABITATION": "insurance",
                "SUPERMARCHE": "groceries", "PLATEFORME VIDEO": "leisure", "OPERATEUR MOBILE": "phone",
                "GRAND ACHAT": "home", "SALAIRE": "salary", "PARTENAIRE": "partner", "CB COMMERCE 1": "cards",
                "CB COMMERCE 2": "leisure",
            ]
            var wordings = known
            if option("spendingScenario") == "refund" { wordings["PARTENAIRE"] = "insurance" }
            var pins: [Int: String] = [:]
            for row in rows {
                pins[row.id] =
                    wordings.first { row.wording?.contains($0.key) == true }?.value
                    ?? (option("spendingScenario") == "allCategorised" ? "groceries" : nil)
            }
            return CategoryBook(categories: categories, transactionCategories: pins)
        }
    }

    private struct SpendingFixtureTransport: Transport {
        let scenario = UserDefaults.standard.string(forKey: "spendingScenario")

        static func client() -> APIClient {
            // swift-format-ignore: NeverUseForceTry (constant, valid https URL)
            let url = try! BackendURL("https://fixtures.invalid")
            return APIClient(baseURL: url, transport: SpendingFixtureTransport(), hasIdentity: { true })
        }

        /// The joint account in dollars, the Livret A without a currency.
        private static func withCurrencies(_ body: Data) -> Data {
            guard var json = try? JSONSerialization.jsonObject(with: body) as? [String: [[String: Any]]],
                let accounts = json["accounts"]
            else { return body }
            json["accounts"] = accounts.map { account in
                var account = account
                if account["id"] as? Int == 102 { account["currency"] = "USD" }
                if account["id"] as? Int == 103 { account["currency"] = NSNull() }
                return account
            }
            return (try? JSONSerialization.data(withJSONObject: json)) ?? body
        }

        func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
            let isFeed = request.url.path == "/api/transactions/feed"
            if isFeed && scenario == "unreachable" { throw .unreachable }
            if isFeed && scenario == "certificate" { throw .certificateRefused }
            if isFeed && (scenario == "empty" || scenario == "emptyNoCategory") {
                return HTTPReply(status: 200, body: Data(#"{"rows": [], "next": 0, "more": false, "latest": 0}"#.utf8))
            }
            let reply = try await FixtureTransport().send(request)
            guard scenario == "currencies", request.url.path == "/api/accounts" else { return reply }
            return HTTPReply(status: reply.status, body: Self.withCurrencies(reply.body))
        }
    }
#endif
