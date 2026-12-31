import SwiftUI
import WealthCore

/// Net worth per currency, accounts, data age and the connections that need the user (#7).
/// One column in every posture, iPhone Duo open included: there the app's list + detail navigation (#35) holds
/// this screen as the detail.
struct SummaryView: View {
    let model: SummaryModel
    /// Opens the settings sheet (address, certificate) from the toolbar.
    let setup: SetupModel
    /// Pushed by the "Banks" entry and by a connection that needs attention (#47).
    let banks: BankConnectionsModel
    /// Pushed by the "Accounts" entry (#76).
    let accounts: AccountsModel
    /// The phone's copy of the transactions, for the account screens (#134).
    let transactions: TransactionsModel
    /// The user's own data: credit types and the edits not saved yet (#111, #143).
    let userData: UserDataModel
    /// Pushed by the "Investments" entry (#32).
    let investments: InvestmentsModel
    /// Pushed by the "Net worth history" entry (#16), hidden while `isOffered` is false.
    let history: NetWorthHistoryModel
    /// Pushed by the "Spending" entry (#38), hidden while `isOffered` is false.
    let spending: SpendingModel
    /// Pushed by the "Real estate" entry (#144).
    let realEstate: RealEstateModel
    /// Where the summary leads. Value-based links, so a model rebuilt on a setup change (new backend) is the one shown.
    enum Destination: Hashable {
        case accounts
        case banks
        case spending
        case investments
        case realEstate
        case history
    }
    #if DEBUG
        /// `-openSettings` launch argument: opens the settings sheet at once, for simulator screenshots.
        @State private var showingSettings = ProcessInfo.processInfo.arguments.contains("-openSettings")
    #else
        @State private var showingSettings = false
    #endif
    /// The model this view last started, so it can be stopped when the model is replaced.
    @State private var shown: SummaryModel?
    @Environment(\.scenePhase) private var scenePhase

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
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        setup.dismissNotice()
                        showingSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.refreshBanks() }
                    } label: {
                        Label("Refresh banks", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(model.isSyncing)
                }
            }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .accounts: AccountsView(model: accounts)
                case .banks: BankConnectionsView(model: banks)
                case .spending: SpendingView(model: spending, openSettings: openSettings)
                case .investments: InvestmentsView(model: investments)
                case .realEstate: RealEstateView(model: realEstate)
                case .history: NetWorthHistoryView(model: history)
                }
            }
            // A tap on a property (#144).
            .navigationDestination(for: PropertyDestination.self) { destination in
                PropertyDetailView(id: destination.id, model: realEstate)
            }
            // A tap on a bank in Banks (#123).
            .navigationDestination(for: BankAccountsDestination.self) { destination in
                BankAccountsView(connectionID: destination.connectionID, accounts: accounts, banks: banks)
            }
            // A tap on an account, in Accounts or in a bank's accounts (#134).
            .navigationDestination(for: AccountTransactionsDestination.self) { destination in
                AccountTransactionsView(destination: destination, transactions: transactions, userData: userData)
            }
            // The unknown-type line of the worth tile, here and on the All tab (#143).
            .navigationDestination(for: UnknownCreditsDestination.self) { destination in
                UnknownCreditsView(credits: destination.source.credits(summary: model, accounts: accounts))
            }
            .sheet(isPresented: $showingSettings) { SettingsView(model: setup) }
            // The transactions come with it: the session pulls them after every summary refresh (#134).
            .refreshable { await model.refreshAndWatch() }
            // The model owns the lifecycle (#109): `appear()` loads and watches the syncing connections, also on the
            // way back from Banks; `disappear()` stops all of it. Banks polls on its own while it is open.
            // `onChange`: the model is replaced when the address or the certificate changes, and the new one must load.
            // The old one is stopped first (`shown` remembers it: `onChange` only gives the new identifier).
            .onAppear {
                shown = model
                model.appear()
            }
            .onDisappear {
                model.disappear()
                shown?.disappear()
            }
            .onChange(of: ObjectIdentifier(model)) {
                shown?.disappear()
                shown = model
                model.appear()
            }
            .onChange(of: scenePhase) { _, phase in
                // Back from the background: fresh data and a fresh age.
                if phase == .active, model.presentation != nil, !model.isLoading {
                    Task { await model.refreshAndWatch() }
                }
            }
            .onChange(of: model.banner) { _, text in
                if let text { AccessibilityNotification.Announcement(text).post() }
            }
        }
        .tint(.accentColor)
    }

    /// The backend answered that the certificate is missing or refused: the fix is in the settings.
    private var certificateProblem: Bool {
        switch model.error {
        case .certificateRefused?, .certificateRequired?: true
        default: false
        }
    }

    private var bannerAction: (title: LocalizedStringKey, run: () -> Void)? {
        guard certificateProblem else { return nil }
        return (title: LocalizedStringKey("Open Settings"), run: openSettings)
    }

    private func openSettings() {
        setup.dismissNotice()
        showingSettings = true
    }

    @ViewBuilder private var banners: some View {
        if let text = model.banner {
            Banner(
                text: text, systemImage: "exclamationmark.triangle", color: Theme.warning,
                action: bannerAction)
        }
        HeldEditsBanner(userData: userData)
        if let text = userData.refusalNotice {
            Banner(text: text, systemImage: "exclamationmark.triangle", color: Theme.warning) {
                userData.dismissRejections()
            }
        }
        // The summary's own banner already says it when nothing can be reached.
        if model.banner == nil, let text = userData.banner {
            Banner(text: text, systemImage: "exclamationmark.triangle", color: Theme.warning)
        }
        if let notice = setup.notice, notice.kind != .error {
            // "Certificate installed: …" stays visible after the first-launch screen gave way to the summary.
            Banner(
                text: notice.text, systemImage: notice.kind == .warning ? "exclamationmark.triangle" : "checkmark.seal",
                color: notice.kind == .warning ? Theme.warning : Theme.positive
            ) {
                setup.dismissNotice()
            }
        }
        if let message = model.addNotice {
            // The pending add ended without the bank listed (#125): the same words as on Banks; pull down refreshes.
            Banner(text: message, systemImage: "clock.badge.exclamationmark", color: Theme.warning) {
                model.dismissAddNotice()
            }
        }
        if let message = model.syncMessage {
            Banner(text: message, systemImage: "arrow.triangle.2.circlepath", color: .accentColor) {
                model.dismissSyncMessage()
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let presentation = model.presentation {
            if presentation.isWaitingFirstSync {
                EmptyState(
                    title: "Waiting for the first sync",
                    text: "Your backend has not received any bank data yet. It arrives by webhook after the first "
                        + "Powens sync, usually within minutes of connecting a bank.")
            } else {
                TotalsCard(presentation: presentation, model: model)
                BrowseCard(showsSpending: spending.isOffered, showsHistory: history.isOffered)
                AttentionCard(presentation: presentation, pending: model.pending)
            }
        } else if model.isLoading {
            ProgressView().frame(maxWidth: .infinity, minHeight: 200)
        } else {
            // Never a blank screen: no data yet, whether the first load failed or was cancelled.
            EmptyState(title: "No data yet", text: "Pull down to load your summary.")
        }
    }
}

private struct TotalsCard: View {
    let presentation: SummaryPresentation
    let model: SummaryModel

    var body: some View {
        Card {
            if presentation.canSwapWorth {
                WorthTile(
                    worth: presentation.worth, unknownCreditNotice: presentation.unknownCreditNotice, source: .summary)
            } else {
                // Summary only (accounts unavailable): the backend's total, nothing to swap.
                Text("Net worth")
                    .font(Theme.cardTitle)
                    .foregroundStyle(Theme.textSecondary)
                if presentation.totals.isEmpty {
                    Text("No account yet.")
                        .font(Theme.body)
                        .foregroundStyle(Theme.textSecondary)
                }
                ForEach(presentation.totals) { total in
                    AmountRow(total: total)
                }
            }
            if let notice = presentation.totalsNotice {
                // summary.accounts-fallback: the totals are the backend's and were not checked on the phone.
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.warning)
            }
            // Redrawn every minute, so the age moves while the screen stays open.
            TimelineView(.everyMinute) { context in
                // The totals come from accounts older than the summary (the last refresh could not fetch them).
                if let notice = model.accountsNotice(at: context.date) {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.warning)
                }
                if let age = model.dataAge(at: context.date) {
                    Label(age.text, systemImage: age.isStale ? "clock.badge.exclamationmark" : "clock")
                        .font(Theme.secondary)
                        .foregroundStyle(age.isStale ? Theme.warning : Theme.textSecondary)
                }
            }
        }
    }
}

