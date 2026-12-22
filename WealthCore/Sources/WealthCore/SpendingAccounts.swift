import Foundation

/// The accounts the Spending screen counts, as its settings list them (#37): by bank, with a switch each.
public struct SpendingAccounts: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: Int
        public let name: String
        /// Its envelope, which decides the default: "PEA".
        public let detail: String
        public let isCounted: Bool
        /// The last account counted: it cannot be switched off.
        public let isLocked: Bool
    }

    public struct Bank: Equatable, Sendable, Identifiable {
        /// The connection's id; -1 for the accounts sent without one.
        public let id: Int
        public let title: String
        public let rows: [Row]
    }

    public let banks: [Bank]
    /// "5 of 8 accounts counted, 3 left out".
    public let text: String
    /// Whether an account differs from the default: "Back to default" does something.
    public let isChanged: Bool

    init(accounts: [Account], scope: AnalysisScope, envelope: (Account) -> Envelope) {
        let counted = scope.accountIDs(among: accounts, category: envelope)
        banks = AnalysisScope.banks(accounts).map { bank in
            Bank(
                id: bank.idConnection ?? -1, title: bank.connector ?? "Other accounts",
                rows: bank.accounts.map { account in
                    Row(
                        id: account.id, name: AccountsPresentation.name(account), detail: envelope(account).title,
                        isCounted: counted.contains(account.id), isLocked: counted == [account.id])
                })
        }
        let all = accounts.filter { !$0.disabled }.count
        let left = all - counted.count
        let base = "\(counted.count) of \(all) \(all == 1 ? "account" : "accounts") counted"
        text = left == 0 ? base : "\(base), \(left) left out"
        isChanged = scope.accounts != .withoutInvestments()
    }
}
