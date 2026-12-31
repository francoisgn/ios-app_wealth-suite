import Foundation

/// Group of the accounts list (#36). Each account falls in one group from its Powens `type`.
///
/// **Stand-in for the shared classification of #33.** Issue #33 plans one table (Powens type → envelope, with the
/// user's override) for the net worth history and the investments screen; none is on `master` yet, and
/// `Envelope` (PR #27) and `AccountKind` (PR #28) are not merged. Until then this maps the raw Powens `type` of
/// `GET /api/accounts` to the five groups the issue names, and nothing else: no side (asset or liability), no
/// liquidity, no user override of the type. When #33 lands, `init(powensType:)` is the one place to replace.
///
/// Type names: https://docs.powens.com/api-reference/products/data-aggregation/bank-account-types (as listed in
/// `Envelope.powensTypes` of PR #27, read 2026-12-08). `card` is with the current accounts as in #27 (#28 counts it
/// as a liability: to settle in #33). `joint` (deprecated by Powens) and any other name are "To classify".
public enum AccountGroup: String, Codable, CaseIterable, Sendable {
    case current
    case savings
    case investments
    case credit
    /// Unknown, missing or new Powens type: never hidden.
    case toClassify

    static let powensTypes: [String: AccountGroup] = [
        "checking": .current, "card": .current,
        "livret_a": .savings, "livret_b": .savings, "ldds": .savings, "cel": .savings, "pel": .savings,
        "csl": .savings, "savings": .savings, "cat": .savings, "deposit": .savings,
        "pea": .investments, "market": .investments, "lifeinsurance": .investments, "capitalisation": .investments,
        "per": .investments, "perp": .investments, "perco": .investments, "pee": .investments,
        "madelin": .investments, "article83": .investments, "rsp": .investments, "real_estate": .investments,
        "crowdlending": .investments,
        "loan": .credit, "consumercredit": .credit, "revolvingcredit": .credit,
    ]

