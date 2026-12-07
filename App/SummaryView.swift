import SwiftUI
import WealthCore

/// Net worth per currency, accounts, data age and the connections that need the user (#7).
/// One column in compact width (iPhone, iPhone Duo closed), two in regular width (iPhone Duo open).
struct SummaryView: View {
    let model: SummaryModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    banners
                    content
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.background)
            .navigationTitle("Wealth Manager SH")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.refreshBanks() }
                    } label: {
                        Label("Refresh banks", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(model.isSyncing)
                }
            }
            .refreshable { await model.refresh() }
            .task { if model.presentation == nil { await model.refresh() } }
        }
        .tint(.accentColor)
    }

    @ViewBuilder private var banners: some View {
        if let error = model.error {
            Banner(text: error.userMessage, systemImage: "exclamationmark.triangle", color: Theme.warning)
        }
        if let message = model.syncMessage {
            Banner(text: message, systemImage: "arrow.triangle.2.circlepath", color: .accentColor)
        }
    }

    @ViewBuilder private var content: some View {
        if let presentation = model.presentation {
            if presentation.isWaitingFirstSync {
                EmptyState(
                    title: "Waiting for the first sync",
                    text: "Your backend has not received any bank data yet. It arrives by webhook after the first "
                        + "Powens sync, usually within minutes of connecting a bank.")
            } else if sizeClass == .regular {
                HStack(alignment: .top, spacing: 20) {
                    TotalsCard(presentation: presentation, age: model.dataAge)
                    AttentionCard(connections: presentation.attention)
                }
            } else {
                TotalsCard(presentation: presentation, age: model.dataAge)
                AttentionCard(connections: presentation.attention)
            }
        } else if model.isLoading {
            ProgressView().frame(maxWidth: .infinity, minHeight: 200)
        } else if model.error != nil {
            EmptyState(title: "No data yet", text: "Pull down to try again.")
        }
    }
}

private struct TotalsCard: View {
    let presentation: SummaryPresentation
    let age: DataAge?

    var body: some View {
        Card {
            Text("Net worth")
                .font(.headline)
                .foregroundStyle(Theme.textSecondary)
            ForEach(presentation.totals) { total in
                Text(total.text)
                    .font(Theme.title(total.isKnownCurrency ? .largeTitle : .title2))
                    .monospacedDigit()
                    .foregroundStyle(total.sign == .negative ? Theme.negative : Theme.text)
                    .minimumScaleFactor(0.6)
                    .lineLimit(2)
                    .accessibilityLabel(
                        total.isKnownCurrency ? total.text : "\(total.text), currency not given by the bank")
            }
            Text(presentation.accounts == 1 ? "1 account" : "\(presentation.accounts) accounts")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            if let age {
                Label(age.text, systemImage: age.isStale ? "clock.badge.exclamationmark" : "clock")
                    .font(.footnote)
                    .foregroundStyle(age.isStale ? Theme.warning : Theme.textSecondary)
            }
        }
    }
}

private struct AttentionCard: View {
    let connections: [Connection]

    var body: some View {
        Card {
            Text("Bank connections")
                .font(.headline)
                .foregroundStyle(Theme.textSecondary)
            if connections.isEmpty {
                Label("All connections are up to date.", systemImage: "checkmark.circle")
                    .foregroundStyle(Theme.positive)
            } else {
                ForEach(connections) { connection in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(connection.connector ?? "Bank #\(connection.id)", systemImage: "exclamationmark.circle")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.warning)
                        Text(connection.state ?? connection.error ?? "")
                            .font(.footnote.monospaced())
                            .foregroundStyle(Theme.textSecondary)
                        Text("Needs your action to sync again. Repair from the app is coming.")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                }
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

private struct Banner: View {
    let text: String
    let systemImage: String
    let color: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.callout)
            .foregroundStyle(Theme.text)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.14), in: .rect(cornerRadius: 14))
            .accessibilityAddTraits(.isStaticText)
    }
}

private struct EmptyState: View {
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 16) {
            CerneMark().frame(width: 120, height: 120)
            Text(title).font(Theme.title(.title2)).foregroundStyle(Theme.text)
            Text(text).font(.callout).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}
