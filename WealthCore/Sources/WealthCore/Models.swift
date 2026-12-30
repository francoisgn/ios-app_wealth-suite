import Foundation

// Rows of the backend's `/api/*` lists (ios-app_wealth-suite_backend, `store.py` › `accounts`, `transactions`,
// `investments`). Every column the backend may leave null is optional; unknown fields are ignored.

/// `GET /api/accounts` row.
public struct Account: Codable, Equatable, Sendable, Identifiable {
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
    /// Powens `display`: false when the user hid the account in the webview (decision `accounts.display`). The
    /// backend sends a boolean or null; nil (null, absent, an older backend) is shown as usual.
    public let display: Bool?
    /// `type` of the Powens Loan object the backend passes on for a loan account (`loan` of `/api/accounts`, backend
    /// README › Loans and pockets): `mortgage`, `consumercredit`, `revolvingcredit` or `loan`, trimmed and lowercased.
    /// Nil when there is no loan object, no type, an empty type or a value of another kind (lenient). Tells a mortgage
    /// from other credits (#132).
    public let loanType: String?
    /// `total_amount` of the same Loan object: the capital borrowed (#144). Nil when the bank does not give it or it is
    /// not a number.
    public let loanTotalAmount: Decimal?
    /// `available_amount` of the same Loan object: the part of the loan not released yet. Nil as above.
    public let loanAvailableAmount: Decimal?

    enum CodingKeys: String, CodingKey {
        case id
        case idConnection = "id_connection"
        case name, type, balance, currency, iban, disabled, display, loan
        case lastUpdate = "last_update"
        case connector
    }

    private enum LoanKeys: String, CodingKey {
        case type
        case totalAmount = "total_amount"
        case availableAmount = "available_amount"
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
        // Lenient: a value that is not a boolean is no flag.
        display = try? c.decodeIfPresent(Bool.self, forKey: .display)
        // Lenient: a loan that is not an object, or a type that is not a string, is no type.
        // Normalised (trimmed, lowercased, empty is none) so `Mortgage` or ` mortgage ` is still a mortgage.
        let loan = try? c.nestedContainer(keyedBy: LoanKeys.self, forKey: .loan)
        let rawLoanType = (try? loan?.decodeIfPresent(String.self, forKey: .type)) ?? nil
        let loanType = rawLoanType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.loanType = loanType?.isEmpty == false ? loanType : nil
        loanTotalAmount = (try? loan?.decodeIfPresent(Decimal.self, forKey: .totalAmount)) ?? nil
        loanAvailableAmount = (try? loan?.decodeIfPresent(Decimal.self, forKey: .availableAmount)) ?? nil
    }

    /// The backend's shape again, so the summary cache keeps what decoding read; of the loan object only its `type`,
    /// `total_amount` and `available_amount`.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(idConnection, forKey: .idConnection)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(type, forKey: .type)
        try c.encodeIfPresent(balance, forKey: .balance)
        try c.encodeIfPresent(currency, forKey: .currency)
        try c.encodeIfPresent(iban, forKey: .iban)
        try c.encode(disabled, forKey: .disabled)
        try c.encodeIfPresent(lastUpdate, forKey: .lastUpdate)
        try c.encodeIfPresent(connector, forKey: .connector)
        try c.encodeIfPresent(display, forKey: .display)
        if loanType != nil || loanTotalAmount != nil || loanAvailableAmount != nil {
            var loan = c.nestedContainer(keyedBy: LoanKeys.self, forKey: .loan)
            try loan.encodeIfPresent(loanType, forKey: .type)
            try loan.encodeIfPresent(loanTotalAmount, forKey: .totalAmount)
            try loan.encodeIfPresent(loanAvailableAmount, forKey: .availableAmount)
        }
    }
}

