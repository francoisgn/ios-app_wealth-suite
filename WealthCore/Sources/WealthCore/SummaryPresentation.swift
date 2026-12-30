import Foundation

/// What the summary screen shows, computed from `GET /api/summary`, with the totals of `AccountTotals` when the
/// phone has the accounts. Pure: no clock, no network.
public struct SummaryPresentation: Equatable, Sendable {
    public struct Total: Equatable, Sendable, Identifiable {
        public enum Sign: Equatable, Sendable { case negative, zero, positive }

        /// ISO code, or "?" when Powens gave the accounts no currency.
        public let currency: String
        public let amount: Decimal
        /// The amount alone, formatted for the locale: a currency amount, or a plain number for an unknown currency.
        public let amountText: String
        /// "unknown currency" when Powens gave the accounts no currency, else nil. Kept apart from `amountText` so
        /// the screen can wrap between the two, never inside the number.
        public let qualifier: String?
        /// `amountText` with its qualifier in parentheses, for a single-string use (e.g. a VoiceOver label).
        public var text: String { qualifier.map { "\(amountText) (\($0))" } ?? amountText }
        public var id: String { currency }
        public var isKnownCurrency: Bool { currency != Self.unknownCurrency }
        public var sign: Sign { amount < 0 ? .negative : amount == 0 ? .zero : .positive }

        static let unknownCurrency = "?"
        static let unknownQualifier = "unknown currency"
    }

    /// The worth figures of one currency (#132, #168).
    public struct Worth: Equatable, Sendable, Identifiable {
        public let gross: Total
        /// Net worth excluding mortgages.
        public let net: Total
        /// With the user's properties; both nil without a property, or when one cannot be read.
        public let grossWithRealEstate: Total?
        public let netWithRealEstate: Total?
        public var id: String { gross.currency }

        public subscript(figure: WorthFigure) -> Total? {
            switch figure {
            case .gross: gross
            case .net: net
            case .grossWithRealEstate: grossWithRealEstate
            case .netWithRealEstate: netWithRealEstate
            }
        }
    }

    /// Known currencies by code, then the unknown one.
    public let totals: [Total]
    /// One set of figures per currency, in the order of `totals`; empty when the totals are the backend's (summary
    /// only: the gross worth needs the accounts).
    public let worth: [Worth]
    /// The tile can change its large figure: only when there are figures to choose from.
    public var canSwapWorth: Bool { !worth.isEmpty }
    /// Said under the pair when a credit of unknown type was deducted (Q1 on #132); nil otherwise.
    public let unknownCreditNotice: String?
    /// The credits that line is about, by name: the list it opens (#143).
    public let unknownCredits: [AccountsPresentation.Row]
    public let accounts: Int
    public let lastWebhookAt: Date?
    /// Connections the user has to repair, in backend order (`Connection.needsAttention`, rule to confirm in #3).
    public let attention: [Connection]
    /// Every connection with a state, in words (`Connection.status`): those the user must act on and those that
    /// wait or retry.
    public let problems: [ConnectionProblem]
    /// Connections the backend is syncing now (#109), in backend order. Independent of `problems` and `attention`: a connection can be in both.
    public let syncing: [ConnectionSyncing]

    /// The backend has not received any webhook yet (`last_webhook_at` is null): the first bank sync is pending.
    /// A date the app cannot parse still counts as received, so the totals are never hidden by a format change.
    public let isWaitingFirstSync: Bool

    /// A line for the screen under the totals, nil when there is nothing to say. Set when the totals are the
    /// backend's because the accounts could not be had (docs/DECISIONS.md › summary.accounts-fallback).
    public let totalsNotice: String?

    public init(_ summary: Summary, locale: Locale) {
        self.init(
            summary, netWorth: summary.netWorth, accounts: summary.accounts, notice: nil, split: nil, locale: locale)
    }

    /// `/api/summary` answered but `/api/accounts` did not and none are cached (docs/DECISIONS.md ›
    /// summary.accounts-fallback): the backend's totals, with a line saying they were not checked. The next refresh
    /// tries the accounts again.
    public init(accountsUnavailable summary: Summary, locale: Locale) {
        self.init(
            summary, netWorth: summary.netWorth, accounts: summary.accounts, notice: Self.accountsUnavailableNotice,
            split: nil, locale: locale)
    }

    static let accountsUnavailableNotice =
        "Accounts are unavailable: these totals come from the backend and have not been checked. "
        + "Retrying at the next refresh."

    /// The local-first screen (docs/DECISIONS.md › suite.architecture): the totals and the account count come from
    /// the accounts the phone holds, `summary` gives the connections and the last webhook time only.
    public init(_ summary: Summary, totals: AccountTotals, locale: Locale) {
        self.init(
            summary, netWorth: totals.netWorth, accounts: totals.accounts, notice: nil, split: totals, locale: locale)
    }

    static let unknownCreditText = "A credit of unknown type is deducted from the net worth."

