import Foundation

/// An amount in one currency. `currency` is nil when the backend gave none (an account without currency, or a
/// position whose account is unknown): such amounts are never added to another currency's.
public struct CurrencyAmount: Equatable, Sendable, Identifiable {
    public let currency: String?
    public let value: Decimal
    public var id: String { currency ?? "" }

    public init(currency: String?, value: Decimal) {
        self.currency = currency
        self.value = value
    }
}

/// One line of the investments screen: a position, or a whole account that has no positions (#25: "accounts with
/// no positions count as one line of the envelope's default class").
public struct PortfolioLine: Equatable, Sendable, Identifiable {
    public enum Source: Equatable, Sendable {
        /// `Investment.id`.
        case position(Int)
        /// `Account.id` of an account without positions.
        case account(Int)
    }

    public let source: Source
    public let label: String
    /// ISIN or other code as Powens gives it; nil for an account line.
    public let code: String?
    public let quantity: Decimal?
    public let unitValue: Decimal?
    /// Value of the position, or balance of the account for an account line.
    public let valuation: Decimal?
    /// Gain or loss as Powens gives it (`diff`).
    public let gain: Decimal?
    /// Currency of the line's account.
    public let currency: String?
    /// Effective envelope of the line's account.
    public let envelope: Envelope
    /// Effective class, and the class without the user's override.
    public let assetClass: AssetClass
    public let defaultAssetClass: AssetClass
    public let isOverridden: Bool

    /// `i<investment id>` or `a<account id>`.
    public var id: String {
        switch source {
        case .position(let id): "i\(id)"
        case .account(let id): "a\(id)"
        }
    }
}

/// An account with its lines. The positions of an account the backend does not list are gathered under one
/// "unknown account" (`accountID` nil), so that no position disappears from the screen.
public struct PortfolioAccount: Equatable, Sendable, Identifiable {
    /// `Account.id`; nil for the unknown account.
    public let accountID: Int?
    public let name: String
    public let connector: String?
    public let currency: String?
    public let envelope: Envelope
    public let defaultEnvelope: Envelope
    public let isEnvelopeOverridden: Bool
    /// False when the account's only line is the account itself.
    public let hasPositions: Bool
    /// Largest valuation first, lines without a valuation last.
    public let lines: [PortfolioLine]

    public var id: String { accountID.map { "a\($0)" } ?? "unknown" }

    /// Sum of the lines' valuations. For an account with positions this is what the positions are worth, not the
    /// account's balance: the Powens docs do not say whether the balance also counts cash that is not a position.
    public var total: Decimal { lines.compactMap(\.valuation).reduce(0, +) }
}

/// The accounts of one envelope.
public struct EnvelopeGroup: Equatable, Sendable, Identifiable {
    public let envelope: Envelope
    /// By name, then id.
    public let accounts: [PortfolioAccount]
    /// One total per currency, by currency code, amounts without a currency last.
    public let totals: [CurrencyAmount]
    public var id: Envelope { envelope }
}

/// One part of an allocation.
public struct AllocationSlice<Key: Hashable & Sendable>: Equatable, Sendable, Identifiable {
    public let key: Key
    public let value: Decimal
    /// Part of the allocation's total, 0...1.
    public let share: Double
    public var id: Key { key }

    public init(key: Key, value: Decimal, share: Double) {
        self.key = key
        self.value = value
        self.share = share
    }
}

/// How the savings and investments in one currency are split. Both splits cover the same lines, so they add up to
/// the same `total`.
public struct Allocation: Equatable, Sendable, Identifiable {
    public let currency: String?
    public let total: Decimal
    /// In the order of `AssetClass.allCases`, classes that hold nothing left out.
    public let byAssetClass: [AllocationSlice<AssetClass>]
    /// In the order of `Envelope.allCases`, envelopes that hold nothing left out.
    public let byEnvelope: [AllocationSlice<Envelope>]
    public var id: String { currency ?? "" }
}

