import Foundation

// Household views (#8): who owns each account, and the net worth read as me, partner or household. The backend
// only stores the assignments (pinned from the phone, or given by a rule on the host); the totals per person and
// household are computed here (`docs/DECISIONS.md` › household.views, suite.architecture).

/// Owner of an account: the fixed list of the backend's `account.assignment` (backend README, `POST /api/edits`).
public enum Owner: String, Codable, CaseIterable, Sendable {
    case me, partner, joint
}

/// `account.assignment` of the backend: `{owner, share}`, written whole so it is never incoherent. `share` is the
/// part of the account that is mine, in percent: `me` 100, `partner` 0, `joint` strictly between (backend README,
/// `POST /api/edits`).
public struct AccountAssignment: Equatable, Sendable {
    /// Share of a joint account before the user sets one (#8: default 50/50).
    public static let defaultJointShare: Decimal = 50

    public let owner: Owner
    /// My part, 0 to 100.
    public let share: Decimal

    /// nil unless the share matches the owner, with the backend's own rule: an incoherent pair is never an
    /// assignment, so the account stays to label instead of being counted on a guess.
    public init?(owner: Owner, share: Decimal) {
        switch owner {
        case .me: guard share == 100 else { return nil }
        case .partner: guard share == 0 else { return nil }
        case .joint: guard share > 0, share < 100 else { return nil }
        }
        self.owner = owner
        self.share = share
    }

    private init(unchecked owner: Owner, share: Decimal) {
        self.owner = owner
        self.share = share
    }

    public static let me = AccountAssignment(unchecked: .me, share: 100)
    public static let partner = AccountAssignment(unchecked: .partner, share: 0)

    /// A joint account; nil unless `share` is strictly between 0 and 100.
    public static func joint(share: Decimal = defaultJointShare) -> AccountAssignment? {
        AccountAssignment(owner: .joint, share: share)
    }
}

/// One row of `GET /api/user-data` (backend README): the current value of an edited field, or one row of
/// `GET /api/user-data/history` (one change, with its `made_at`). Every field is optional and unknown ones are
/// ignored. Also the shape kept on the phone (`UserDataMirror`), so a field added here is optional.
public struct UserDataRow: Codable, Equatable, Sendable {
    public let seq: Int?
    /// `account`, `manual`, `rule`, …
    public let kind: String?
    /// The account id when `kind` is `account`; nil for any other item (a client id is text).
    public let accountID: Int?
    /// `assignment`, `data`, …
    public let field: String?
    /// The value when it is a coherent assignment; nil when cleared, absent, incoherent or of another shape.
    public let assignment: AccountAssignment?
    /// `iphone` (pinned by the user) or `rule` (given by a rule on the host).
    public let source: String?
    /// The item as sent: an account or transaction id (number), or a client id (text).
    public let item: EditJSONValue?
    /// The value as sent, whatever its shape (`CategoryBook`, `BudgetPlan` read theirs from it); nil when cleared,
    /// deleted or absent.
    public let value: EditJSONValue?
    /// When the user made the change (ISO 8601 with its offset): only on rows of `/api/user-data/history`.
    public let madeAt: String?

    enum CodingKeys: String, CodingKey {
        case seq, kind, item, field, value, source
        case madeAt = "made_at"
    }

    /// A row built in code: a value of the phone, or one kept on it. `accountID` and `assignment` are read from
    /// `item` and `value`, as for a decoded row.
    public init(
        seq: Int? = nil, kind: String?, item: EditJSONValue?, field: String?, value: EditJSONValue?,
        source: String? = nil, madeAt: String? = nil
    ) {
        self.seq = seq
        self.kind = kind
        self.item = item
        self.field = field
        self.value = value == .null ? nil : value
        self.source = source
        self.madeAt = madeAt
        accountID = item?.integer
        if case .object(let fields) = value, case .string(let name) = fields["owner"],
            let owner = Owner(rawValue: name),
            case .number(let share) = fields["share"]
        {
            assignment = AccountAssignment(owner: owner, share: share)
        } else {
            assignment = nil
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            seq: try? c.decodeIfPresent(Int.self, forKey: .seq),
            kind: try? c.decodeIfPresent(String.self, forKey: .kind),
            item: try? c.decodeIfPresent(EditJSONValue.self, forKey: .item),
            field: try? c.decodeIfPresent(String.self, forKey: .field),
            value: try? c.decodeIfPresent(EditJSONValue.self, forKey: .value),
            source: try? c.decodeIfPresent(String.self, forKey: .source),
            madeAt: try? c.decodeIfPresent(String.self, forKey: .madeAt))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(seq, forKey: .seq)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(item, forKey: .item)
        try c.encodeIfPresent(field, forKey: .field)
        try c.encodeIfPresent(value, forKey: .value)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(madeAt, forKey: .madeAt)
    }
}

