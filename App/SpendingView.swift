import Charts
import SwiftUI
import WealthCore

/// What a row of the Spending screen opens. Value-based, like `AccountTransactionsDestination`.
struct SpendingDestination: Hashable {
    let row: SpendingRowID
    let side: SpendingSide
}

/// Where the money went, by category (#38): spending or income over a period, as a donut or as monthly bars, and the
/// list that is also the chart's legend. A row opens its transactions, where each can be recategorised (#9). The
/// caller owns the `NavigationStack`.
struct SpendingView: View {
    @Bindable var model: SpendingModel
    /// Opens the app's settings, offered when the certificate is missing or refused; nil offers nothing.
    let openSettings: (() -> Void)?
    @State private var chart: SpendingChartStyle
    @State private var isCreating = false
    @State private var isChoosingAccounts = false

    /// - Parameter chart: the chart shown first; the donut, except in the fixtures.
    init(model: SpendingModel, chart: SpendingChartStyle = .donut, openSettings: (() -> Void)? = nil) {
        self.model = model
        self.openSettings = openSettings
        _chart = State(initialValue: chart)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SpendingNotices(model: model, openSettings: openSettings)
                Picker("Spending or income", selection: $model.side) {
                    ForEach(SpendingSide.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                SpendingPeriodPicker(period: $model.period)
                if let choice = model.accountChoice { accountsButton(choice.text) }
                content
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle("Spending")
        .navigationDestination(for: SpendingDestination.self) { destination in
            SpendingDetailView(destination: destination, model: model, openSettings: openSettings)
        }
        .refreshable { await model.refresh() }
        // The model is replaced with the session when the address or the certificate changes in the settings.
        .task(id: ObjectIdentifier(model)) { await model.refresh() }
        .sheet(isPresented: $isChoosingAccounts) { SpendingAccountsView(model: model) }
        .sheet(isPresented: $isCreating) {
            NavigationStack {
                NewCategoryView(model: model, transaction: nil, kind: .spending) { isCreating = false }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { isCreating = false } }
                    }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, minHeight: 200)
        case .unavailable(let text):
            SpendingEmptyState(title: "No data yet", text: text)
            if model.showsFirstCategoryHint { hint }
        case .content(let spending):
            SpendingCard {
                SpendingHeader(spending: spending, model: model)
                if spending.emptyText == nil {
                    SpendingChart(spending: spending, currency: model.shownCurrency, style: $chart)
                }
            }
            if let empty = spending.emptyText {
                SpendingEmptyState(title: empty, text: "Choose another period, or pull down to refresh.")
            }
            // Also without a transaction: the categories can be set up before the first one.
            if model.showsFirstCategoryHint { hint }
            if spending.emptyText == nil {
                SpendingCard {
                    Text("Categories")
                        .font(Theme.cardTitle)
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityAddTraits(.isHeader)
                    SpendingRows(rows: spending.rows, side: spending.side)
                    Text(spending.transferNote)
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    /// How many accounts are in the figures, and the way to change it.
    private func accountsButton(_ text: String) -> some View {
        Button {
            isChoosingAccounts = true
        } label: {
            HStack(spacing: 8) {
                Label(text, systemImage: "slider.horizontal.3")
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityHidden(true)
            }
            .font(Theme.secondary)
            .foregroundStyle(Theme.text)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Chooses the accounts counted")
    }

    private var hint: some View {
        SpendingCard {
            Label("No category yet", systemImage: "tag")
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.text)
            Text("Create your categories, then open a transaction to put it in one.")
                .font(Theme.body)
                .foregroundStyle(Theme.textSecondary)
            Button("New category") { isCreating = true }
                .buttonStyle(.borderedProminent)
            if model.offersStarterCategories { StarterCategoriesButton(model: model) }
        }
    }
}

/// The five presets: a row of chips, a menu at the accessibility text sizes.
private struct SpendingPeriodPicker: View {
    @Binding var period: SpendingPeriod
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if size.isAccessibilitySize {
            Picker("Period", selection: $period) {
                ForEach(SpendingPeriod.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(SpendingPeriod.allCases) { chip($0) }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                // The row is wider than an iPhone: the chosen preset is always in view.
                .onAppear { proxy.scrollTo(period.id) }
                .onChange(of: period) { withAnimation { proxy.scrollTo(period.id) } }
            }
        }
    }

    private func chip(_ preset: SpendingPeriod) -> some View {
        let isSelected = preset == period
        return Button {
            period = preset
        } label: {
            Text(preset.title)
                .font(isSelected ? Theme.secondaryEmphasis : Theme.secondary)
                .foregroundStyle(isSelected ? Theme.background : Theme.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(isSelected ? Theme.text : Theme.surface, in: Capsule())
                // The capsule is small; the touch target is 44 points high.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The period, its total, and the monthly average beside it on a longer period.
private struct SpendingHeader: View {
    let spending: SpendingPresentation
    @Bindable var model: SpendingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // As on the net worth history: the figures are in one currency, the menu gives the others.
            if model.currencies.count > 1 {
                Picker("Currency", selection: Binding(get: { model.shownCurrency }, set: { model.currency = $0 })) {
                    ForEach(model.currencies, id: \.self) { Text(SpendingAnalysis.currencyName($0)).tag($0) }
                }
                .pickerStyle(.menu)
                .tint(Theme.textSecondary)
                // The menu's own padding, so its text lines up with the rest.
                .padding(.leading, -12)
            }
            figures
        }
    }

    private var figures: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(spending.periodText)
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.textSecondary)
            Text(spending.totalText)
                .font(Theme.amount())
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let average = spending.averageText {
                Text(average)
                    .font(Theme.amountSecondary)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            if let note = spending.averageNote { secondary(note) }
            if let note = spending.currencyNote { secondary(note) }
            if let note = spending.movedNote { secondary(note) }
        }
        .accessibilityElement(children: .combine)
    }

    private func secondary(_ text: String) -> some View {
        Text(text).font(Theme.secondary).foregroundStyle(Theme.textSecondary)
    }
}

enum SpendingChartStyle: String, CaseIterable, Identifiable {
    case donut = "By category"
    case bars = "By month"
    var id: String { rawValue }
}

/// The donut (one part per category) or the stacked bars (one per month), one colour per category. Names, amounts and
/// shares are in the list below: colour is never the only information.
private struct SpendingChart: View {
    let spending: SpendingPresentation
    let currency: String
    @Binding var style: SpendingChartStyle
    private static let holeRatio = 0.6
    @State private var selected: SpendingRowID?
    /// The id of the month chosen in the bars.
    @State private var selectedMonth: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Chart", selection: $style) {
                ForEach(SpendingChartStyle.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            switch style {
            case .donut:
                if spending.slices.isEmpty {
                    note("Nothing to split: what came back covers what went out.")
                } else {
                    donut
                    selection
                }
            case .bars:
                bars
                monthFigures
            }
        }
        // What was chosen in one period, side or currency says nothing about another.
        .onChange(of: [spending.periodText, spending.side.rawValue, currency]) {
            selected = nil
            selectedMonth = nil
        }
    }

    private func color(_ id: SpendingRowID) -> Color {
        InvestmentsPalette.color(categorySlot: spending.rows.first { $0.id == id }?.colorSlot)
    }

    private var donut: some View {
        Chart(spending.slices) { slice in
            SectorMark(angle: .value("Share", slice.fraction), innerRadius: .ratio(Self.holeRatio), angularInset: 1.5)
                .cornerRadius(3)
                .foregroundStyle(color(slice.id))
                .opacity(selected == nil || selected == slice.id ? 1 : 0.35)
        }
        .chartLegend(.hidden)
        // Not `chartAngleSelection`: it can take a drag meant to scroll the screen.
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plot = proxy.plotFrame.map({ geometry[$0] }) else { return }
                        let radius = min(plot.width, plot.height) / 2
                        // A tap in the hole or beside the ring lets go of the slice.
                        selected = SpendingPresentation.donutPosition(
                            x: location.x - plot.midX, y: location.y - plot.midY, radius: radius,
                            hole: radius * Self.holeRatio
                        ).flatMap(spending.slice)
                    }
            }
        }
        .frame(height: 210)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spending.chartSummary)
        .accessibilityAddTraits(.isImage)
    }

    @ViewBuilder private var selection: some View {
        if let row = spending.rows.first(where: { $0.id == selected }) {
            SpendingRowLabel(row: row)
        } else {
            note("Tap a part of the chart to see its category.").accessibilityHidden(true)
        }
    }

    private var bars: some View {
        Chart {
            ForEach(spending.bars) { bar in
                // An empty month keeps its place on the axis.
                RuleMark(x: .value("Month", bar.title)).opacity(0)
                ForEach(bar.segments) { segment in
                    BarMark(
                        x: .value("Month", bar.title), yStart: .value("From", segment.start),
                        yEnd: .value("To", segment.end)
                    )
                    .foregroundStyle(InvestmentsPalette.color(categorySlot: segment.colorSlot))
                    .cornerRadius(3)
                    .opacity(selectedMonth == nil || selectedMonth == bar.id ? 1 : 0.35)
                }
            }
        }
        .chartXAxis { AxisMarks { AxisValueLabel().font(Theme.chartLabel) } }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let amount = value.as(Double.self) {
                        Text(amount, format: .number.notation(.compactName)).font(Theme.chartLabel)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        // Not `chartXSelection`: it wants a press held in place, a plain tap does nothing.
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plot = proxy.plotFrame.map({ geometry[$0] }),
                            let title: String = proxy.value(atX: location.x - plot.minX)
                        else { return }
                        selectedMonth = spending.bars.first { $0.title == title }?.id
                    }
            }
        }
        .frame(height: 210)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(spending.side.title) by month")
        // One element per month, with its figures in words.
        .accessibilityChildren {
            HStack {
                ForEach(spending.bars) { bar in
                    Rectangle().accessibilityLabel(bar.fullTitle).accessibilityValue(bar.summary)
                }
            }
        }
    }

    /// The figures of the chosen month, by category: colour is not the only way to read a bar.
    @ViewBuilder private var monthFigures: some View {
        if let bar = spending.bars.first(where: { $0.id == selectedMonth }) {
            VStack(alignment: .leading, spacing: 10) {
                pair(Text(bar.fullTitle), bar.totalText)
                    .font(Theme.bodyEmphasis)
                ForEach(bar.segments) { segment in
                    pair(
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            CategoryDot(slot: segment.colorSlot)
                            Text(segment.title)
                        }, segment.amountText
                    )
                    .font(Theme.secondary)
                }
            }
            .foregroundStyle(Theme.text)
        } else {
            note("Tap a month to see its categories.").accessibilityHidden(true)
        }
    }

    /// A name and its amount, one above the other when the text size asks for it.
    private func pair(_ name: some View, _ amount: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                name
                Spacer(minLength: 8)
                Text(amount).monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 2) {
                name
                Text(amount).monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.secondary).foregroundStyle(Theme.textSecondary)
    }
}