    public init(powensType: String?) {
        let key = (powensType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self = Self.powensTypes[key] ?? .toClassify
    }

    public var title: String {
        switch self {
        case .current: "Current"
        case .savings: "Savings"
        case .investments: "Investments"
        case .credit: "Credit"
        case .toClassify: "To classify"
        }
    }
}

/// What the accounts screen shows, computed on the phone from `GET /api/accounts` and the user's `AccountOrder`.
/// Pure: no clock, no network. Disabled accounts are left out, as the backend leaves them out of the net worth,
/// except in the list of one bank (`connection`, #123), where they stay in, greyed, so the bank's list is complete.
public struct AccountsPresentation: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: Int
        public let name: String
        /// The connector as the backend sends it (`connector` of `/api/accounts`).
        public let bank: String?
        /// Nil when the backend sent no balance.
        public let amountText: String?
        public let currency: String
        public let isNegative: Bool
        /// Shown greyed: a disabled account (deleted at the bank, only in a bank's list) or one the user hid in the
        /// Powens webview (`display` false). Decision `accounts.display`.
        public let isGreyed: Bool
        /// A credit (`loan`, `consumercredit`, `revolvingcredit`): its screen has the type picker (#143).
        public let isCredit: Bool
        /// The type the bank gives a credit, whatever the user set; nil when unknown or not a credit.
        public let bankCreditType: CreditType?
    }

    public struct Group: Equatable, Sendable, Identifiable {
        public let group: AccountGroup
        public let rows: [Row]
        /// Per currency, like the summary: known codes first, the unknown currency last.
        public let totals: [SummaryPresentation.Total]
        public var id: AccountGroup { group }
    }

    public enum Tab: Hashable, Sendable {
        case all
        case group(AccountGroup)
    }

    /// Non-empty groups, in the user's order.
    public let groups: [Group]
    public let totals: [SummaryPresentation.Total]
    /// The summary's tile for the All tab (#140): the same figures per currency, built
    /// like the summary's from the same accounts; empty when no account is counted.
    public let worth: [SummaryPresentation.Worth]
    /// The summary's unknown-credit line, under the pair; nil otherwise.
    public let unknownCreditNotice: String?
    /// The credits that line is about, by name: the list it opens (#143).
    public let unknownCredits: [Row]

    /// "All", then one tab per non-empty group, in the user's order.
    public var tabs: [Tab] { [.all] + groups.map { .group($0.group) } }

    /// The accounts of a tab: for "All", each group's accounts after the other.
    public func rows(for tab: Tab) -> [Row] {
        switch tab {
        case .all: groups.flatMap(\.rows)
        case .group(let group): groups.first { $0.group == group }?.rows ?? []
        }
    }

    /// - Parameter connection: only the accounts of this bank connection (`id_connection`), in the same groups and
    ///   order as the accounts screen; disabled ones are listed (greyed) but never counted. nil: every account.
    /// - Parameter creditTypes: the types the user set (`UserDataModel.creditTypes`), over the bank's.
    /// - Parameter properties: the user's properties, for the worth of the whole list; a bank's own list has none.
    public init(
        accounts: [Account], order: AccountOrder, locale: Locale, connection: Int? = nil,
        creditTypes: [Int: CreditType] = [:], properties: PropertyBook = .empty
    ) {
        let scoped = connection.map { id in accounts.filter { $0.idConnection == id } } ?? accounts
        let enabled = scoped.filter { !$0.disabled }
        let listed = connection == nil ? enabled : scoped
        let byGroup = Dictionary(grouping: listed) { AccountGroup(powensType: $0.type) }
        groups = Self.ordered(AccountGroup.allCases, by: order.groups) { $0.rawValue }
            .compactMap { group -> Group? in
                guard let members = byGroup[group], !members.isEmpty else { return nil }
                let sorted = Self.ordered(
                    members.sorted(by: Self.byNameThenId), by: order.accounts[group.rawValue] ?? []
                ) { $0.id }
                return Group(
                    group: group, rows: sorted.map { Self.row($0, locale) },
                    totals: Self.totals(of: sorted.filter { !$0.disabled }, locale))
            }
        totals = Self.totals(of: enabled, locale)
        let split = AccountTotals(enabled, creditTypes: creditTypes, properties: properties)
        worth = SummaryPresentation.worth(split, locale)
        unknownCreditNotice = SummaryPresentation.unknownCreditNotice(split)
        unknownCredits = Self.unknownCredits(split, locale)
    }

    // MARK: ordering

    /// `defaults` with the items named by `saved` first, in that order; a name that matches no item, or repeats, is
    /// ignored; the other items follow in their default order.
    static func ordered<T, Key: Hashable>(_ defaults: [T], by saved: [Key], key: (T) -> Key) -> [T] {
        var remaining = defaults
        var result: [T] = []
        var seen = Set<Key>()
        for name in saved where seen.insert(name).inserted {
            if let index = remaining.firstIndex(where: { key($0) == name }) {
                result.append(remaining.remove(at: index))
            }
        }
        return result + remaining
    }

    private static func byNameThenId(_ a: Account, _ b: Account) -> Bool {
        let order = name(a).localizedCaseInsensitiveCompare(name(b))
        return order == .orderedSame ? a.id < b.id : order == .orderedAscending
    }

    static func name(_ account: Account) -> String {
        let text = account.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "Account \(account.id)" : text
    }

    // MARK: figures

    static func currency(_ account: Account) -> String {
        let code = account.currency?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return code.isEmpty ? SummaryPresentation.Total.unknownCurrency : code
    }

    /// The rows of the unknown-type credits, shared by the summary and the All tab.
    static func unknownCredits(_ split: AccountTotals, _ locale: Locale) -> [Row] {
        split.creditsOfUnknownType.sorted(by: byNameThenId).map { row($0, locale) }
    }

    static func row(_ account: Account, _ locale: Locale) -> Row {
        let code = currency(account)
        return Row(
            id: account.id, name: name(account), bank: account.connector,
            amountText: account.balance.map { SummaryPresentation.format($0, code, locale) }, currency: code,
            isNegative: (account.balance ?? 0) < 0, isGreyed: account.disabled || account.display == false,
            isCredit: account.isCredit, bankCreditType: account.bankCreditType)
    }

    private static func totals(of accounts: [Account], _ locale: Locale) -> [SummaryPresentation.Total] {
        var sums: [String: Decimal] = [:]
        for account in accounts {
            guard let balance = account.balance else { continue }
            sums[currency(account), default: 0] += balance
        }
        return sums.map { code, amount in
            let isUnknown = code == SummaryPresentation.Total.unknownCurrency
            return SummaryPresentation.Total(
                currency: code, amount: amount, amountText: SummaryPresentation.format(amount, code, locale),
                qualifier: isUnknown ? SummaryPresentation.Total.unknownQualifier : nil)
        }
        .sorted { a, b in a.isKnownCurrency != b.isKnownCurrency ? a.isKnownCurrency : a.currency < b.currency }
    }
}
