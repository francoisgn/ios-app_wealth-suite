import Charts
import SwiftUI
import WealthCore

/// Savings and investments (#25): what is left to classify, the allocation by asset class or by envelope, and the
/// positions per envelope. One column in compact width (iPhone, iPhone Duo closed); in regular width (iPhone Duo
/// open) the positions and the allocation sit side by side.
struct InvestmentsView: View {
    let model: InvestmentsModel
    /// Screenshot state (set by the fixtures only): open scrolled to the positions.
    private let startsAtPositions: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editor: EditorScope?

    /// - Parameters: the two flags are screenshot states, set by the fixtures only (a simulator screenshot cannot
    ///   scroll or tap): open scrolled to the positions, or with the classification editor up.
    init(model: InvestmentsModel, startsAtPositions: Bool = false, startsInEditor: Bool = false) {
        self.model = model
        self.startsAtPositions = startsAtPositions
        _editor = State(initialValue: startsInEditor ? .toClassify : nil)
    }

    private enum EditorScope: String, Identifiable {
        case toClassify, everything
        var id: String { rawValue }
    }

    /// Side by side in regular width, except at accessibility text sizes, where amounts need the whole width.
    private var sideBySide: Bool { sizeClass == .regular && !typeSize.isAccessibilitySize }

    var body: some View {
        NavigationStack {
            content
                .background(Theme.background)
                .navigationTitle("Investments")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            editor = .everything
                        } label: {
                            Label("Classify", systemImage: "tag")
                        }
                        .disabled(model.portfolio == nil)
                    }
                }
                .task { if model.portfolio == nil { await model.refresh() } }
                .onChange(of: model.banner) { _, text in
                    if let text { AccessibilityNotification.Announcement(text).post() }
                }
                .sheet(item: $editor) { scope in
                    InvestmentsClassifyView(model: model, onlyToClassify: scope == .toClassify)
                }
        }
        .tint(.accentColor)
    }

    @ViewBuilder private var content: some View {
        if let portfolio = model.portfolio, !portfolio.envelopes.isEmpty, sideBySide {
            HStack(alignment: .top, spacing: 0) {
                column {
                    header(portfolio)
                    PositionsList(portfolio: portfolio, model: model)
                }
                column {
                    AllocationCard(allocations: portfolio.allocations)
                }
            }
        } else {
            column {
                if let portfolio = model.portfolio {
                    header(portfolio)
                    if portfolio.envelopes.isEmpty {
                        InvestmentsEmptyState(
                            title: "No savings or investment yet",
                            text: "Savings accounts, PEA, securities accounts, life insurance and retirement plans "
                                + "appear here once a bank that holds them is connected.")
                    } else {
                        AllocationCard(allocations: portfolio.allocations)
                        PositionsList(portfolio: portfolio, model: model)
                    }
                } else {
                    banner
                    if model.isLoading {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        // Never a blank screen: no data yet, whether the first load failed or was cancelled.
                        InvestmentsEmptyState(title: "No data yet", text: "Pull down to load your investments.")
                    }
                }
            }
        }
    }

    private func column(@ViewBuilder _ content: () -> some View) -> some View {
        let content = content()
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    content
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .refreshable { await model.refresh() }
            .task(id: model.portfolio != nil) {
                guard startsAtPositions, model.portfolio != nil else { return }
                // Once the loaded content is laid out.
                try? await Task.sleep(for: .milliseconds(300))
                proxy.scrollTo(PositionsList.anchor, anchor: .top)
            }
        }
    }

    @ViewBuilder private func header(_ portfolio: Portfolio) -> some View {
        banner
        if portfolio.toClassifyCount > 0 {
            ToClassifyCard(count: portfolio.toClassifyCount) { editor = .toClassify }
        }
    }

    @ViewBuilder private var banner: some View {
        if let text = model.banner {
            Label(text, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(Theme.warning)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        }
    }
}

/// "N to classify", with the shortcut to the editor.
private struct ToClassifyCard: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "questionmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(count == 1 ? "1 item to classify" : "\(count) items to classify")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text("Give each one an envelope or an asset class.")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").foregroundStyle(Theme.textSecondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.warning.opacity(0.5)))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the classification editor")
    }
}