/// Rows that open their transactions.
struct SpendingRows: View {
    let rows: [SpendingPresentation.Row]
    let side: SpendingSide

    var body: some View {
        ForEach(rows) { row in
            if row.id != rows.first?.id { Divider() }
            NavigationLink(value: SpendingDestination(row: row.id, side: side)) {
                HStack(spacing: 10) {
                    SpendingRowLabel(row: row)
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows its transactions")
        }
    }
}

/// Colour, name and number of transactions on the left, amount and share on the right; one above the other when the
/// text size or a long name asks for it.
private struct SpendingRowLabel: View {
    let row: SpendingPresentation.Row

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                name
                Spacer(minLength: 8)
                figures(.trailing)
            }
            VStack(alignment: .leading, spacing: 4) {
                name
                figures(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            CategoryDot(slot: row.colorSlot)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(Theme.body).foregroundStyle(Theme.text)
                Text(row.countText).font(Theme.secondary).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func figures(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(row.amountText).font(Theme.body).foregroundStyle(Theme.text)
            if let share = row.shareText {
                Text(share).font(Theme.secondary).foregroundStyle(Theme.textSecondary)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }
}

/// The colour of a category; a question mark for "Uncategorised", which has none.
struct CategoryDot: View {
    let slot: Int?
    @ScaledMetric(relativeTo: .body) private var diameter = 10.0

    var body: some View {
        Group {
            if slot == nil {
                Image(systemName: "questionmark.circle").foregroundStyle(Theme.textSecondary)
                    .font(Theme.secondary)
            } else {
                Circle().fill(InvestmentsPalette.color(categorySlot: slot))
                    .frame(width: diameter, height: diameter)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            }
        }
        .frame(width: diameter * 1.6)
        .accessibilityHidden(true)
    }
}

/// What went wrong, above the figures: the transactions that may be old, the edits the backend refused.
struct SpendingNotices: View {
    let model: SpendingModel
    let openSettings: (() -> Void)?

    var body: some View {
        if let text = model.banner {
            VStack(alignment: .leading, spacing: 4) {
                AccountsBanner(
                    text: text,
                    systemImage: model.needsCertificate ? "exclamationmark.triangle" : "wifi.exclamationmark")
                if model.needsCertificate, let openSettings {
                    Button("Open Settings", action: openSettings)
                        .font(Theme.secondaryEmphasis)
                        .frame(minHeight: 44)
                }
            }
        }
        if let text = model.unsavedNotice {
            AccountsBanner(text: text, systemImage: "externaldrive.badge.exclamationmark")
        }
        if let text = model.accountsNotice {
            AccountsBanner(text: text, systemImage: "externaldrive.badge.exclamationmark")
        }
        if let text = model.refusal {
            VStack(alignment: .leading, spacing: 4) {
                AccountsBanner(text: text, systemImage: "exclamationmark.triangle")
                Button("Dismiss") { model.dismissRefusal() }
                    .font(Theme.secondaryEmphasis)
                    .frame(minHeight: 44)
            }
            .onAppear { AccessibilityNotification.Announcement(text).post() }
        }
        if let synced = model.lastSyncedAt {
            TimelineView(.everyMinute) { context in
                Label(DataAge(from: synced, to: context.date).text, systemImage: "clock")
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }
}

struct SpendingCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct SpendingEmptyState: View {
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(Theme.screenTitle)
                .foregroundStyle(Theme.text)
            Text(text)
                .font(Theme.body)
                .foregroundStyle(Theme.textSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity)
    }
}