/// The worth figures, one large and the others smaller, all visible; a tap makes the next one large (#132, #168): gross
/// and net, without and with real estate once a property is entered. Shown by the summary and the All tab of the
/// accounts (#140): one stored choice, read live by both through `@AppStorage`, so a tap on one screen is already there
/// on the other, and kept after a relaunch.
struct WorthTile: View {
    let worth: [SummaryPresentation.Worth]
    let unknownCreditNotice: String?
    /// The screen the tile is on: the line opens the credits of its accounts.
    let source: UnknownCreditsSource
    @AppStorage(WorthTilePreference.key) private var storedFigure = ""
    /// The choice of the version with two figures, read only.
    @AppStorage(WorthTilePreference.legacyKey) private var legacyNetFirst = false

    private var content: WorthTileContent? {
        WorthTileContent(
            worth: worth, chosen: WorthTilePreference.figure(stored: storedFigure, legacyNetFirst: legacyNetFirst))
    }

    var body: some View {
        if let content {
            Button {
                withAnimation(.snappy) { storedFigure = content.next.rawValue }
            } label: {
                figures(content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(content.accessibilityLabel)
            .accessibilityHint("Shows the next figure large")
        }
        if let notice = unknownCreditNotice {
            // Its own target, outside the button of the figures: it opens the list of those credits (#143).
            NavigationLink(value: UnknownCreditsDestination(source: source)) {
                HStack(spacing: 8) {
                    Label(notice, systemImage: "questionmark.circle")
                        .font(Theme.secondary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(Theme.secondaryEmphasis)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Theme.textSecondary)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Lists these credits, to set their type")
        }
    }

    /// The large label and its figures first, then the others, smaller, always in the same order; one line per
    /// currency.
    private func figures(_ content: WorthTileContent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(content.large.label)
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.textSecondary)
            ForEach(content.large.totals) { total in
                AmountRow(total: total)
            }
            ForEach(content.others) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.label)
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.textSecondary)
                    ForEach(item.totals) { total in
                        Text(total.text)
                            .font(Theme.amountSecondary)
                            .monospacedDigit()
                            .foregroundStyle(total.sign == .negative ? Theme.negative : Theme.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                }
            }
        }
    }
}

