import Foundation

// Rows of the backend's `/api/*` lists (ios-app_wealth-suite_backend, `store.py` › `accounts`, `transactions`,
// `investments`). Every column the backend may leave null is optional; unknown fields are ignored.

/// `GET /api/accounts` row.
public struct Account: Decodable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let idConnection: Int?
    public let name: String?
    public let type: String?
    public let balance: Decimal?
    public let currency: String?
    public let iban: String?
    /// Accounts the user disabled in Powens; the backend leaves them out of the net worth.
    public let disabled: Bool
    public let lastUpdate: String?
    public let connector: String?

    enum CodingKeys: String, CodingKey {
        case id
        case idConnection = "id_connection"
        case name, type, balance, currency, iban, disabled
        case lastUpdate = "last_update"
        case connector
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        idConnection = try c.decodeIfPresent(Int.self, forKey: .idConnection)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        balance = try c.decodeIfPresent(Decimal.self, forKey: .balance)
        currency = try c.decodeIfPresent(String.self, forKey: .currency)
        iban = try c.decodeIfPresent(String.self, forKey: .iban)
        disabled = try c.decodeIfPresent(Bool.self, forKey: .disabled) ?? false
        lastUpdate = try c.decodeIfPresent(String.self, forKey: .lastUpdate)
        connector = try c.decodeIfPresent(String.self, forKey: .connector)
    }
}

/// `GET /api/transactions` row. `date` is the backend's `YYYY-MM-DD`; `value` is signed (debit < 0).
/// Named `BankTransaction`, not `Transaction`, to avoid a clash with `SwiftUI.Transaction` in the app.
public struct BankTransaction: Decodable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let idAccount: Int?
    public let date: String?
    public let value: Decimal?
    public let wording: String?

    enum CodingKeys: String, CodingKey {
        case id
        case idAccount = "id_account"
        case date, value, wording
    }
}

/// `GET /api/investments` row.
public struct Investment: Decodable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let idAccount: Int?
    public let label: String?
    /// ISIN or other code as Powens gives it.
    public let code: String?
    public let quantity: Decimal?
    public let unitValue: Decimal?
    public let valuation: Decimal?
    /// Gain or loss as Powens gives it.
    public let diff: Decimal?

    enum CodingKeys: String, CodingKey {
        case id
        case idAccount = "id_account"
        case label, code, quantity
        case unitValue = "unitvalue"
        case valuation, diff
    }
}
