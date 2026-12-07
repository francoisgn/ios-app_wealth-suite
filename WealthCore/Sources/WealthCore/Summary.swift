import Foundation

/// `GET /api/summary` of the backend (ios-app_wealth-suite_backend, `server.py` › `api_summary`).
/// Decoding is tolerant: unknown fields are ignored, so the backend can add fields without breaking the app.
public struct Summary: Decodable, Equatable, Sendable {
    /// Sum of the balances of the enabled accounts, per ISO currency code ("?" when Powens gave none).
    public let netWorth: [String: Decimal]
    public let accounts: Int
    /// Time the backend received its last webhook, as the backend writes it (ISO 8601); nil before the first one.
    public let lastWebhookAt: String?
    public let connections: [Connection]

    enum CodingKeys: String, CodingKey {
        case netWorth = "net_worth"
        case accounts
        case lastWebhookAt = "last_webhook_at"
        case connections
    }

    public static func decode(_ data: Data) throws -> Summary {
        try JSONDecoder().decode(Summary.self, from: data)
    }
}

/// One bank connection as the backend stores it from Powens (`connections` table).
public struct Connection: Decodable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let connector: String?
    /// Powens connection `state` and `error`, passed through by the backend. Both are null for a connection that
    /// synced normally; any value (e.g. `SCARequired`) means the user has to act in the Powens webview.
    /// To confirm against docs.powens.com (Connections › state) on the first real data (issue #3).
    public let state: String?
    public let error: String?
    public let lastUpdate: String?

    enum CodingKeys: String, CodingKey {
        case id, connector, state, error
        case lastUpdate = "last_update"
    }

    public var needsAttention: Bool { state != nil || error != nil }
}