/// `GET /api/transactions` row. `date` is the backend's `YYYY-MM-DD`; `value` is signed (debit < 0).
/// Named `BankTransaction`, not `Transaction`, to avoid a clash with `SwiftUI.Transaction` in the app.
public struct BankTransaction: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let idAccount: Int?
    public let date: String?
    public let value: Decimal?
    public let wording: String?
    /// The Powens transaction type as received (`deposit`, `transfer`, `market_order`, `deferred_card`, `summary_card`…;
    /// Powens may add values). Comes with backend #18: nil from an older backend, and read leniently (an unexpected
    /// type gives nil, not a failure).
    public let type: String?
    /// Not yet posted to the account (Powens `coming`); nil when the backend does not send it.
    public let coming: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case idAccount = "id_account"
        case date, value, wording, type, coming
    }

    /// Memberwise, for rows built in code (`SyntheticBackend`).
    public init(
        id: Int, idAccount: Int?, date: String?, value: Decimal?, wording: String?, type: String? = nil,
        coming: Bool? = nil
    ) {
        self.id = id
        self.idAccount = idAccount
        self.date = date
        self.value = value
        self.wording = wording
        self.type = type
        self.coming = coming
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        idAccount = try c.decodeIfPresent(Int.self, forKey: .idAccount)
        date = try c.decodeIfPresent(String.self, forKey: .date)
        value = try c.decodeIfPresent(Decimal.self, forKey: .value)
        wording = try c.decodeIfPresent(String.self, forKey: .wording)
        type = try? c.decodeIfPresent(String.self, forKey: .type)
        coming = (try? c.decodeIfPresent(Bool.self, forKey: .coming)) ?? nil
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
    // The fields below come with backend #18 (ios-app_wealth-suite_backend, draft PR #20 at 8ed9add); the backend's
    // `master` (README at 49cbfe4: "positions (ISIN, quantity, valuation, diff)") does not send them yet. They are
    // read leniently: absent, null or of an unexpected type gives nil, never a decoding failure of the whole list.
    // `isDeleted` is false when neither `deleted` nor `deleted_at` says otherwise (see below).
    /// Powens `details.asset_category`: free text ("Actions", "Obligations"…), see `AssetClass.init(category:)`.
    public let assetCategory: String?
    /// Buy price of one unit (Powens `unitprice`).
    public let unitPrice: Decimal?
    /// Value date (Powens `vdate`), as the backend gives it.
    public let valueDate: String?
    /// Position that no longer exists. Backend README (draft PR #20 at 8ed9add, › Endpoints): "A position that was
    /// sold or vanished **stays in the list** with `deleted: true` and `deleted_at` […]: the app filters, a deleted
    /// position is never a live one." The row keeps its last known values, so every total leaves it out
    /// (`Portfolio`). `deleted` decides when it can be read (a date text or a non-zero number is read as true as
    /// well, should the raw Powens deletion date ever come through:
    /// https://docs.powens.com/api-reference/products/wealth-aggregation/investments); when it is absent, null or
    /// unreadable, a `deleted_at` alone means gone: showing a sold position as held is the worse mistake.
    public let isDeleted: Bool
    /// `deleted_at`: "UTC time this backend first saw it gone, else `null`" (same README), as the backend gives it.
    /// Nil for a live position, from a backend that does not send it, or when it is not a text.
    public let deletedAt: String?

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
        case deletedAt = "deleted_at"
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
        let goneAt = (try? c.decodeIfPresent(String.self, forKey: .deletedAt)).flatMap { $0 }
        deletedAt = goneAt.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        if let flag = try? c.decodeIfPresent(Bool.self, forKey: .deleted) {
            isDeleted = flag
        } else if let text = try? c.decodeIfPresent(String.self, forKey: .deleted) {
            isDeleted = !["", "0", "false"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        } else if let number = try? c.decodeIfPresent(Double.self, forKey: .deleted) {
            isDeleted = number != 0
        } else {
            isDeleted = deletedAt != nil
        }
    }
}
