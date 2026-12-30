#if DEBUG
    import SwiftUI
    import WealthCore

    /// The net worth history on synthetic data without a tap, for simulator screenshots: `-fixtures -screen history`.
    /// With `-fixtureScenario noEndpoint` the summary opens instead, without the entry (`FixtureTransport`).
    struct NetWorthHistoryFixtureRoot: View {
        private static var scenario: String {
            UserDefaults.standard.string(forKey: "fixtureScenario") ?? "history"
        }
        static var isRequested: Bool {
            ProcessInfo.processInfo.arguments.contains("-fixtures")
                && UserDefaults.standard.string(forKey: "screen") == "history" && scenario != "noEndpoint"
        }
        @State private var model = NetWorthHistoryFixtures.model(scenario: Self.scenario)

        var body: some View {
            NavigationStack { NetWorthHistoryView(model: model) }
        }
    }

    /// Synthetic balance history for simulator screenshots and previews (`-fixtures` launch argument). Invented
    /// values only, no backend, no certificate, nothing written to disk. `-fixtureScenario <name>` picks the state:
    /// `history` (default: 14 months, two currencies), `startsToday`, `empty` (no observation yet), `unreachable`
    /// (history on the phone, backend down), `lateLoan` (#170: 3 weeks, the loan first seen on the ninth day).
    enum NetWorthHistoryFixtures {
        @MainActor
        static func model(scenario: String) -> NetWorthHistoryModel {
            let rows: [BalanceObservation]
            switch scenario {
            case "startsToday": rows = history(days: 0)
            case "empty": rows = []
            case "lateLoan": rows = lateLoan
            default: rows = history(days: 425)
            }
            let store = InMemoryBalanceHistoryStore(
                scenario == "unreachable" ? StoredBalanceHistory(cursor: rows.last?.seq ?? 0, rows: rows) : .empty)
            // swift-format-ignore: NeverUseForceTry
            let url = try! BackendURL("https://fixtures.invalid")  // constant, valid https URL
            let client = APIClient(
                baseURL: url, transport: FixtureHistoryTransport(scenario: scenario, rows: rows), hasIdentity: { true })
            return NetWorthHistoryModel(client: client, store: store)
        }

        private static var lateLoan: [BalanceObservation] {
            func row(_ seq: Int, _ account: Int, daysAgo: Int, _ balance: Decimal, _ type: String) -> BalanceObservation
            {
                BalanceObservation(
                    seq: seq, idAccount: account,
                    observedAt: Date.now.addingTimeInterval(-Double(daysAgo) * 86_400 - 60).formatted(.iso8601),
                    balance: balance, currency: "EUR", type: type, disabled: false)
            }
            return [
                row(1, 1, daysAgo: 20, 52_000, "livret_a"), row(2, 2, daysAgo: 12, -18_000, "loan"),
                row(3, 1, daysAgo: 5, 52_600, "livret_a"),
            ]
        }

        /// A household followed for `days` days up to now: accounts in euros (cash, savings, securities, a loan
        /// being repaid) and one in dollars, each observed when its balance moves.
        private static func history(days: Int) -> [BalanceObservation] {
            // (account, type, currency, starting balance, days between two changes, drift per change, swing)
            let accounts: [(Int, String, String, Double, Int, Double, Double)] = [
                (1, "checking", "EUR", 2400, 3, 4, 900),
                (2, "livret_a", "EUR", 14000, 30, 150, 0),
                (3, "pea", "EUR", 31000, 2, 40, 650),
                (4, "lifeinsurance", "EUR", 22000, 7, 35, 120),
                (5, "loan", "EUR", -48_000, 30, 640, 0),
                (6, "market", "USD", 5200, 2, 6, 140),
            ]
            var seed: UInt64 = 16
            /// Deterministic noise in -1...1, so two launches draw the same curve.
            func noise() -> Double {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Double(seed >> 33) / Double(1 << 30) - 1
            }
            let now = Date.now
            var drafts: [(Date, Int, String, String, Double)] = []
            for (id, type, currency, start, step, drift, swing) in accounts {
                var balance = start
                for day in stride(from: days, through: 0, by: -step) {
                    balance += drift + swing * noise()
                    // 09:00 or so on that day, in the past.
                    let date = now.addingTimeInterval(-Double(day) * 86_400 - 60)
                    drafts.append((date, id, type, currency, (balance * 100).rounded() / 100))
                }
            }
            drafts.sort { ($0.0, $0.1) < ($1.0, $1.1) }
            return drafts.enumerated().map { index, draft in
                BalanceObservation(
                    seq: index + 1, idAccount: draft.1, observedAt: draft.0.formatted(.iso8601),
                    balance: Decimal(draft.4), currency: draft.3, type: draft.2, disabled: false)
            }
        }
    }

    /// Serves the synthetic rows as `GET /api/balances/history` does: `after`, `limit`, `next`, `more`, `latest`.
    private struct FixtureHistoryTransport: Transport {
        let scenario: String
        let rows: [BalanceObservation]

        private struct Page: Encodable {
            let rows: [BalanceObservation]
            let next: Int
            let more: Bool
            let latest: Int
        }

        func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
            try? await Task.sleep(for: .milliseconds(300))
            if scenario == "unreachable" { throw .unreachable }
            guard request.url.path == "/api/balances/history" else {
                return HTTPReply(status: 404, body: Data())
            }
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func number(_ name: String) -> Int? { query.first { $0.name == name }?.value.flatMap { Int($0) } }
            let after = number("after") ?? 0
            let limit = number("limit") ?? 1000
            let above = rows.filter { $0.seq > after }
            let sent = Array(above.prefix(limit))
            let page = Page(
                rows: sent, next: sent.last?.seq ?? after, more: above.count > limit, latest: rows.last?.seq ?? 0)
            guard let body = try? JSONEncoder().encode(page) else { throw .protocolFailure }
            return HTTPReply(status: 200, body: body)
        }
    }
#endif
