import Foundation

/// Net worth per currency and account count, computed on the phone from the `GET /api/accounts` rows
/// (docs/DECISIONS.md › suite.architecture). Same rule as the backend's `/api/summary` (`store.py` › `summary`), so
/// the two can be compared: enabled accounts only, grouped by currency ("?" when Powens gave none), an account
/// without a balance counts and adds nothing. The Powens `display` flag is not read (#64 decides). Pure.
public struct AccountTotals: Equatable, Sendable {
    /// Sum of the balances of the enabled accounts, per ISO currency code ("?" for none). Exact: not rounded.
    public let netWorth: [String: Decimal]
    /// Number of enabled accounts.
    public let accounts: Int
    /// Gross worth per currency (#132, docs/DECISIONS.md › networth.gross): the balances of the enabled accounts that
    /// are not liabilities (`AccountKind`), with their sign (an overdraft lowers it). A currency held only in debts
    /// is listed at 0.
    public let gross: [String: Decimal]
    /// Net worth excluding mortgages per currency (#132, networth.excl-mortgage): `gross` minus the absolute balance
    /// (networth.liabilities: the sign is not trusted) of every liability that is not a mortgage: by the user's type
    /// when set (#143), else by the bank's (`Account.bankCreditType`).
    public let netExcludingMortgage: [String: Decimal]
    /// Worth including real estate per currency (#168, networth.with-real-estate): `gross` plus the value of every
    /// property, and that minus the absolute balance of every liability, mortgages included, set against a property or
    /// not. Of a shared property and its credits, the user's own part only (realestate.share). Nil without a property, or when one cannot be read: never a figure that looks complete and is not.
    /// For the same reason a currency with a credit of unknown balance has no net including real estate.
    public let grossWithRealEstate: [String: Decimal]?
    public let netWithRealEstate: [String: Decimal]?
    /// A deducted credit that could be a mortgage: a `loan` account with no loan type, or a loan type that is the
    /// generic `loan` or not in the Powens list, and no type set by the user; the screen says so (Q1 on #132, widened on 2026-12-19).
    public var hasCreditOfUnknownType: Bool { !creditsOfUnknownType.isEmpty }
    /// Those credits, in the order of the rows: the list behind the line (#143).
    let creditsOfUnknownType: [Account]

    /// - Parameter creditTypes: the types the user set, by account id (`UserDataModel.creditTypes`): each wins over the
    ///   bank's. One on an account that is not a credit is ignored.
    /// - Parameter properties: the user's properties (`UserDataModel.propertyBook`).
    public init(_ rows: [Account], creditTypes: [Int: CreditType] = [:], properties: PropertyBook = .empty) {
        let enabled = rows.filter { !$0.disabled }
        var sums: [String: Decimal] = [:]
        var gross: [String: Decimal] = [:]
        var net: [String: Decimal] = [:]
        var debts: [String: Decimal] = [:]
        var unknownDebts: Set<String> = []
        var unknownType: [Account] = []
        for account in enabled {
            let code = account.currency.flatMap { $0.isEmpty ? nil : $0 } ?? SummaryPresentation.Total.unknownCurrency
            let balance = account.balance ?? 0
            sums[code, default: 0] += balance
            gross[code, default: 0] += 0
            net[code, default: 0] += 0
            guard AccountKind(powensType: account.type) == .liability else {
                gross[code, default: 0] += balance
                net[code, default: 0] += balance
                continue
            }
            let part = properties.holder(of: account.id).map(PropertyScope.mine.ofCredits) ?? 1
            debts[code, default: 0] += abs(balance) * part
            if account.balance == nil { unknownDebts.insert(code) }
            // The user's type wins over the bank's (networth.loan-type-override, #143).
            let type = creditTypes[account.id] ?? account.bankCreditType
            if type == .mortgage { continue }
            net[code, default: 0] -= abs(balance)
            // Flagged: a credit that could be a mortgage (operator, 2026-12-19, answer A; `Account.bankCreditType`).
            if type == nil { unknownType.append(account) }
        }
        if let values = properties.worth {
            // A currency held only in a property gets its line too, the figures without real estate at 0.
            for code in values.keys {
                gross[code, default: 0] += 0
                net[code, default: 0] += 0
            }
            let withProperties = gross.merging(values, uniquingKeysWith: +)
            grossWithRealEstate = withProperties
            netWithRealEstate = withProperties.reduce(into: [:]) {
                if !unknownDebts.contains($1.key) { $0[$1.key] = $1.value - (debts[$1.key] ?? 0) }
            }
        } else {
            grossWithRealEstate = nil
            netWithRealEstate = nil
        }
        netWorth = sums
        accounts = enabled.count
        self.gross = gross
        netExcludingMortgage = net
        creditsOfUnknownType = unknownType
    }

    /// Production consistency check against `/api/summary`: same account count, same currencies, same totals to
    /// two decimals (the backend rounds its totals to two). A difference is for a debug log, never for the user.
    /// Rounding is half away from zero on the exact decimal sum. The backend rounds a binary double (Python
    /// `round(10.005, 2)` gives 10.0, this gives 10.01), so with more than two decimals in a balance a false mismatch
    /// is possible: it is not proof of a wrong total.
    public func matches(_ summary: Summary) -> Bool {
        accounts == summary.accounts && Self.cents(netWorth) == Self.cents(summary.netWorth)
    }

    /// What to write in a DEBUG log when `matches` is false: counts and currency codes, never an amount. Nil when the
    /// totals match.
    public func mismatchDescription(_ summary: Summary) -> String? {
        guard !matches(summary) else { return nil }
        func codes(_ totals: [String: Decimal]) -> String { totals.keys.sorted().joined(separator: ", ") }
        return "Totals on the device differ from /api/summary: accounts \(accounts) vs \(summary.accounts), "
            + "currencies \(codes(netWorth)) vs \(codes(summary.netWorth))"
    }

    private static func cents(_ totals: [String: Decimal]) -> [String: Decimal] {
        totals.mapValues { value in
            var input = value
            var output = Decimal()
            NSDecimalRound(&output, &input, 2, .plain)
            return output
        }
    }
}
