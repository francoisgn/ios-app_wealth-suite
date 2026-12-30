import SwiftUI
import WealthCore

/// Which accounts the Spending screen counts (#37): a switch per account, by bank, applied at once. Investment accounts
/// are off until the user says otherwise.
struct SpendingAccountsView: View {
    let model: SpendingModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let choice = model.accountChoice {
                    Section {
                        Text(choice.text).font(Theme.bodyEmphasis).foregroundStyle(Theme.text)
                        if let notice = model.accountsNotice {
                            Label(notice, systemImage: "externaldrive.badge.exclamationmark")
                                .font(Theme.secondary)
                                .foregroundStyle(Theme.warning)
                        }
                        Button("Back to default") { model.resetAccounts() }
                            .disabled(!choice.isChanged)
                    } footer: {
                        Text(
                            "By default, every account is counted but the investment accounts. "
                                + "At least one stays counted. Your choice is kept on this iPhone.")
                    }
                    .listRowBackground(Theme.surface)
                    ForEach(choice.banks) { bank in
                        Section(bank.title) {
                            ForEach(bank.rows) { toggle($0) }
                        }
                        .listRowBackground(Theme.surface)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Accounts counted")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(.accentColor)
    }

    private func toggle(_ row: SpendingAccounts.Row) -> some View {
        Toggle(isOn: Binding(get: { row.isCounted }, set: { model.setAccount(row.id, counted: $0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(Theme.body).foregroundStyle(Theme.text)
                Text(row.detail).font(Theme.secondary).foregroundStyle(Theme.textSecondary)
            }
        }
        .disabled(row.isLocked)
    }
}

/// The starter categories (#9), added by this button only; what it adds is written above it.
struct StarterCategoriesButton: View {
    let model: SpendingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Starter categories: \(StarterCategories.all.map(\.label).joined(separator: ", ")).")
                .font(Theme.secondary)
                .foregroundStyle(Theme.textSecondary)
            Button("Add the \(StarterCategories.all.count) starter categories") {
                model.addStarterCategories()
                AccessibilityNotification.Announcement("Starter categories added").post()
            }
            .buttonStyle(.bordered)
        }
    }
}