/// What the investments screen shows (#25), computed from the backend's accounts and positions and the user's
/// overrides.
///
/// Scope: disabled accounts are left out, as in the backend's net worth; so are deleted positions. Every other
/// account is in `accounts` (for the classification editor); `envelopes` and `allocations` cover savings and
/// investments only (`Envelope.isSavingsOrInvestment`: no current account, no debt). Amounts are never converted:
/// one total and one allocation per currency.
public struct Portfolio: Equatable, Sendable {
    /// Every enabled account, by id, then the unknown account if any.
    public let accounts: [PortfolioAccount]
    /// Savings and investments, in the order of `Envelope.allCases`, empty envelopes left out.
    public let envelopes: [EnvelopeGroup]
    /// One per currency, by currency code, amounts without a currency last. Only lines worth more than zero are
    /// shared out: a negative or empty line has no part of a whole.
    public let allocations: [Allocation]
    /// Accounts whose envelope is to classify (the unknown account is not one: it has no envelope to set).
    public let accountsToClassify: [PortfolioAccount]
    /// Lines of `envelopes` whose asset class is to classify, in screen order. The single line of an account whose
    /// envelope is itself to classify is not listed: choosing the envelope comes first and may settle the class.
    public let linesToClassify: [PortfolioLine]

    public var toClassifyCount: Int { accountsToClassify.count + linesToClassify.count }

    public init(accounts: [Account], investments: [Investment], overrides: ClassificationOverrides) {
        let classifier = Classifier(overrides: overrides)
        let enabled = accounts.filter { !$0.disabled }.sorted { $0.id < $1.id }
        let known = Set(accounts.map(\.id))
        let live = investments.filter { !$0.isDeleted }
        let positions = Dictionary(grouping: live.filter { $0.idAccount.map(known.contains) == true }) {
            $0.idAccount ?? 0
        }
        let orphans = live.filter { $0.idAccount.map(known.contains) != true }

        var all = enabled.map { account in
            let envelope = classifier.envelope(of: account)
            let own = positions[account.id] ?? []
            let lines =
                own.isEmpty
                ? [Self.line(of: account, envelope: envelope, classifier: classifier)]
                : own.map { Self.line(of: $0, envelope: envelope, currency: account.currency, classifier: classifier) }
            return PortfolioAccount(
                accountID: account.id, name: Self.text(account.name) ?? "Account #\(account.id)",
                connector: Self.text(account.connector), currency: Self.text(account.currency), envelope: envelope,
                defaultEnvelope: classifier.defaultEnvelope(of: account),
                isEnvelopeOverridden: overrides.envelope(ofAccount: account.id) != nil, hasPositions: !own.isEmpty,
                lines: Self.sorted(lines))
        }
        if !orphans.isEmpty {
            let lines = orphans.map {
                Self.line(of: $0, envelope: .toClassify, currency: nil, classifier: classifier)
            }
            all.append(
                PortfolioAccount(
                    accountID: nil, name: "Unknown account", connector: nil, currency: nil, envelope: .toClassify,
                    defaultEnvelope: .toClassify, isEnvelopeOverridden: false, hasPositions: true,
                    lines: Self.sorted(lines)))
        }
        self.accounts = all

        let inScope = all.filter(\.envelope.isSavingsOrInvestment)
        envelopes = Envelope.allCases.compactMap { envelope in
            let members = inScope.filter { $0.envelope == envelope }.sorted {
                ($0.name, $0.accountID ?? .max) < ($1.name, $1.accountID ?? .max)
            }
            guard !members.isEmpty else { return nil }
            let totals = Dictionary(grouping: members, by: \.currency).map { currency, accounts in
                CurrencyAmount(currency: currency, value: accounts.map(\.total).reduce(0, +))
            }
            return EnvelopeGroup(
                envelope: envelope, accounts: members,
                totals: totals.sorted { Self.currencyOrder($0.currency, $1.currency) })
        }

        let shown = envelopes.flatMap(\.accounts)
        accountsToClassify = all.filter { $0.accountID != nil && $0.envelope == .toClassify }
        linesToClassify = shown.flatMap { account in
            account.lines.filter { line in
                line.assetClass == .toClassify
                    && (account.hasPositions || account.envelope != .toClassify)
            }
        }

        let shared = shown.flatMap(\.lines).filter { ($0.valuation ?? 0) > 0 }
        allocations = Dictionary(grouping: shared, by: \.currency)
            .map { currency, lines in
                let total = lines.compactMap(\.valuation).reduce(0, +)
                return Allocation(
                    currency: currency, total: total,
                    byAssetClass: Self.slices(lines, total: total, key: \.assetClass),
                    byEnvelope: Self.slices(lines, total: total, key: \.envelope))
            }
            .sorted { Self.currencyOrder($0.currency, $1.currency) }
    }

