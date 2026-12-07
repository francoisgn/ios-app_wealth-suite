#if DEBUG
    import Foundation
    import WealthCore

    /// Synthetic backend for simulator screenshots (`-fixtures` launch argument). Invented values only.
    struct FixtureTransport: Transport {
        static func client() -> APIClient {
            // swift-format-ignore: NeverUseForceTry (constant, valid https URL)
            let url = try! BackendURL("https://fixtures.invalid")
            return APIClient(baseURL: url, transport: FixtureTransport(), hasIdentity: { true })
        }

        func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
            try? await Task.sleep(for: .milliseconds(400))
            switch request.url.path {
            case "/api/summary": return HTTPReply(status: 200, body: Data(Self.summary.utf8))
            case "/api/sync": return HTTPReply(status: 202, body: Data(#"{"syncing": [1, 2]}"#.utf8))
            default: return HTTPReply(status: 404, body: Data())
            }
        }

        private static var summary: String {
            let twoHoursAgo = Date.now.addingTimeInterval(-7200).formatted(.iso8601)
            return #"""
                {"net_worth": {"EUR": 48230.17, "USD": 1204.5, "?": -12.4}, "accounts": 6,
                 "last_webhook_at": "\#(twoHoursAgo)",
                 "connections": [{"id": 1, "connector": "Banque Exemple", "state": null, "error": null},
                                 {"id": 2, "connector": "Courtier Test", "state": "SCARequired", "error": null}]}
                """#
        }
    }
#endif
