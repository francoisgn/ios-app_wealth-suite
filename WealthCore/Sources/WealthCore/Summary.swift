import Foundation

/// `GET /api/summary` of the backend (ios-app_wealth-suite_backend, `server.py` › `api_summary`).
/// Decoding is tolerant: unknown fields are ignored, so the backend can add fields without breaking the app.
public struct Summary: Codable, Equatable, Sendable {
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
public struct Connection: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let connector: String?
    /// Powens connection `state` and `error` (deprecated duplicate of `state`), passed through by the backend.
    /// null means a successful sync; see `needsAttention` for the values.
    public let state: String?
    public let error: String?
    public let lastUpdate: String?

    enum CodingKeys: String, CodingKey {
        case id, connector, state, error
        case lastUpdate = "last_update"
    }

    /// `ConnectionState` values whose documented meaning is that the user must act (re-authenticate, validate, fix
    /// the account at the bank). Source: https://docs.powens.com/api-reference/user-connections/connections.md
    /// (section "ConnectionState values"). Compared lowercased: the docs write both `wrongpass` and `wrongPass`.
    private static let userActionStates: Set<String> = [
        "scarequired", "webauthrequired", "additionalinformationneeded", "decoupled", "actionneeded",
        "passwordexpired", "wrongpass",
    ]

    /// True when the user has to act on this connection. Not flagged: null (successful sync), `validating`
    /// (temporary, processed by Powens), `rateLimiting`, `websiteUnavailable`, `bug`, `notSupported` (nothing the
    /// user can resolve), and any unknown value: the docs ask for "a non-resolvable generic case for unknown
    /// values" (same page).
    public var needsAttention: Bool {
        [state, error].contains { value in
            value.map { Self.userActionStates.contains($0.lowercased()) } ?? false
        }
    }
}