    private static func line(
        of investment: Investment, envelope: Envelope, currency: String?, classifier: Classifier
    ) -> PortfolioLine {
        PortfolioLine(
            source: .position(investment.id),
            label: text(investment.label) ?? text(investment.code) ?? "Position #\(investment.id)",
            code: text(investment.code), quantity: investment.quantity, unitValue: investment.unitValue,
            valuation: investment.valuation, gain: investment.diff, currency: text(currency), envelope: envelope,
            assetClass: classifier.assetClass(of: investment, in: envelope),
            defaultAssetClass: classifier.defaultAssetClass(of: investment, in: envelope),
            isOverridden: classifier.overrides.assetClass(ofInvestment: investment.id) != nil)
    }

    private static func line(of account: Account, envelope: Envelope, classifier: Classifier) -> PortfolioLine {
        PortfolioLine(
            source: .account(account.id), label: text(account.name) ?? "Account #\(account.id)", code: nil,
            quantity: nil, unitValue: nil, valuation: account.balance, gain: nil, currency: text(account.currency),
            envelope: envelope,
            assetClass: classifier.assetClass(ofAccountWithoutPositions: account.id, in: envelope),
            defaultAssetClass: envelope.defaultAssetClass ?? .toClassify,
            isOverridden: classifier.overrides.assetClass(ofAccount: account.id) != nil)
    }

    private static func slices<Key: Hashable & Sendable & CaseIterable>(
        _ lines: [PortfolioLine], total: Decimal, key: KeyPath<PortfolioLine, Key>
    ) -> [AllocationSlice<Key>] {
        let sums = Dictionary(grouping: lines) { $0[keyPath: key] }
            .mapValues { $0.compactMap(\.valuation).reduce(0, +) }
        return Key.allCases.compactMap { key in
            guard let value = sums[key] else { return nil }
            let share = NSDecimalNumber(decimal: value / total).doubleValue
            return AllocationSlice(key: key, value: value, share: share)
        }
    }

    /// Largest valuation first, lines without a valuation last, then by id for a stable order.
    private static func sorted(_ lines: [PortfolioLine]) -> [PortfolioLine] {
        lines.sorted { a, b in
            switch (a.valuation, b.valuation) {
            case (let x?, let y?) where x != y: x > y
            case (.some, nil): true
            case (nil, .some): false
            default: a.id < b.id
            }
        }
    }

    /// By currency code, no currency last.
    private static func currencyOrder(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (let x?, let y?): x < y
        case (.some, nil): true
        default: false
        }
    }

    /// The text, or nil when it is missing or blank.
    private static func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// Texts of the investments screen, for one locale.
public struct PortfolioFormat: Sendable {
    public let locale: Locale

    public init(locale: Locale = .current) {
        self.locale = locale
    }

    /// The amount in its currency; without a currency, the bare number with two decimals; "—" for no amount.
    public func amount(_ value: Decimal?, currency: String?) -> String {
        guard let value else { return "—" }
        guard let currency else {
            return value.formatted(.number.precision(.fractionLength(2)).locale(locale))
        }
        return value.formatted(.currency(code: currency).locale(locale))
    }

    /// A gain or a loss with its sign ("+" for a gain, none for zero); nil for no amount.
    public func gain(_ value: Decimal?, currency: String?) -> String? {
        guard let value else { return nil }
        return (value > 0 ? "+" : "") + amount(value, currency: currency)
    }

    /// Up to four decimals, no trailing zeros.
    public func quantity(_ value: Decimal) -> String {
        value.formatted(.number.precision(.fractionLength(0...4)).locale(locale))
    }

    /// A share of 0...1 as a percentage with at most one decimal; a part too small to show is "<0.1%".
    public func share(_ value: Double) -> String {
        if value > 0, value < 0.0005 {
            return "<" + 0.001.formatted(.percent.precision(.fractionLength(1)).locale(locale))
        }
        return value.formatted(.percent.precision(.fractionLength(0...1)).locale(locale))
    }
}
