import Foundation

/// The type of a credit as the user sets it (#143, docs/DECISIONS.md › networth.loan-type-override), over the bank's:
/// the values of the backend's `account.loan_type` (backend README, `POST /api/edits`).
public enum CreditType: String, CaseIterable, Hashable, Sendable {
    case mortgage
    case consumer = "consumercredit"
    case revolving = "revolvingcredit"
    /// A credit that is not a mortgage and none of the two others: deducted, and no longer of unknown type.
    case other

    public var title: String {
        switch self {
        case .mortgage: "Mortgage"
        case .consumer: "Consumer credit"
        case .revolving: "Revolving credit"
        case .other: "Other"
        }
    }

    /// The choice that gives the bank's type back, naming it: "Bank's type (Mortgage)".
    public static func bankOption(_ type: CreditType?) -> String { "Bank's type (\(type?.title ?? "unknown"))" }
}

extension Account {
    /// A liability account (`AccountKind`): the only ones a credit type can be set on.
    var isCredit: Bool { AccountKind(powensType: type) == .liability }

    /// The type the bank gives this credit; nil when it gives none that tells a mortgage from another credit
    /// (docs/DECISIONS.md › networth.excl-mortgage): no loan type on a `loan` account, the generic `loan`, or a value
    /// not in the Powens list. A `consumercredit` or `revolvingcredit` account without a loan type is what it says.
    var bankCreditType: CreditType? {
        guard isCredit else { return nil }
        let name = loanType ?? type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // `other` is the user's word, not one of Powens': from the bank it is an unlisted value.
        return name.flatMap(CreditType.init(rawValue:)).flatMap { $0 == .other ? nil : $0 }
    }
}

/// What the picker of a credit's screen shows.
public struct CreditTypeState: Equatable, Sendable {
    /// The user's type; nil when the bank's applies.
    public let selected: CreditType?
    /// The choice is on this phone and not yet on the backend.
    public let isWaiting: Bool
    /// Why the last choice was not saved, in words; nil when it was.
    public let refusal: String?
}

extension UserDataModel {
    private static func creditKey(_ account: Int) -> UserDataKey {
        UserDataKey(kind: "account", item: .number(Decimal(account)), field: "loan_type")
    }

    /// The types the user set, by account id, queued ones included. A value this version does not know is left out:
    /// the bank's type applies.
    public var creditTypes: [Int: CreditType] {
        var types: [Int: CreditType] = [:]
        for row in rows where row.kind == "account" && row.field == "loan_type" {
            guard let account = row.accountID, case .string(let name) = row.value else { continue }
            types[account] = CreditType(rawValue: name)
        }
        return types
    }

    public func creditTypeState(account: Int) -> CreditTypeState {
        let key = Self.creditKey(account)
        var selected: CreditType?
        if case .string(let name) = value(for: key) { selected = CreditType(rawValue: name) }
        return CreditTypeState(
            selected: selected, isWaiting: isPending(key),
            refusal: rejection(for: key).map {
                "The type was not saved: \(Self.creditRefusal($0.reason)). The previous type is back."
            })
    }

    /// Sets the type of a credit, or gives the bank's back (nil). Nothing is sent when it is already so.
    public func setCreditType(_ type: CreditType?, account: Int) {
        let key = Self.creditKey(account)
        guard value(for: key) != type.map({ .string($0.rawValue) }) else { return }
        if let type { set(.string(type.rawValue), for: key) } else { clear(key) }
    }

    /// The backend's reasons in words (backend README, `POST /api/edits`; `store.py` › `_edit_error`).
    private static func creditRefusal(_ reason: String) -> String {
        switch reason {
        case "not a credit": "the backend does not take this account for a credit"
        case "unknown item": "the backend does not have this account any more"
        case "unknown kind or field", "bad value": "the backend does not know this setting; it may need an update"
        case EditFlushReport.noClearAnswer: "the backend gave no clear answer"
        case "bad made_at": "the date of this iPhone looks wrong"
        default: "the backend refused it (\(reason))"
        }
    }
}

/// Which worth tile the unknown-type line was tapped on: the two can hold different accounts, when only one of them
/// could be refreshed.
public enum UnknownCreditsSource: Hashable, Sendable {
    case summary, accounts

    /// The credits to list, live: one given a type leaves the list.
    @MainActor
    public func credits(summary: SummaryModel, accounts: AccountsModel) -> [AccountsPresentation.Row] {
        switch self {
        case .summary: summary.presentation?.unknownCredits ?? []
        case .accounts: accounts.presentation?.unknownCredits ?? []
        }
    }
}
