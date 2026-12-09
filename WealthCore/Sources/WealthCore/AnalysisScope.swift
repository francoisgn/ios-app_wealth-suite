import Foundation

// What an analysis screen looks at (#37): a period in calendar months and a choice of accounts. Shared by the
// monthly balance (#39) and the spending by category (#38); each screen keeps its own scope.

/// Category of an account, the "one category" choice of the scope. The raw values are stored with the scope: a case
/// can be added, never renamed or removed.
///
/// Same categories and same table as the envelopes decided in issue #25 (investments lot, not merged when this was
/// written): once `Envelope` is on the integration branch the two are one type.
public enum AccountCategory: String, Codable, CaseIterable, Sendable {
    /// Day-to-day money: checking accounts and cards.
    case current
    case passbookSavings
    case pea
    /// Securities account ("compte-titres ordinaire", CTO).
    case securitiesAccount
    /// Life insurance and capitalisation contracts.
    case lifeInsurance
    /// Retirement and employee savings.
    case retirement
    case realEstate
    case crowdlending
    case debts
    /// Unknown or new Powens type: the user decides.
    case toClassify

    /// Category of each Powens account type (`type` of `/api/accounts`), as decided in issue #25. The type names are
    /// the `AccountTypeName` values of
    /// https://docs.powens.com/api-reference/products/data-aggregation/bank-account-types.md (read 2026-12-09).
    /// `joint` (deprecated there) is not in the issue's table: like any type missing here, it is to classify.
    static let powensTypes: [String: AccountCategory] = [
        "checking": .current, "card": .current,
        "livret_a": .passbookSavings, "livret_b": .passbookSavings, "ldds": .passbookSavings,
        "cel": .passbookSavings, "pel": .passbookSavings, "csl": .passbookSavings, "savings": .passbookSavings,
        "cat": .passbookSavings, "deposit": .passbookSavings,
        "pea": .pea,
        "market": .securitiesAccount,
        "lifeinsurance": .lifeInsurance, "capitalisation": .lifeInsurance,
        "per": .retirement, "perp": .retirement, "perco": .retirement, "pee": .retirement, "madelin": .retirement,
        "article83": .retirement, "rsp": .retirement,
        "real_estate": .realEstate,
        "crowdlending": .crowdlending,
        "loan": .debts, "consumercredit": .debts, "revolvingcredit": .debts,
        "unknown": .toClassify,
    ]

    /// Category of an account from its Powens type. Missing, empty or unknown type: to classify.
    public init(powensType: String?) {
        let key = (powensType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self = Self.powensTypes[key] ?? .toClassify
    }
}

/// The period and the accounts an analysis screen covers (#37).
///
/// Stored as user data, so its JSON form is a contract:
/// `{"version": 1, "period": {"kind": "currentMonth" | "thisYear"} | {"kind": "lastMonths", "count": 6}
/// | {"kind": "custom", "from": "YYYY-MM", "through": "YYYY-MM"}, "accounts": {"kind": "all"}
/// | {"kind": "categories", "categories": ["pea"]} | {"kind": "accounts", "ids": [1, 2]}}`.
/// Decoding never fails on a part it does not understand (written by a later version, or damaged): that part alone
/// comes back as its default, so a stored scope stays readable.
public struct AnalysisScope: Codable, Equatable, Sendable {
    /// Whole calendar months; the presets end with the current month, which is still in progress.
    public enum Period: Equatable, Sendable {
        case currentMonth
        /// The current month and the `count - 1` months before it (the sheet offers 3, 6 and 12).
        case lastMonths(Int)
        /// From January of the current year.
        case thisYear
        /// Both months included. `through` before `from` is refused by `AnalysisScope.problem`.
        case custom(from: MonthKey, through: MonthKey)