/// The allocation of savings and investments, one block per currency, by asset class or by envelope.
private struct AllocationCard: View {
    let allocations: [Allocation]
    @State private var dimension = Dimension.assetClass

    private enum Dimension: String, CaseIterable, Identifiable {
        case assetClass = "Asset class"
        case envelope = "Envelope"
        var id: String { rawValue }
    }

    private struct Row: Identifiable {
        let id: String
        let title: String
        let value: Decimal
        let share: Double
        let color: Color
    }

    var body: some View {
        InvestmentsCard {
            Text("Allocation")
                .font(.headline)
                .foregroundStyle(Theme.textSecondary)
            Picker("Split by", selection: $dimension) {
                ForEach(Dimension.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if allocations.isEmpty {
                Text("Nothing with a value to split yet.")
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
            }
            ForEach(allocations) { allocation in
                block(allocation)
            }
            Text("Savings and investments only: current accounts and debts are not counted.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private func rows(_ allocation: Allocation) -> [Row] {
        switch dimension {
        case .assetClass:
            allocation.byAssetClass.map {
                Row(
                    id: $0.key.rawValue, title: $0.key.title, value: $0.value, share: $0.share,
                    color: InvestmentsPalette.color($0.key))
            }
        case .envelope:
            allocation.byEnvelope.map {
                Row(
                    id: $0.key.rawValue, title: $0.key.title, value: $0.value, share: $0.share,
                    color: InvestmentsPalette.color($0.key))
            }
        }
    }

    @ViewBuilder private func block(_ allocation: Allocation) -> some View {
        let format = PortfolioFormat()
        let rows = rows(allocation)
        VStack(alignment: .leading, spacing: 12) {
            Text(format.amount(allocation.total, currency: allocation.currency))
                .font(Theme.title(.title))
                .monospacedDigit()
                .foregroundStyle(Theme.text)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            AllocationBar(rows: rows.map { ($0.id, $0.title, $0.share, $0.color) })
            // The legend is also the table of the chart: name, amount and share in text.
            VStack(spacing: 8) {
                ForEach(rows) { row in
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            legendName(row)
                            Spacer(minLength: 8)
                            legendValue(row, format: format, currency: allocation.currency)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            legendName(row)
                            legendValue(row, format: format, currency: allocation.currency)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func legendName(_ row: Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(row.color).frame(width: 10, height: 10)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            Text(row.title).foregroundStyle(Theme.text)
        }
        .font(.subheadline)
    }

    private func legendValue(_ row: Row, format: PortfolioFormat, currency: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(format.amount(row.value, currency: currency)).foregroundStyle(Theme.textSecondary)
            Text(format.share(row.share))
                .fontWeight(.semibold)
                .foregroundStyle(Theme.text)
                .frame(minWidth: 52, alignment: .trailing)
        }
        .font(.subheadline)
        .monospacedDigit()
    }
}

/// One horizontal bar split into the parts of the allocation, a surface-coloured gap between two parts.
private struct AllocationBar: View {
    /// id, title, share (0...1), colour.
    let rows: [(String, String, Double, Color)]

    private struct Segment: Identifiable {
        let id: String
        let title: String
        let start: Double
        let end: Double
        let color: Color
    }

    private var segments: [Segment] {
        var start = 0.0
        return rows.map { id, title, share, color in
            defer { start += share }
            return Segment(id: id, title: title, start: start, end: start + share, color: color)
        }
    }

    var body: some View {
        let segments = segments
        Chart {
            ForEach(segments) { segment in
                BarMark(xStart: .value("From", segment.start), xEnd: .value("To", segment.end), y: .value("", ""))
                    .foregroundStyle(segment.color)
                    .accessibilityLabel(segment.title)
                    .accessibilityValue(
                        (segment.end - segment.start).formatted(.percent.precision(.fractionLength(0...1))))
            }
            ForEach(segments.dropFirst()) { segment in
                RuleMark(x: .value("Gap", segment.start))
                    .foregroundStyle(Theme.surface)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .accessibilityHidden(true)
            }
        }
        .chartXScale(domain: 0...1)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartPlotStyle { $0.clipShape(RoundedRectangle(cornerRadius: 4)) }
        .frame(height: 22)
    }
}

/// The envelopes, their accounts and their lines.
private struct PositionsList: View {
    let portfolio: Portfolio
    let model: InvestmentsModel
    static let anchor = "positions"

    var body: some View {
        let format = PortfolioFormat()
        VStack(alignment: .leading, spacing: 20) {
            cards(format: format)
        }
        .id(Self.anchor)
    }

    private func cards(format: PortfolioFormat) -> some View {
        ForEach(portfolio.envelopes) { group in
            InvestmentsCard {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        envelopeTitle(group)
                        Spacer(minLength: 8)
                        envelopeTotals(group, format: format)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        envelopeTitle(group)
                        envelopeTotals(group, format: format)
                    }
                }
                ForEach(group.accounts) { account in
                    Divider()
                    AccountBlock(account: account, model: model, format: format)
                }
            }
        }
    }

    private func envelopeTitle(_ group: EnvelopeGroup) -> some View {
        Text(group.envelope.title)
            .font(Theme.title(.title3))
            .foregroundStyle(Theme.text)
            .accessibilityAddTraits(.isHeader)
    }

    private func envelopeTotals(_ group: EnvelopeGroup, format: PortfolioFormat) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            ForEach(group.totals) { total in
                Text(format.amount(total.value, currency: total.currency))
                    .font(Theme.title(.title3))
                    .monospacedDigit()
                    .foregroundStyle(total.value < 0 ? Theme.negative : Theme.text)
            }
        }
    }
}

private struct AccountBlock: View {
    let account: PortfolioAccount
    let model: InvestmentsModel
    let format: PortfolioFormat

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    accountName
                    Spacer(minLength: 8)
                    envelopeMenu
                }
                VStack(alignment: .leading, spacing: 8) {
                    accountName
                    envelopeMenu
                }
            }
            ForEach(account.lines) { line in
                LineRow(line: line, showsName: account.hasPositions, model: model, format: format)
            }
        }
    }

    private var accountName: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(account.name)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.text)
            if let connector = account.connector {
                Text(connector)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    @ViewBuilder private var envelopeMenu: some View {
        // The unknown account has no envelope to set.
        if account.accountID != nil { EnvelopeMenu(model: model, account: account) }
    }
}