/// A page of `GET /api/user-data`: same cursor contract as `/api/balances/history` (backend README).
public struct UserDataPage: Decodable, Sendable {
    /// Oldest change first.
    public let rows: [UserDataRow]
    public let next: Int?
    public let more: Bool?
    public let latest: Int?

    enum CodingKeys: String, CodingKey {
        case rows, next, more, latest
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = try c.decodeIfPresent([UserDataRow].self, forKey: .rows) ?? []
        next = try? c.decodeIfPresent(Int.self, forKey: .next)
        more = try? c.decodeIfPresent(Bool.self, forKey: .more)
        latest = try? c.decodeIfPresent(Int.self, forKey: .latest)
    }
}

/// Who owns each account, as the backend last said. An account that is not here is unassigned.
public struct AccountAssignments: Equatable, Sendable {
    private var known: [Int: AccountAssignment]
    private var sources: [Int: String]

    public init(_ known: [Int: AccountAssignment] = [:]) {
        self.known = known
        sources = [:]
    }

    /// The assignment of this account; nil when unassigned.
    public subscript(account: Int) -> AccountAssignment? { known[account] }

    /// Number of assigned accounts.
    public var count: Int { known.count }

    /// `iphone` or `rule` for an assigned account, when the backend said it.
    public func source(of account: Int) -> String? { sources[account] }

    /// Applies rows of `GET /api/user-data` in their order (oldest change first): the last row of an account wins.
    /// A row whose value is not a coherent assignment (cleared, an owner this version does not know, a share that
    /// does not match) makes the account unassigned. Rows of other kinds or fields, or without an account id,
    /// change nothing.
    public mutating func apply(_ rows: [UserDataRow]) {
        for row in rows where row.kind == "account" && row.field == "assignment" {
            guard let account = row.accountID else { continue }
            known[account] = row.assignment
            sources[account] = row.assignment == nil ? nil : row.source
        }
    }
}

/// The three ways to read the net worth (#8).
public enum HouseholdView: String, Codable, CaseIterable, Sendable {
    case me, partner, household
}

/// Net worth per view and per ISO currency code ("?" when Powens gave none, as in `Summary.netWorth`).
public struct HouseholdTotals: Equatable, Sendable {
    /// False with a backend that has no owner support: the switcher is hidden and everything is counted as me.
    public let viewsAvailable: Bool
    /// Enabled accounts without an owner, by id: counted in the household only, shown apart with a "to label" alert.
    public let toLabel: [Int]
    let byView: [HouseholdView: [String: Decimal]]

    /// A currency is absent from a view no account of which is in that currency.
    public subscript(view: HouseholdView) -> [String: Decimal] { byView[view] ?? [:] }
}

/// Totals per view, computed on the phone.
public enum HouseholdViews {
    /// The part of `account`'s balance counted in `view`; nil when the account has no balance.
    ///
    /// Household: all of it. Me: `share` percent; partner: the rest, so both always add up to the balance. An
    /// unassigned account counts in the household only. A disabled account is the caller's to leave out.
    /// - Parameter assignments: nil with a backend that has no owner support: everything is mine.
    public static func amount(
        of account: Account, in view: HouseholdView, assignments: AccountAssignments?
    ) -> Decimal? {
        guard let balance = account.balance else { return nil }
        guard let assignments else { return view == .partner ? 0 : balance }
        if view == .household { return balance }
        guard let assignment = assignments[account.id] else { return 0 }
        let mine = balance * assignment.share / 100
        return view == .me ? mine : balance - mine
    }

    /// Net worth of the enabled accounts in each view.
    ///
    /// An enabled account with no balance is listed to label when it is unassigned, but adds nothing to any view.
    /// - Parameter assignments: nil with a backend that has no owner support (#8: views hidden, everything counted
    ///   as me).
    public static func totals(accounts: [Account], assignments: AccountAssignments?) -> HouseholdTotals {
        var byView: [HouseholdView: [String: Decimal]] = [:]
        var toLabel: [Int] = []
        for account in accounts where !account.disabled {
            let assignment = assignments?[account.id]
            if assignments != nil, assignment == nil { toLabel.append(account.id) }
            let currency = account.currency ?? "?"
            for view in HouseholdView.allCases where counts(view, assignment, supported: assignments != nil) {
                guard let amount = amount(of: account, in: view, assignments: assignments) else { continue }
                byView[view, default: [:]][currency, default: 0] += amount
            }
        }
        return HouseholdTotals(viewsAvailable: assignments != nil, toLabel: toLabel.sorted(), byView: byView)
    }

    /// Whether an account with this assignment belongs to the view at all (a view lists no currency it has no
    /// account in).
    private static func counts(_ view: HouseholdView, _ assignment: AccountAssignment?, supported: Bool) -> Bool {
        switch view {
        case .household: true
        case .me: supported ? assignment.map { $0.owner != .partner } ?? false : true
        case .partner: supported ? assignment.map { $0.owner != .me } ?? false : false
        }
    }
}
