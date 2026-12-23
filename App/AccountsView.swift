import SwiftUI
import WealthCore

/// Accounts by group (#36): tabs "All" and one per non-empty group, totals per currency, a row per account, the
/// connections in error on top, and a sheet to reorder groups and accounts. The list-and-detail navigation is #35: this
/// screen is pushed from the summary (#76); the caller owns the `NavigationStack`.
struct AccountsView: View {
    let model: AccountsModel
    @State private var tab: AccountsPresentation.Tab
    @State private var isReordering: Bool

    init(model: AccountsModel, tab: AccountsPresentation.Tab = .all, isReordering: Bool = false) {
        self.model = model
        _tab = State(initialValue: tab)
        _isReordering = State(initialValue: isReordering)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                banners
                if let presentation = model.presentation {
                    if presentation.groups.isEmpty {
                        Text("No account yet.")
                            .font(Theme.body)
                            .foregroundStyle(Theme.textSecondary)
                    } else {
                        TabBar(tabs: presentation.tabs, selection: $tab)
                        content(presentation)
                    }
                } else if model.isLoading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                } else if model.error == nil {
                    Text("Pull down to load your accounts.")
                        .font(Theme.body)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle("Accounts")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Reorder", systemImage: "arrow.up.arrow.down") { isReordering = true }
                    .disabled(model.presentation?.groups.isEmpty ?? true)
            }
        }
        .refreshable { await model.refresh() }
        // Every time the screen opens: the accounts the summary totals use may have changed since the last load (#117).
        .task { await model.refresh() }
        .sheet(isPresented: $isReordering) { ReorderSheet(model: model) }
        .onChange(of: model.presentation?.tabs) { _, tabs in
            // A group that emptied or an account that left: never stay on a tab that no longer exists.
            if let tabs, !tabs.contains(tab) { tab = .all }
        }
    }

    @ViewBuilder private var banners: some View {
        ForEach(model.connectionsNeedingAttention) { connection in
            AccountsBanner(
                text: "\(connection.connector ?? "Bank #\(connection.id)") needs your action to sync again.",
                systemImage: "exclamationmark.triangle")
        }
        if model.error != nil {
            // The age moves with the clock, as on the summary.
            TimelineView(.everyMinute) { context in
                AccountsBanner(
                    text: model.bannerText(at: context.date) ?? "",
                    systemImage: "wifi.exclamationmark")
            }
        }
        if !model.orderIsSaved {
            AccountsBanner(
                text: "The new order could not be saved on this iPhone and will be lost when the app closes.",
                systemImage: "externaldrive.badge.exclamationmark")
        }
    }

    @ViewBuilder private func content(_ presentation: AccountsPresentation) -> some View {
        switch tab {
        case .all:
            // The summary's tile, same figures and same order (#140). With no counted account there is no group,
            // and the screen says "No account yet." instead of reaching here.
            if !presentation.worth.isEmpty {
                Card {
                    WorthTile(
                        worth: presentation.worth, unknownCreditNotice: presentation.unknownCreditNotice,
                        source: .accounts)
                }
            }
            ForEach(presentation.groups) { group in
                GroupSection(group: group)
            }
        case .group(let selected):
            if let group = presentation.groups.first(where: { $0.group == selected }) {
                GroupSection(group: group)
            }
        }
    }
}

private struct TabBar: View {
    let tabs: [AccountsPresentation.Tab]
    @Binding var selection: AccountsPresentation.Tab

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tabs, id: \.self) { tab in
                        Button(title(tab)) { selection = tab }
                            .font(Theme.cardTitle)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .foregroundStyle(selection == tab ? Theme.background : Theme.text)
                            .background(selection == tab ? Color.accentColor : Theme.surface, in: .capsule)
                            .accessibilityAddTraits(selection == tab ? .isSelected : [])
                            .id(tab)
                    }
                }
            }
            // The chosen tab is always in view, also when the screen opens on a tab far to the right.
            .onChange(of: selection, initial: true) { _, tab in withAnimation { proxy.scrollTo(tab) } }
        }
    }

    private func title(_ tab: AccountsPresentation.Tab) -> String {
        switch tab {
        case .all: "All"
        case .group(let group): group.title
        }
    }
}