    /// The tile's figures, shared by the summary and the All tab of the accounts (#140), so both show the same figures.
    static func worth(_ split: AccountTotals, _ locale: Locale) -> [Worth] {
        func byCurrency(_ amounts: [String: Decimal]?) -> [String: Total] {
            Dictionary(uniqueKeysWithValues: sortedTotals(amounts ?? [:], locale).map { ($0.currency, $0) })
        }
        let nets = byCurrency(split.netExcludingMortgage)
        let grossAll = byCurrency(split.grossWithRealEstate)
        let netAll = byCurrency(split.netWithRealEstate)
        return sortedTotals(split.gross, locale).compactMap { gross in
            nets[gross.currency].map {
                Worth(
                    gross: gross, net: $0, grossWithRealEstate: grossAll[gross.currency],
                    netWithRealEstate: netAll[gross.currency])
            }
        }
    }

    static func unknownCreditNotice(_ split: AccountTotals) -> String? {
        split.hasCreditOfUnknownType ? unknownCreditText : nil
    }

    private static func sortedTotals(_ amounts: [String: Decimal], _ locale: Locale) -> [Total] {
        amounts
            .map { code, amount in
                let isUnknown = code == Total.unknownCurrency
                return Total(
                    currency: code, amount: amount, amountText: Self.format(amount, code, locale),
                    qualifier: isUnknown ? Total.unknownQualifier : nil)
            }
            .sorted { a, b in
                a.isKnownCurrency != b.isKnownCurrency ? a.isKnownCurrency : a.currency < b.currency
            }
    }

    private init(
        _ summary: Summary, netWorth: [String: Decimal], accounts: Int, notice: String?, split: AccountTotals?,
        locale: Locale
    ) {
        totalsNotice = notice
        totals = Self.sortedTotals(netWorth, locale)
        if let split {
            worth = Self.worth(split, locale)
            unknownCreditNotice = Self.unknownCreditNotice(split)
            unknownCredits = AccountsPresentation.unknownCredits(split, locale)
        } else {
            worth = []
            unknownCreditNotice = nil
            unknownCredits = []
        }
        self.accounts = accounts
        lastWebhookAt = summary.lastWebhookAt.flatMap(BackendDate.parse)
        isWaitingFirstSync = summary.lastWebhookAt == nil
        attention = summary.connections.filter(\.needsAttention)
        syncing = summary.connections.compactMap { connection in
            connection.syncStatus.map {
                ConnectionSyncing(id: connection.id, name: connection.connector ?? "Bank #\(connection.id)", status: $0)
            }
        }
        problems = summary.connections.compactMap { connection in
            connection.status.map {
                ConnectionProblem(id: connection.id, name: connection.connector ?? "Bank #\(connection.id)", status: $0)
            }
        }
    }

    static func format(_ amount: Decimal, _ code: String, _ locale: Locale) -> String {
        if code == Total.unknownCurrency {
            return amount.formatted(.number.precision(.fractionLength(2)).locale(locale))
        }
        return amount.formatted(.currency(code: code).locale(locale))
    }
}

/// Timestamps the backend writes with Python's `datetime.isoformat()` (`store.py` › `_now`):
/// `2026-12-07T15:15:16.288195+00:00`, without the fraction when it is zero. The fraction is dropped before parsing
/// so the result does not depend on how many fractional digits a Foundation version accepts; a second does not
/// matter for a data age.
public enum BackendDate {
    public static func parse(_ text: String) -> Date? {
        guard let plain = withoutFraction(text) else { return nil }
        return try? Date(plain, strategy: .iso8601)
    }

    /// `…:16.288195+00:00` → `…:16+00:00`; unchanged without a fraction; nil for a dot with no digits.
    static func withoutFraction(_ text: String) -> String? {
        guard let dot = text.firstIndex(of: ".") else { return text }
        let rest = text[text.index(after: dot)...]
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return nil }
        return String(text[..<dot] + rest.dropFirst(digits.count))
    }
}

/// How old the data is, in the unit a person reads.
public enum DataAge: Equatable, Sendable {
    case justNow
    case minutes(Int)
    case hours(Int)
    case days(Int)

    /// A date in the future (clock skew between the phone and the server) counts as just now.
    public init(from date: Date, to now: Date) {
        let seconds = Int(now.timeIntervalSince(date))
        switch seconds {
        case ..<60: self = .justNow
        case ..<3600: self = .minutes(seconds / 60)
        case ..<86_400: self = .hours(seconds / 3600)
        default: self = .days(seconds / 86_400)
        }
    }

    /// "Updated …" line of the summary screen. A no-break space (U+00A0) joins the quantity and its unit, so the
    /// line wraps before "ago" at accessibility text sizes, never inside "1 h" (#50).
    public var text: String { "Updated \(phrase)" }

    /// "just now", "5 min ago"…, to finish a sentence.
    public var phrase: String {
        switch self {
        case .justNow: "just now"
        case .minutes(let n): "\(n)\u{A0}min ago"
        case .hours(let n): "\(n)\u{A0}h ago"
        case .days(let n): "\(n)\u{A0}day\(n == 1 ? "" : "s") ago"
        }
    }

    /// Older than a day: Powens normally syncs daily, so the screen says the data may be out of date.
    public var isStale: Bool {
        if case .days = self { return true }
        return false
    }
}
