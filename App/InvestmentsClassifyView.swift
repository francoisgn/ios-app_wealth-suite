import SwiftUI
import WealthCore

/// Menu that sets the asset class of a line: "Automatic" (the default from the Powens data) or one of the classes.
struct AssetClassMenu: View {
    let model: InvestmentsModel
    let line: PortfolioLine

    var body: some View {
        Menu {
            Picker("Asset class", selection: selection) {
                Text("Automatic (\(line.defaultAssetClass.title))").tag(AssetClass?.none)
                ForEach(AssetClass.allCases, id: \.self) { assetClass in
                    Text(assetClass.title).tag(AssetClass?.some(assetClass))
                }
            }
        } label: {
            ClassificationChip(
                title: line.assetClass.title, color: InvestmentsPalette.color(line.assetClass),
                needsAction: line.assetClass == .toClassify)
        }
        .accessibilityLabel("Asset class of \(line.label)")
        .accessibilityValue(line.assetClass.title)
    }

    private var selection: Binding<AssetClass?> {
        Binding(
            get: { line.isOverridden ? line.assetClass : nil },
            set: { model.setAssetClass($0, for: line) })
    }
}

/// Menu that sets the envelope of an account: "Automatic" (from the Powens account type) or one of the envelopes.
struct EnvelopeMenu: View {
    let model: InvestmentsModel
    let account: AccountHoldings

    var body: some View {
        Menu {
            Picker("Envelope", selection: selection) {
                Text("Automatic (\(account.defaultEnvelope.title))").tag(Envelope?.none)
                ForEach(Envelope.allCases, id: \.self) { envelope in
                    Text(envelope.title).tag(Envelope?.some(envelope))
                }
            }
        } label: {
            ClassificationChip(
                title: account.envelope.title, color: InvestmentsPalette.color(account.envelope),
                needsAction: account.envelope == .toClassify)
        }
        .accessibilityLabel("Envelope of \(account.name)")
        .accessibilityValue(account.envelope.title)
    }

    private var selection: Binding<Envelope?> {
        Binding(
            get: { account.isEnvelopeOverridden ? account.envelope : nil },
            set: { model.setEnvelope($0, for: account) })
    }
}

/// The current choice, as a small capsule: a colour dot (a question mark when the choice is still to make), the
/// name, and a chevron that says it opens a menu. The text keeps the text colour; the dot carries the identity.
struct ClassificationChip: View {
    let title: String
    let color: Color
    let needsAction: Bool

    var body: some View {
        HStack(spacing: 6) {
            if needsAction {
                Image(systemName: "questionmark.circle.fill").foregroundStyle(Theme.warning)
            } else {
                Circle().fill(color).frame(width: 9, height: 9)
            }
            Text(title).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(Theme.textSecondary)
        }
        .font(needsAction ? Theme.secondaryEmphasis : Theme.secondary)
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.background, in: Capsule())
        .overlay(Capsule().strokeBorder(needsAction ? Theme.warning : Theme.textSecondary.opacity(0.3)))
        // The capsule is small; the touch target is 44 points high.
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// The classification editor: every account with its envelope, every line with its asset class. Opened from the
/// "to classify" card it starts on what is left to classify; the toggle shows everything, current accounts and
/// debts included, so that any default can be corrected.
struct InvestmentsClassifyView: View {
    let model: InvestmentsModel
    @State var onlyToClassify: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let text = model.banner {
                    Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                }
                Toggle("Only what is left to classify", isOn: $onlyToClassify)
                if let portfolio = model.portfolio {
                    let accounts = onlyToClassify ? portfolio.accountsToClassify : portfolio.accounts
                    let lines =
                        onlyToClassify
                        ? portfolio.linesToClassify : portfolio.envelopes.flatMap(\.accounts).flatMap(\.lines)
                    if accounts.isEmpty && lines.isEmpty {
                        Label("Everything is classified.", systemImage: "checkmark.circle")
                            .foregroundStyle(Theme.positive)
                    }
                    if !accounts.isEmpty {
                        Section {
                            ForEach(accounts) { account in
                                row(title: account.name, detail: account.connector) {
                                    // The unknown account has no envelope to set.
                                    if account.accountID != nil { EnvelopeMenu(model: model, account: account) }
                                }
                            }
                        } header: {
                            Text("Envelope of each account")
                        }
                    }
                    if !lines.isEmpty {
                        Section {
                            ForEach(lines) { line in
                                // The code when it adds something to the label, else where the line sits.
                                let code = line.code == line.label ? nil : line.code
                                row(title: line.label, detail: code ?? line.envelope.title) {
                                    AssetClassMenu(model: model, line: line)
                                }
                            }
                        } header: {
                            Text("Asset class of each line")
                        } footer: {
                            Text(
                                "Your choices stay on this iPhone. \"Automatic\" goes back to what the bank data says.")
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Classify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.accentColor)
    }

    private func row(title: String, detail: String?, @ViewBuilder menu: () -> some View) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                rowText(title: title, detail: detail)
                Spacer(minLength: 8)
                menu()
            }
            // Large text sizes: the menu goes under the name.
            VStack(alignment: .leading, spacing: 8) {
                rowText(title: title, detail: detail)
                menu()
            }
        }
        .listRowBackground(Theme.surface)
    }

    private func rowText(title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(Theme.text)
            if let detail {
                Text(detail).font(Theme.secondary).foregroundStyle(Theme.textSecondary)
            }
        }
    }
}
