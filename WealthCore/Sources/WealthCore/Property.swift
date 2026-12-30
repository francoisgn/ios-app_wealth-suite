import Foundation

/// A real-estate property the user entered (#144, docs/DECISIONS.md › realestate.*): the `property.data` value of
/// `POST /api/edits`, always written whole (backend README › Properties). The backend stores it; every figure is
/// computed here.
public struct Property: Equatable, Sendable, Identifiable {
    /// The client id the phone gave it.
    public let id: String
    public var label: String
    /// ISO 4217 code, three capitals.
    public var currency: String
    /// The purchase price, without works, notary or agency fees.
    public var purchaseValue: Decimal
    /// Today's estimate; nil while the user gave none.
    public var marketValue: Decimal?
    /// In square metres; nil while unknown.
    public var surface: Decimal?
    /// The ids of the credit accounts set against it; a credit is on one property at most.
    public var credits: [Int]

    public init(
        id: String, label: String, currency: String, purchaseValue: Decimal, marketValue: Decimal? = nil,
        surface: Decimal? = nil, credits: [Int] = []
    ) {
        self.id = id
        self.label = label
        self.currency = currency
        self.purchaseValue = purchaseValue
        self.marketValue = marketValue
        self.surface = surface
        self.credits = credits
    }

    /// nil when a part that enters a figure cannot be read: a wrong worth is worse than none. Unknown keys are
    /// ignored.
    init?(id: String, value: EditJSONValue?) {
        guard case .object(let fields) = value, case .string(let label) = fields["label"],
            case .string(let currency) = fields["currency"], !currency.isEmpty,
            case .number(let purchase) = fields["purchase_value"]
        else { return nil }
        var optional: [String: Decimal] = [:]
        for key in ["market_value", "surface_m2"] {
            switch fields[key] {
            case .number(let number): optional[key] = number
            case nil, .null: break
            default: return nil
            }
        }
        var credits: [Int] = []
        switch fields["credits"] {
        case .array(let items):
            credits = items.compactMap(\.integer)
            guard credits.count == items.count else { return nil }
        case nil, .null: break
        default: return nil
        }
        self.init(
            id: id, label: label, currency: currency, purchaseValue: purchase, marketValue: optional["market_value"],
            surface: optional["surface_m2"], credits: credits)
    }

    /// As the backend takes it: an unknown optional is absent, never null.
    var json: EditJSONValue {
        var fields: [String: EditJSONValue] = [
            "label": .string(label), "currency": .string(currency), "purchase_value": .number(purchaseValue),
            "credits": .array(credits.sorted().map { .number(Decimal($0)) }),
        ]
        fields["market_value"] = marketValue.map { .number($0) }
        fields["surface_m2"] = surface.map { .number($0) }
        return .object(fields)
    }

    static func key(_ id: String) -> UserDataKey { UserDataKey(kind: "property", item: .string(id), field: "data") }

    /// What it counts for in the worth: the market value, else the purchase value (realestate.value).
    public var value: Decimal { marketValue ?? purchaseValue }

    /// Market value minus purchase value; nil without a market value (realestate.unrealised-gain).
    public var unrealisedGain: Decimal? { marketValue.map { $0 - purchaseValue } }

    /// The gain as a share of the purchase value; nil without one to compare to.
    public var unrealisedGainFraction: Decimal? {
        purchaseValue > 0 ? unrealisedGain.map { $0 / purchaseValue } : nil
    }

    /// `value` per square metre; nil without a surface.
    public var pricePerSquareMetre: Decimal? { perSquareMetre(value) }

    /// The gain per square metre; nil without a surface or a market value.
    public var unrealisedGainPerSquareMetre: Decimal? { unrealisedGain.flatMap(perSquareMetre) }

    private func perSquareMetre(_ amount: Decimal) -> Decimal? {
        surface.flatMap { $0 > 0 ? amount / $0 : nil }
    }
}

/// The user's properties, read from the user-data rows.
public struct PropertyBook: Equatable, Sendable {
    /// By name.
    public let properties: [Property]
    /// A property the backend holds that this version cannot read: the figures including real estate would be
    /// incomplete, so they are not shown (#168).
    public let hasUnreadable: Bool

    public static let empty = PropertyBook([])

