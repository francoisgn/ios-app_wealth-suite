import SwiftUI
import WealthCore

/// Where an account row leads (#134): that account's transactions. It carries what the header shows, as the row had
/// it, so the screen opens at once even before the transactions load. Value-based, like `BankAccountsDestination`.
struct AccountTransactionsDestination: Hashable {
    let accountID: Int
    let name: String
    let bank: String?
    let amountText: String?
    let currency: String
    let isNegative: Bool
    /// A disabled or hidden account (`accounts.display`): its header is greyed, as its row was.
    let isGreyed: Bool
    /// A credit: the screen has the type picker (#143), which names the bank's type.
    let isCredit: Bool
    let bankCreditType: CreditType?

    init(_ row: AccountsPresentation.Row) {
        accountID = row.id
        name = row.name
        bank = row.bank
        amountText = row.amountText
        currency = row.currency
        isNegative = row.isNegative
        isGreyed = row.isGreyed
        isCredit = row.isCredit
        bankCreditType = row.bankCreditType
    }
}

/// The transactions of one account (#134), from the phone's copy (`TransactionsModel`): shown at once, then pulled
/// from the backend on appear and on pull to refresh (the session also pulls it with every summary refresh). When the backend cannot be reached the kept transactions stay,
/// with a banner and the time of the last update. The caller owns the `NavigationStack`.
struct AccountTransactionsView: View {
    let destination: AccountTransactionsDestination
    let transactions: TransactionsModel
    /// The type the user sets on a credit (#143).
    let userData: UserDataModel
    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = transactions.presentation(
            account: destination.accountID, currency: destination.currency, locale: locale)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header
                if destination.isCredit {
                    CreditTypeCard(
                        accountID: destination.accountID, bankType: destination.bankCreditType, userData: userData)
                }
                TimelineView(.everyMinute) { context in
                    VStack(alignment: .leading, spacing: 8) {
                        if let banner = transactions.banner {
                            AccountsBanner(text: banner, systemImage: "wifi.exclamationmark")
                        }
                        if let synced = transactions.lastSyncedAt {
                            Label(DataAge(from: synced, to: context.date).text, systemImage: "clock")
                                .font(Theme.secondary)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                if let empty = presentation.emptyText {
                    if !transactions.hasSynced && transactions.lastSyncedAt == nil && transactions.error != nil {
                        // Never synced and the backend failed: the banner says it all, no "nothing in 13 months".
                        EmptyView()
                    } else if transactions.isLoading && !transactions.hasSynced {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        Text(empty)
                            .font(Theme.body)
                            .foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    ForEach(presentation.days) { day in
                        DaySection(day: day)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle(destination.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await transactions.refresh()
            // Pull to refresh also retries a type that waits to sync.
            if destination.isCredit { await userData.sync() }
        }
        .task { await transactions.refresh() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let bank = destination.bank {
                Text(bank)
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Text(destination.amountText ?? "No balance")
                .font(Theme.amount())
                .monospacedDigit()
                .foregroundStyle(
                    destination.amountText == nil
                        ? Theme.textSecondary : destination.isNegative ? Theme.negative : Theme.text
                )
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if destination.isGreyed {
                Text("Hidden or closed account")
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .opacity(destination.isGreyed ? 0.5 : 1)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }
}

/// One day: its date, then its transactions.
private struct DaySection: View {
    let day: AccountTransactionsPresentation.Day

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(day.title)
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(day.rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider() }
                TransactionRow(row: row)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: .rect(cornerRadius: 20))
    }
}

/// Wording on the left (one line, truncated, as the account rows of #133), amount whole at the trailing end; a
/// pending transaction says so under its wording.
private struct TransactionRow: View {
    let row: AccountTransactionsPresentation.Row

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.wording)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if row.isPending {
                    Text("Pending")
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.warning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.amountText)
                .monospacedDigit()
                .foregroundStyle(!row.hasAmount ? Theme.textSecondary : row.isNegative ? Theme.negative : Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .layoutPriority(1)
        }
        .accessibilityElement(children: .combine)
    }
}
