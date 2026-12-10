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
    /// The Powens transaction type as received (`deposit`, `transfer`, `market_order`…; Powens may add values). Comes
    /// with backend #18: nil from an older backend, and read leniently (an unexpected type gives nil, not a failure).
    public let type: String?

    enum CodingKeys: String, CodingKey {
        case id
        case idAccount = "id_account"
        case date, value, wording, type
    }

    /// Memberwise, for rows built in code (`SyntheticBackend`).
    init(id: Int, idAccount: Int?, date: String?, value: Decimal?, wording: String?, type: String? = nil) {
        self.id = id
        self.idAccount = idAccount
        self.date = date
        self.value = value
        self.wording = wording
        self.type = type
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        idAccount = try c.decodeIfPresent(Int.self, forKey: .idAccount)
        date = try c.decodeIfPresent(String.self, forKey: .date)
        value = try c.decodeIfPresent(Decimal.self, forKey: .value)
        wording = try c.decodeIfPresent(String.self, forKey: .wording)
        type = try? c.decodeIfPresent(String.self, forKey: .type)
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
    // The four fields below come with backend #18 (ios-app_wealth-suite_backend); an older backend does not send
    // them. They are read leniently: absent, null or of an unexpected type gives nil (false for `isDeleted`), never
    // a decoding failure of the whole list.
    /// Powens `details.asset_category`: free text ("Actions", "Obligations"…), see `AssetClass.init(category:)`.
    public let assetCategory: String?
    /// Buy price of one unit (Powens `unitprice`).
    public let unitPrice: Decimal?
    /// Value date (Powens `vdate`), as the backend gives it.
    public let valueDate: String?
    /// Position that no longer exists: the backend serves `deleted: true` "when Powens still lists the position with a
    /// deletion date" (backend README, draft PR #20). A date text or a non-zero number is read as true as well, should
    /// the raw Powens value ("Deletion date for investments that no longer exist (`null` if still present)",
    /// https://docs.powens.com/api-reference/products/wealth-aggregation/investments) ever come through.
    public let isDeleted: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case idAccount = "id_account"
        case label, code, quantity
        case unitValue = "unitvalue"
        case valuation, diff
        case assetCategory = "asset_category"
        case unitPrice = "unitprice"
        case valueDate = "vdate"
        case deleted
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        idAccount = try c.decodeIfPresent(Int.self, forKey: .idAccount)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        code = try c.decodeIfPresent(String.self, forKey: .code)
        quantity = try c.decodeIfPresent(Decimal.self, forKey: .quantity)
        unitValue = try c.decodeIfPresent(Decimal.self, forKey: .unitValue)
        valuation = try c.decodeIfPresent(Decimal.self, forKey: .valuation)
        diff = try c.decodeIfPresent(Decimal.self, forKey: .diff)
        assetCategory = try? c.decodeIfPresent(String.self, forKey: .assetCategory)
        unitPrice = try? c.decodeIfPresent(Decimal.self, forKey: .unitPrice)
        valueDate = try? c.decodeIfPresent(String.self, forKey: .valueDate)
        if let flag = try? c.decodeIfPresent(Bool.self, forKey: .deleted) {
            isDeleted = flag
        } else if let text = try? c.decodeIfPresent(String.self, forKey: .deleted) {
            isDeleted = !["", "0", "false"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        } else if let number = try? c.decodeIfPresent(Double.self, forKey: .deleted) {
            isDeleted = number != 0
        } else {
            isDeleted = false
        }
    }
}
