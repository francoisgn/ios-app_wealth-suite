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
    let accounts: AccountsModel
    @State private var model: BankAccountsModel

    init(connectionID: Int, accounts: AccountsModel, banks: BankConnectionsModel) {
        self.accounts = accounts
        _model = State(initialValue: BankAccountsModel(connectionID: connectionID, accounts: accounts, banks: banks))
    }

    var body: some View {
        let screen = model.content
        let connection = model.connection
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
                                .font(Theme.body)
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
                        .font(Theme.body)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle(connection?.connector ?? "Bank \(model.connectionID)")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        // The screen watches its bank's sync itself: Banks' polling stopped when this screen was pushed (#123).
        .onAppear { model.appear() }
        .onDisappear { model.disappear() }
    }
}
