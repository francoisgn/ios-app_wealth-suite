import SwiftUI
import WealthCore

/// The type of a credit, on its account screen (#143): the user's choice, over the bank's type, or the bank's again.
/// It applies at once; the lines under the picker say when it still waits for the backend, or why it was refused.
struct CreditTypeCard: View {
    let accountID: Int
    let bankType: CreditType?
    let userData: UserDataModel

    var body: some View {
        let state = userData.creditTypeState(account: accountID)
        VStack(alignment: .leading, spacing: 8) {
            Text("Credit type")
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.textSecondary)
            // A menu with its own label: the label of a menu picker does not wrap, and is cut at the largest text sizes.
            Menu {
                Picker("Credit type", selection: selection) {
                    ForEach(CreditType.allCases, id: \.self) { type in
                        Text(type.title).tag(CreditType?.some(type))
                    }
                    Text(CreditType.bankOption(bankType)).tag(CreditType?.none)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    Text(state.selected?.title ?? CreditType.bankOption(bankType))
                        .font(Theme.body)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(Theme.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .accessibilityLabel("Credit type")
            .accessibilityValue(state.selected?.title ?? CreditType.bankOption(bankType))
            if let refusal = state.refusal {
                note(refusal, systemImage: "exclamationmark.triangle", color: Theme.warning)
            } else if state.isWaiting {
                note("Waiting to sync with your backend.", systemImage: "clock", color: Theme.textSecondary)
                if !userData.queueIsSaved {
                    note(
                        "This change could not be kept on this iPhone: it is lost if the app closes before it syncs.",
                        systemImage: "externaldrive.badge.exclamationmark", color: Theme.warning)
                }
            }
            Text("Mortgages are left out of the net worth excl. mortgage; the other credits are deducted from it.")
                .font(Theme.secondary)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: .rect(cornerRadius: 20))
        .onChange(of: state.refusal) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
    }

    private var selection: Binding<CreditType?> {
        Binding {
            userData.creditTypeState(account: accountID).selected
        } set: {
            userData.setCreditType($0, account: accountID)
        }
    }

    private func note(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(Theme.secondary)
            .foregroundStyle(color)
    }
}

/// Where the unknown-type line of the worth tile leads (#143).
struct UnknownCreditsDestination: Hashable {
    let source: UnknownCreditsSource
}

/// The credits the line is about, each leading to its account screen and its picker. A credit given a type leaves the
/// list, so coming back shows what is left.
struct UnknownCreditsView: View {
    let credits: [AccountsPresentation.Row]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(
                    credits.isEmpty
                        ? "Every credit has a type."
                        : "Your bank does not say what these credits are, so they are deducted from the net worth "
                            + "excl. mortgage. Open one to set its type."
                )
                .font(Theme.body)
                .foregroundStyle(Theme.textSecondary)
                if !credits.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(credits) { row in
                            if row.id != credits.first?.id { Divider() }
                            NavigationLink(value: AccountTransactionsDestination(row)) {
                                AccountRow(row: row)
                                    .frame(minHeight: 44)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface, in: .rect(cornerRadius: 20))
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle("Credits of unknown type")
        .navigationBarTitleDisplayMode(.inline)
    }
}
