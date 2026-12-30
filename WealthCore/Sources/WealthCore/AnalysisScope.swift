import Foundation

// What an analysis screen looks at (#37): a period in calendar months and a choice of accounts. Shared by the
// monthly balance (#39) and the spending by category (#38); each screen keeps its own scope. The "one category"
// choice is an `Envelope` (#25): its raw values are stored with the scope.

/// The period and the accounts an analysis screen covers (#37).
///
/// Stored as user data, so its JSON form is a contract:
/// `{"version": 1, "period": {"kind": "currentMonth" | "thisYear"} | {"kind": "lastMonths", "count": 6}
/// | {"kind": "custom", "from": "YYYY-MM", "through": "YYYY-MM"}, "accounts": {"kind": "all"}
/// | {"kind": "categories", "categories": ["pea"]} | {"kind": "accounts", "ids": [1, 2]}
/// | {"kind": "withoutInvestments", "included": [3], "excluded": [2]}}`.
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
        case categories(Set<Envelope>)
        /// Account ids (`id` of `/api/accounts`).
        case accounts(Set<Int>)
        /// All but the investment accounts (`Envelope.isInvestment`), with the user's exceptions, by account id. Unlike
        /// a list, it says what happens to an account that appears later: it follows the default.
        case withoutInvestments(included: Set<Int> = [], excluded: Set<Int> = [])
    }

    /// Why the settings sheet refuses to close with this scope.
    public enum Problem: Equatable, Sendable {
        /// Nothing is selected: "choose at least one account".
        case noAccount
        /// Custom range whose end is before its start.
        case endBeforeStart
    }

    /// Why a scope resolves to no account although nothing is wrong with the choice itself.
    public enum Empty: Equatable, Sendable {
        /// The chosen categories hold no enabled account: the screen shows no data and says so.
        case noAccountInCategory

        public var message: String { "No account in this category." }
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
        /// Set when no account is left because of the choice itself: the screen shows this message, not data.
        public let empty: Empty?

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
    /// Disabled accounts are never in (the backend leaves them out of the net worth too). A chosen category with no
    /// enabled account gives no account, and `empty(among:)` says why (decision `analysis.empty-category`): it never
    /// falls back to other accounts. A removed or disabled **specific** account is dropped silently; when nothing of
    /// a non-empty list is left, the scope is every account rather than an empty screen. An empty choice (`problem`)
    /// gives no account.
    /// - Parameter category: the category of an account; by default from its Powens type. Pass the user's own
    ///   classification when there is one.
    public func accountIDs(
        among all: [Account], category: (Account) -> Envelope = { Envelope(powensType: $0.type) }
    ) -> Set<Int> {
        let enabled = all.filter { !$0.disabled }
        let everything = Set(enabled.map(\.id))
        switch accounts {
        case .all:
            return everything
        case .categories(let chosen):
            return Set(enabled.filter { chosen.contains(category($0)) }.map(\.id))
        case .accounts(let chosen):
            if chosen.isEmpty { return [] }
            let left = chosen.intersection(everything)
            return left.isEmpty ? everything : left
        case .withoutInvestments(let included, let excluded):
            return Set(
                enabled.filter { account in
                    included.contains(account.id)
                        || !excluded.contains(account.id) && !category(account).isInvestment
                }.map(\.id))
        }
    }

    /// Why `accountIDs` is empty although the choice is valid: a chosen category holds no enabled account. nil
    /// otherwise, including for an empty choice (that one is `problem`).
    public func empty(
        among all: [Account], category: (Account) -> Envelope = { Envelope(powensType: $0.type) }
    ) -> Empty? {
        guard case .categories(let chosen) = accounts, !chosen.isEmpty,
            accountIDs(among: all, category: category).isEmpty
        else { return nil }
        return .noAccountInCategory
    }

    /// Turns one account's switch on or off. The selection becomes a list of accounts, or `all` when every account
    /// is on (`withoutInvestments` keeps its kind, and the exception); an id that is not an enabled account changes nothing. Switching the last one off is allowed here and
    /// reported by `problem`.
    public mutating func setAccount(
        _ id: Int, included: Bool, among all: [Account],
        category: (Account) -> Envelope = { Envelope(powensType: $0.type) }
    ) {
        let everything = Set(all.filter { !$0.disabled }.map(\.id))
        guard everything.contains(id) else { return }
        if case .withoutInvestments(var with, var without) = accounts {
            // Only what differs from the default is kept.
            with.remove(id)
            without.remove(id)
            let byDefault = all.first { $0.id == id }.map { !category($0).isInvestment } ?? true
            if included != byDefault { if included { with.insert(id) } else { without.insert(id) } }
            accounts = .withoutInvestments(included: with, excluded: without)
            return
        }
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
        category: (Account) -> Envelope = { Envelope(powensType: $0.type) }
    ) -> Resolved {
        let months = period.months(today: today)
        return Resolved(
            accounts: accountIDs(among: all, category: category), from: months.lowerBound, through: months.upperBound,
            empty: empty(among: all, category: category))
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
        var included: [Int]?
        var excluded: [Int]?

        private enum CodingKeys: String, CodingKey {
            case kind, categories, ids, included, excluded
        }

        /// The two lists of exceptions are read one by one: a damaged one does not lose the other.
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decode(String.self, forKey: .kind)
            categories = try c.decodeIfPresent([String].self, forKey: .categories)
            ids = try c.decodeIfPresent([Int].self, forKey: .ids)
            included = try? c.decodeIfPresent([Int].self, forKey: .included)
            excluded = try? c.decodeIfPresent([Int].self, forKey: .excluded)
        }

        init(_ selection: Selection) {
            switch selection {
            case .all: kind = "all"
            case .categories(let chosen):
                kind = "categories"
                categories = chosen.map(\.rawValue).sorted()
            case .accounts(let chosen):
                kind = "accounts"
                ids = chosen.sorted()
            case .withoutInvestments(let with, let without):
                kind = "withoutInvestments"
                included = with.sorted()
                excluded = without.sorted()
            }
        }

        /// nil for a kind or a value this version does not understand, and for an empty choice (never stored: the
        /// sheet refuses it).
        var selection: Selection? {
            switch kind {
            case "all": return .all
            case "categories":
                let known = Set((categories ?? []).compactMap(Envelope.init(rawValue:)))
                return known.isEmpty ? nil : .categories(known)
            case "accounts":
                guard let ids, !ids.isEmpty else { return nil }
                return .accounts(Set(ids))
            case "withoutInvestments":
                return .withoutInvestments(included: Set(included ?? []), excluded: Set(excluded ?? []))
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