struct GroupSection: View {
    let group: AccountsPresentation.Group

    var body: some View {
        Card {
            Text(group.group.title).font(Theme.cardTitle).foregroundStyle(Theme.textSecondary)
            TotalLines(totals: group.totals)
            ForEach(group.rows) { row in
                Divider()
                // A tap opens the account's transactions (#134); the stack owner registers the destination.
                NavigationLink(value: AccountTransactionsDestination(row)) {
                    AccountRow(row: row)
                        // The whole row is the target, the gap between name and balance included.
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The totals of a group: one amount per currency, on one line, at the size of `Theme.amountSecondary`; one that does
/// not fit steps down, then scales, like the summary.
private struct TotalLines: View {
    let totals: [SummaryPresentation.Total]

    var body: some View {
        ForEach(totals) { total in
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    amount(total, .title3)
                    amount(total, .headline, fitsWidth: false).minimumScaleFactor(0.5)
                }
                if let qualifier = total.qualifier {
                    Text(qualifier).font(Theme.secondary).foregroundStyle(Theme.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func amount(_ total: SummaryPresentation.Total, _ style: Font.TextStyle, fitsWidth: Bool = true)
        -> some View
    {
        Text(total.amountText)
            .font(Theme.amount(style))
            .monospacedDigit()
            .foregroundStyle(total.sign == .negative ? Theme.negative : Theme.text)
            .lineLimit(1)
            .fixedSize(horizontal: fitsWidth, vertical: false)
    }
}

/// Name and bank on the left, balance at the trailing end, on one line at every text size, accessibility sizes
/// included (docs/DECISIONS.md › accounts.row-one-line, #133): the name and the bank truncate at their end, the
/// balance is never cut (it is laid out first and, only if it alone is wider than the row, scales down). VoiceOver
/// reads the full name. A disabled or hidden account is greyed (`accounts.display`). Also the row of a bank's own
/// list (`BankAccountsView`, #123).
struct AccountRow: View {
    let row: AccountsPresentation.Row

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            label
                .frame(maxWidth: .infinity, alignment: .leading)
            balance
                // Laid out before the name, so the name gets what is left and truncates.
                .layoutPriority(1)
        }
        .opacity(row.isGreyed ? 0.5 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityHint(row.isGreyed ? "Hidden or closed account" : "")
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.name)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            if let bank = row.bank {
                Text(bank)
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private var balance: some View {
        Text(row.amountText ?? "No balance")
            .font(Theme.body)
            .monospacedDigit()
            .foregroundStyle(
                row.amountText == nil ? Theme.textSecondary : row.isNegative ? Theme.negative : Theme.text
            )
            .lineLimit(1)
            // Only when the balance alone is wider than the row (huge amount at AX5): smaller, never cut.
            .minimumScaleFactor(0.5)
    }
}

private struct ReorderSheet: View {
    let model: AccountsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let presentation = model.presentation {
                    Section("Groups") {
                        ForEach(presentation.groups) { group in
                            Text(group.group.title)
                        }
                        .onMove { model.moveGroups(fromOffsets: $0, toOffset: $1) }
                    }
                    ForEach(presentation.groups) { group in
                        Section(group.group.title) {
                            ForEach(group.rows) { row in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.name)
                                    if let bank = row.bank {
                                        Text(bank).font(Theme.secondary).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .onMove { model.moveAccounts(in: group.group, fromOffsets: $0, toOffset: $1) }
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Reorder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: .rect(cornerRadius: 20))
    }
}

struct AccountsBanner: View {
    let text: String
    let systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(Theme.body)
            .foregroundStyle(Theme.text)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warning.opacity(0.14), in: .rect(cornerRadius: 14))
            .accessibilityAddTraits(.isStaticText)
    }
}