/// One currency total. The amount is never broken: it stays on one line and steps down through smaller text styles
/// until it fits the width (`ViewThatFits`), the last step scaling with a floor. The unknown-currency qualifier sits
/// on its own line, so any wrapping happens between rows and qualifier, never inside a number. Apple, "Typography >
/// Supporting Dynamic Type": https://developer.apple.com/design/human-interface-guidelines/typography
/// `ViewThatFits`: https://developer.apple.com/documentation/swiftui/viewthatfits
private struct AmountRow: View {
    let total: SummaryPresentation.Total

    private var styles: [Font.TextStyle] {
        total.isKnownCurrency ? [.largeTitle, .title, .title2, .title3] : [.title2, .title3, .headline, .callout]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                amount(styles[0])
                amount(styles[1])
                amount(styles[2])
                // Last resort: the smallest style, scaled down (floor 0.5) instead of broken or cut.
                amount(styles[3], fitsWidth: false).minimumScaleFactor(0.5)
            }
            if let qualifier = total.qualifier {
                Text(qualifier)
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// `fitsWidth: true` reports the natural width so `ViewThatFits` can reject a style that is too wide.
    private func amount(_ style: Font.TextStyle, fitsWidth: Bool = true) -> some View {
        Text(total.amountText)
            .font(Theme.amount(style))
            .monospacedDigit()
            .foregroundStyle(total.sign == .negative ? Theme.negative : Theme.text)
            .lineLimit(1)
            .fixedSize(horizontal: fitsWidth, vertical: false)
    }
}

private struct AttentionCard: View {
    let presentation: SummaryPresentation
    let pending: PendingBankAdd
    private var problems: [ConnectionProblem] { presentation.problems }