        /// First and last month of the period, for a user whose current day is `today` (their local day, #30).
        /// A preset stops at 0001-01; a custom range that ends before it starts is its first month alone.
        public func months(today: LocalDay) -> ClosedRange<MonthKey> {
            let current = MonthKey(today)
            switch self {
            case .currentMonth:
                return current...current
            case .lastMonths(let count):
                // Months counted from 0001-01, so going back never depends on the length of a month.
                let index = (current.year - 1) * 12 + (current.month - 1)
                let first = max(0, index - (max(1, count) - 1))
                return (MonthKey(year: first / 12 + 1, month: first % 12 + 1) ?? current)...current
            case .thisYear:
                return (MonthKey(year: current.year, month: 1) ?? current)...current
            case .custom(let from, let through):
                return from...max(from, through)
            }
        }
    }

    /// Which accounts: all of them, those of some categories, or a hand-picked list.
    public enum Selection: Equatable, Sendable {
        case all
        case categories(Set<AccountCategory>)
        /// Account ids (`id` of `/api/accounts`).
        case accounts(Set<Int>)
    }

    /// Why the settings sheet refuses to close with this scope.
    public enum Problem: Equatable, Sendable {
        /// Nothing is selected: "choose at least one account".
        case noAccount
        /// Custom range whose end is before its start.
        case endBeforeStart
    }

    /// The accounts of one bank connection, for the sheet's switches.
    public struct Bank: Equatable, Sendable {
        /// nil groups the accounts the backend sent without a connection.
        public let idConnection: Int?
        public let connector: String?
        /// By id.
        public let accounts: [Account]
    }

    /// A scope turned into what the engines take.
    public struct Resolved: Equatable, Sendable {
        /// `accounts` of `MonthlyBalance.report`.
        public let accounts: Set<Int>
        /// `from` of `MonthlyBalance.report`.
        public let from: MonthKey
        /// `through` of `MonthlyBalance.report`.
        public let through: MonthKey

        /// The transactions of these accounts dated within these months, in their input order. One without an
        /// account or without a valid `YYYY-MM-DD` date is left out.
        public func transactions(_ all: [BankTransaction]) -> [BankTransaction] {
            all.filter { transaction in
                guard let account = transaction.idAccount, accounts.contains(account),
                    let day = transaction.date.flatMap(LocalDay.init(iso:))
                else { return false }
                return (from...max(from, through)).contains(MonthKey(day))
            }
        }
    }

    public var period: Period
    public var accounts: Selection

    /// Without arguments: the last 12 months of every account.
    public init(period: Period = .lastMonths(12), accounts: Selection = .all) {
        self.period = period
        self.accounts = accounts
    }

    /// What the sheet must refuse, if anything. An account removed since the scope was stored is not a problem
    /// (`accountIDs`).
    public var problem: Problem? {
        switch accounts {
        case .categories(let chosen) where chosen.isEmpty: return .noAccount
        case .accounts(let chosen) where chosen.isEmpty: return .noAccount
        default: break
        }
        if case .custom(let from, let through) = period, through < from { return .endBeforeStart }
        return nil
    }

    /// The ids of the accounts in the scope, among the accounts the backend lists now.
    ///
    /// Disabled accounts are never in (the backend leaves them out of the net worth too). An account removed or
    /// disabled since the choice was made is dropped silently; when nothing of a non-empty choice is left, the
    /// scope is every account rather than an empty screen. Only an empty choice (`problem`) gives no account.
    /// - Parameter category: the category of an account; by default from its Powens type. Pass the user's own
    ///   classification when there is one.
    public func accountIDs(
        among all: [Account], category: (Account) -> AccountCategory = { AccountCategory(powensType: $0.type) }
    ) -> Set<Int> {
        let enabled = all.filter { !$0.disabled }
        let everything = Set(enabled.map(\.id))
        switch accounts {
        case .all:
            return everything
        case .categories(let chosen):
            if chosen.isEmpty { return [] }
            let matching = Set(enabled.filter { chosen.contains(category($0)) }.map(\.id))
            return matching.isEmpty ? everything : matching
        case .accounts(let chosen):
            if chosen.isEmpty { return [] }
            let left = chosen.intersection(everything)
            return left.isEmpty ? everything : left
        }
    }

