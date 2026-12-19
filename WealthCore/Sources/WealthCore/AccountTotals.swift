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
    /// (networth.liabilities: the sign is not trusted) of every liability that is not a mortgage
    /// (`Account.loanType == "mortgage"`).
    public let netExcludingMortgage: [String: Decimal]
    /// A deducted credit that could be a mortgage: a `loan` account with no loan type, or a loan type that is the
    /// generic `loan` or not in the Powens list; the screen says so (Q1 on #132, widened on 2026-12-19).
    public let hasCreditOfUnknownType: Bool

    /// Powens loan types known not to be a mortgage (backend README › Loans and pockets); `loan` is generic, so it
    /// is not in the list.
    static let knownOtherCredits: Set<String> = ["consumercredit", "revolvingcredit"]

    public init(_ rows: [Account]) {
        let enabled = rows.filter { !$0.disabled }
        var sums: [String: Decimal] = [:]
        var gross: [String: Decimal] = [:]
        var net: [String: Decimal] = [:]
        var unknownType = false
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
            if account.loanType == "mortgage" { continue }
            net[code, default: 0] -= abs(balance)
            // Flagged: a credit that could be a mortgage (operator, 2026-12-19, answer A): a `loan` account with no
            // loan type, or any credit whose loan type is the generic `loan` or a value not in the Powens list.
            if let loanType = account.loanType {
                if !Self.knownOtherCredits.contains(loanType) { unknownType = true }
            } else if account.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "loan" {
                unknownType = true
            }
        }
        netWorth = sums
        accounts = enabled.count
        self.gross = gross
        netExcludingMortgage = net
        hasCreditOfUnknownType = unknownType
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