    /// `clock` promises a retry: only `.retry` gets it; `.other` (not supported, unknown) has none to promise.
    private func icon(for kind: ConnectionStatus.Kind) -> String {
        switch kind {
        case .userAction: "exclamationmark.circle"
        case .retry: "clock"
        case .other: "questionmark.circle"
        }
    }

    var body: some View {
        Card {
            Text("Accounts and connections")
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.textSecondary)
            Text(presentation.accounts == 1 ? "1 account" : "\(presentation.accounts) accounts")
                .font(Theme.secondary)
                .foregroundStyle(Theme.text)
            // A bank just added that the backend does not list yet (#109), shared with the Banks screen.
            if pending.entry != nil {
                HStack(spacing: 8) {
                    ProgressView()
                        .accessibilityHidden(true)
                    Text("Adding your bank…")
                        .font(Theme.bodyEmphasis)
                        .foregroundStyle(Theme.text)
                }
                .accessibilityElement(children: .combine)
            }
            // Connections the backend is syncing now (#109): a loading animation and the same words as on Banks.
            ForEach(presentation.syncing) { item in
                HStack(spacing: 8) {
                    ProgressView()
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(Theme.bodyEmphasis)
                            .foregroundStyle(Theme.text)
                        Text(item.status.text)
                            .font(Theme.secondary)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if problems.isEmpty {
                if presentation.syncing.isEmpty && pending.entry == nil {
                    Label("All connections are up to date.", systemImage: "checkmark.circle")
                        .foregroundStyle(Theme.positive)
                }
            } else {
                ForEach(problems) { problem in
                    let needsUser = problem.status.kind == .userAction
                    VStack(alignment: .leading, spacing: 4) {
                        Label(problem.name, systemImage: icon(for: problem.status.kind))
                            .font(Theme.bodyEmphasis)
                            .foregroundStyle(needsUser ? Theme.warning : Theme.textSecondary)
                        // Words only: the raw Powens code stays in the VoiceOver hint (#84).
                        Text(problem.status.text)
                            .font(Theme.secondary)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(problem.status.accessibilityHint)
                }
                // The Repair button is on the Banks screen: this leads straight to it. "Repair" only when the
                // user can act (#84); a bank-side outage just opens Banks.
                NavigationLink(value: SummaryView.Destination.banks) {
                    Label(
                        problems.contains { $0.status.kind == .userAction } ? "Open Banks to repair" : "Open Banks",
                        systemImage: "wrench.and.screwdriver"
                    )
                    .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

/// The screens the summary opens. Rows keep a 44 pt target and wrap at large Dynamic Type sizes.
private struct BrowseCard: View {
    /// False on a backend without the user data (#38).
    let showsSpending: Bool
    /// False on a backend without the balance history endpoint (#16).
    let showsHistory: Bool
    /// One width for every icon, so the titles start at the same x; follows Dynamic Type like the text beside it.
    @ScaledMetric(relativeTo: .body) private var iconWidth = 24.0

    var body: some View {
        Card {
            link("Accounts", systemImage: "list.bullet.rectangle", .accounts)
            Divider()
            link("Banks", systemImage: "building.columns", .banks)
            Divider()
            if showsSpending {
                link("Spending", systemImage: "creditcard", .spending)
                Divider()
            }
            link("Investments", systemImage: "chart.pie", .investments)
            Divider()
            link("Real estate", systemImage: "house", .realEstate)
            if showsHistory {
                Divider()
                link("Net worth history", systemImage: "chart.line.uptrend.xyaxis", .history)
            }
        }
    }

    private func link(_ title: LocalizedStringKey, systemImage: String, _ destination: SummaryView.Destination)
        -> some View
    {
        NavigationLink(value: destination) {
            HStack {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: systemImage).frame(width: iconWidth)
                }
                .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(Theme.secondaryEmphasis)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
    var dismiss: (() -> Void)?
    var action: (title: LocalizedStringKey, run: () -> Void)?

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Label(text, systemImage: systemImage)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                if let action {
                    Button(action.title, action: action.run).buttonStyle(.bordered)
                }
            }
            Spacer(minLength: 8)
            if let dismiss {
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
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
            Text(title).font(Theme.screenTitle).foregroundStyle(Theme.text)
            Text(text).font(Theme.body).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}