/// One position: label, ISIN and quantity, valuation, gain, and its asset class (a menu). For an account without
/// positions the line is the account itself: its name is already above, only the balance and the class show.
private struct LineRow: View {
    let line: PortfolioLine
    let showsName: Bool
    let model: InvestmentsModel
    let format: PortfolioFormat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    name
                    Spacer(minLength: 8)
                    amounts(alignment: .trailing)
                }
                VStack(alignment: .leading, spacing: 4) {
                    name
                    amounts(alignment: .leading)
                }
            }
            AssetClassMenu(model: model, line: line)
        }
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(showsName ? line.label : "Balance")
                .foregroundStyle(Theme.text)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    /// "FR0000000001 · 30 × €100.00", with what is known.
    private var detail: String? {
        var parts: [String] = []
        if let code = line.code { parts.append(code) }
        if let quantity = line.quantity {
            let unit = line.unitValue.map { " × " + format.amount($0, currency: line.currency) } ?? ""
            parts.append(format.quantity(quantity) + unit)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func amounts(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            let amount = format.amount(line.valuation, currency: line.currency)
            Text(amount)
                .monospacedDigit()
                .foregroundStyle(Theme.text)
                .accessibilityLabel(line.valuation == nil ? "No valuation" : amount)
            if let gain = line.gain, let text = format.gain(gain, currency: line.currency) {
                // The sign is in the text; the colour only repeats it.
                Text(text)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(gain < 0 ? Theme.negative : gain > 0 ? Theme.positive : Theme.textSecondary)
                    .accessibilityLabel(gain < 0 ? "Loss \(text)" : "Gain \(text)")
            }
        }
    }
}

private struct InvestmentsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct InvestmentsEmptyState: View {
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(Theme.title(.title2))
                .foregroundStyle(Theme.text)
            Text(text)
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity)
    }
}