    /// Turns one account's switch on or off. The selection becomes a list of accounts, or `all` when every account
    /// is on; an id that is not an enabled account changes nothing. Switching the last one off is allowed here and
    /// reported by `problem`.
    public mutating func setAccount(
        _ id: Int, included: Bool, among all: [Account],
        category: (Account) -> AccountCategory = { AccountCategory(powensType: $0.type) }
    ) {
        let everything = Set(all.filter { !$0.disabled }.map(\.id))
        guard everything.contains(id) else { return }
        var chosen = accountIDs(among: all, category: category)
        if included { chosen.insert(id) } else { chosen.remove(id) }
        accounts = chosen == everything ? .all : .accounts(chosen)
    }

    /// The enabled accounts grouped by bank connection (by connection id, accounts without one last).
    public static func banks(_ all: [Account]) -> [Bank] {
        let groups = Dictionary(grouping: all.filter { !$0.disabled }, by: \.idConnection)
        return groups.map { connection, accounts in
            Bank(
                idConnection: connection, connector: accounts.sorted { $0.id < $1.id }.compactMap(\.connector).first,
                accounts: accounts.sorted { $0.id < $1.id })
        }
        .sorted { ($0.idConnection ?? Int.max) < ($1.idConnection ?? Int.max) }
    }

    /// The accounts and the months to give to `MonthlyBalance.report(transactions:accounts:from:through:today:)`.
    public func resolved(
        accounts all: [Account], today: LocalDay,
        category: (Account) -> AccountCategory = { AccountCategory(powensType: $0.type) }
    ) -> Resolved {
        let months = period.months(today: today)
        return Resolved(
            accounts: accountIDs(among: all, category: category), from: months.lowerBound, through: months.upperBound)
    }

    // MARK: Stored form

    private static let version = 1

    private enum CodingKeys: String, CodingKey {
        case version, period, accounts
    }

    private struct StoredPeriod: Codable {
        var kind: String
        var count: Int?
        var from: String?
        var through: String?

        init(_ period: Period) {
            switch period {
            case .currentMonth: kind = "currentMonth"
            case .lastMonths(let months):
                kind = "lastMonths"
                count = months
            case .thisYear: kind = "thisYear"
            case .custom(let first, let last):
                kind = "custom"
                from = first.description
                through = last.description
            }
        }

        /// nil for a kind or a value this version does not understand.
        var period: Period? {
            switch kind {
            case "currentMonth": return .currentMonth
            case "thisYear": return .thisYear
            case "lastMonths":
                guard let count, count >= 1 else { return nil }
                return .lastMonths(count)
            case "custom":
                guard let first = from.flatMap(MonthKey.init(iso:)), let last = through.flatMap(MonthKey.init(iso:)),
                    first <= last
                else { return nil }
                return .custom(from: first, through: last)
            default: return nil
            }
        }
    }

    private struct StoredSelection: Codable {
        var kind: String
        /// Raw values, so that a category added by a later version does not make the others unreadable.
        var categories: [String]?
        var ids: [Int]?

        init(_ selection: Selection) {
            switch selection {
            case .all: kind = "all"
            case .categories(let chosen):
                kind = "categories"
                categories = chosen.map(\.rawValue).sorted()
            case .accounts(let chosen):
                kind = "accounts"
                ids = chosen.sorted()
            }
        }

        /// nil for a kind or a value this version does not understand, and for an empty choice (never stored: the
        /// sheet refuses it).
        var selection: Selection? {
            switch kind {
            case "all": return .all
            case "categories":
                let known = Set((categories ?? []).compactMap(AccountCategory.init(rawValue:)))
                return known.isEmpty ? nil : .categories(known)
            case "accounts":
                guard let ids, !ids.isEmpty else { return nil }
                return .accounts(Set(ids))
            default: return nil
            }
        }
    }

    public init(from decoder: any Decoder) throws {
        let fallback = AnalysisScope()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        period = (try? c.decodeIfPresent(StoredPeriod.self, forKey: .period))?.period ?? fallback.period
        accounts = (try? c.decodeIfPresent(StoredSelection.self, forKey: .accounts))?.selection ?? fallback.accounts
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.version, forKey: .version)
        try c.encode(StoredPeriod(period), forKey: .period)
        try c.encode(StoredSelection(accounts), forKey: .accounts)
    }
}