    public init(_ properties: [Property], hasUnreadable: Bool = false) {
        self.properties = properties.sorted {
            let order = $0.label.localizedStandardCompare($1.label)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        self.hasUnreadable = hasUnreadable
    }

    /// - Parameter rows: current values (`UserDataModel.rows`), one per field.
    public init(rows: [UserDataRow]) {
        var read: [Property] = []
        var unreadable = false
        for row in rows where row.kind == "property" && row.field == "data" && row.value != nil {
            if case .string(let id) = row.item, let property = Property(id: id, value: row.value) {
                read.append(property)
            } else {
                unreadable = true
            }
        }
        self.init(read, hasUnreadable: unreadable)
    }

    public subscript(id: String) -> Property? { properties.first { $0.id == id } }

    /// The value of every property, per currency; nil when there is none to count or one cannot be read.
    var worth: [String: Decimal]? {
        guard !properties.isEmpty, !hasUnreadable else { return nil }
        return properties.reduce(into: [:]) { $0[$1.currency, default: 0] += $1.value }
    }

    /// The property a credit is set against.
    func holder(of credit: Int) -> Property? { properties.first { $0.credits.contains(credit) } }
}

extension UserDataModel {
    /// The user's properties, queued edits included.
    public var propertyBook: PropertyBook { PropertyBook(rows: rows) }
}

/// A property with its credits: what is owed on it, what is already repaid, what it leaves (realestate.equity,
/// realestate.repayment). A figure that would need a guess is nil.
public struct PropertyFigures: Equatable, Sendable {
    /// One credit set against the property, as the phone knows its account.
    public struct Credit: Equatable, Sendable {
        let account: Account
        /// The absolute balance (networth.liabilities: the sign is not trusted). Nil when the bank gave none or the
        /// credit is in another currency than the property. A closed credit (disabled) counts for 0, as in every total.
        public let outstanding: Decimal?
        /// The amount borrowed (`loan.total_amount`); nil when the bank does not give it, the credit
        /// is closed, or a part is not released yet: that part would read as repaid.
        public let borrowed: Decimal?
        /// Borrowed minus outstanding; nil without both, or when more is owed than was borrowed.
        public var repaid: Decimal? {
            guard let borrowed, let outstanding, borrowed >= outstanding else { return nil }
            return borrowed - outstanding
        }
    }

    public let property: Property
    /// In the order of the ids.
    public let credits: [Credit]
    /// Credits set against it that are not among the accounts any more (a bank removed).
    public let missingCredits: [Int]

    public init(_ property: Property, accounts: [Account]) {
        self.property = property
        let byID = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let ids = property.credits.sorted()
        missingCredits = ids.filter { byID[$0] == nil }
        credits = ids.compactMap { byID[$0] }.map { account in
            if account.disabled { return Credit(account: account, outstanding: 0, borrowed: nil) }
            let isSame = account.currency == property.currency
            let isReleased = (account.loanAvailableAmount ?? 0) == 0
            let borrowed = isReleased ? account.loanTotalAmount.map { abs($0) }.flatMap { $0 > 0 ? $0 : nil } : nil
            return Credit(
                account: account, outstanding: isSame ? account.balance.map { abs($0) } : nil,
                borrowed: isSame ? borrowed : nil)
        }
    }

    /// Owed on all its credits; nil when one of them is unknown.
    public var outstanding: Decimal? {
        guard missingCredits.isEmpty else { return nil }
        return Self.sum(credits.map(\.outstanding))
    }

    /// Value minus what is owed.
    public var equity: Decimal? { outstanding.map { property.value - $0 } }

    /// Borrowed on all its credits; nil without a credit, or when one of the amounts is unknown.
    public var borrowed: Decimal? {
        guard missingCredits.isEmpty, !credits.isEmpty else { return nil }
        return Self.sum(credits.map(\.borrowed))
    }

    /// Capital repaid on all its credits.
    public var repaid: Decimal? { borrowed == nil ? nil : Self.sum(credits.map(\.repaid)) }

    /// Repaid over borrowed, 0 to 1.
    public var repaidFraction: Decimal? {
        guard let repaid, let borrowed, borrowed > 0 else { return nil }
        return repaid / borrowed
    }

    private static func sum(_ amounts: [Decimal?]) -> Decimal? {
        let known = amounts.compactMap { $0 }
        return known.count == amounts.count ? known.reduce(0, +) : nil
    }
}
