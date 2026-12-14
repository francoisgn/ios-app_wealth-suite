import SwiftUI
import WealthCore

/// Where a Banks row leads: the accounts of the connection with this id. Value-based, like `SummaryView.Destination`.
struct BankAccountsDestination: Hashable {
    let connectionID: Int
}

/// The accounts of one bank (#123), opened by a tap on its row in Banks. Same groups, order, rows and greying as the
/// Accounts screen: `AccountsModel.bankAccounts` filters the accounts it already holds by `id_connection`, and the
/// group cards and rows are the ones of `AccountsView`. The caller owns the `NavigationStack` (Banks is pushed by the
/// summary, #47).
struct BankAccountsView: View {
    let connectionID: Int
    let accounts: AccountsModel
    let banks: BankConnectionsModel

    private var connection: Connection? { banks.connections.first { $0.id == connectionID } }

    var body: some View {
        let screen = accounts.bankAccounts(connectionID: connectionID, syncStatus: connection?.syncStatus)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // A failed reload keeps the last accounts below and says why, with the age of the list.
                if accounts.error != nil {
                    TimelineView(.everyMinute) { context in
                        AccountsBanner(
                            text: accounts.bannerText(at: context.date) ?? "", systemImage: "wifi.exclamationmark")
                    }
                }
                if let presentation = screen.presentation {
                    if let emptyText = screen.emptyText {
                        HStack(spacing: 12) {
                            Text(emptyText)
                                .font(.callout)
                                .foregroundStyle(Theme.textSecondary)
                            if connection?.syncStatus != nil {
                                ProgressView().accessibilityHidden(true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        ForEach(presentation.groups) { group in
                            GroupSection(group: group)
                        }
                    }
                } else if accounts.isLoading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                } else if accounts.error == nil {
                    Text("Pull down to load the accounts of this bank.")
                        .font(.callout)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle(connection?.connector ?? "Bank \(connectionID)")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await banks.load()
            await accounts.refresh()
        }
        // Every time the screen opens, as on Accounts: the list may have changed since the last load.
        .task { await accounts.refresh() }
    }
}
