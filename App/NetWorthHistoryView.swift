import Charts
import SwiftUI
import WealthCore

/// Net worth over time (issue #16): the figure of the day and its change over the range, a line chart, and four
/// cards (assets, liabilities, liquid net worth, debt-to-assets). One column at every width: on an open iPhone Duo
/// the screen is the detail column of the list + detail layout (issue #35), not the whole display. Everything shown
/// is computed in WealthCore (`NetWorthHistoryModel`); this view only lays it out.
struct NetWorthHistoryView: View {
    @Bindable var model: NetWorthHistoryModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    /// The day under the finger while the chart is scrubbed.
    @State private var selectedDate: Date?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let banner = model.banner {
                    Label(banner, systemImage: "wifi.exclamationmark")
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.warning)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                if let history = model.history {
                    content(history)
                } else {
                    emptyState
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle("Net worth")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
        // The backend answered that it has no history: back to the summary, which no longer shows the entry.
        .onChange(of: model.isAvailable) { _, isAvailable in
            if !isAvailable { dismiss() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back to the foreground: a new day may have started, and new observations may be waiting.
            if phase == .active { Task { await model.refresh() } }
        }
    }

    // MARK: - Layout

    @ViewBuilder
    private func content(_ history: NetWorthHistory) -> some View {
        header(history)
        chartCard(history, chartHeight: 220)
        cards(history)
    }

    private func header(_ history: NetWorthHistory) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Today")
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                if model.currencies.count > 1 {
                    Picker("Currency", selection: currencySelection(history)) {
                        ForEach(model.currencies, id: \.self) { code in
                            Text(currencyName(code)).tag(code)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(Theme.textSecondary)
                }
            }
            Text(amount(history.latest?.netWorth, history))
                .font(Theme.amount())
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let change = history.change {
                changeLine(change, history)
            }
        }
    }

    /// The change over the range: sign and arrow carry the direction, the colour only repeats it.
    private func changeLine(_ change: Decimal, _ history: NetWorthHistory) -> some View {
        let figures = [
            HistoryFormat.change(change, currency: history.currency),
            history.changeFraction.map { "(\(HistoryFormat.percent($0, signed: true)))" },
        ].compactMap { $0 }.joined(separator: " ")
        let icon = change > 0 ? "arrow.up.right" : change < 0 ? "arrow.down.right" : "arrow.right"
        return HStack(spacing: 6) {
            Label(figures, systemImage: icon)
                .foregroundStyle(change > 0 ? Theme.positive : change < 0 ? Theme.negative : Theme.textSecondary)
            Text(history.changeCaption)
                .foregroundStyle(Theme.textSecondary)
        }
        .font(Theme.secondary)
        .accessibilityElement(children: .combine)
    }

    private func chartCard(_ history: NetWorthHistory, chartHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Range", selection: $model.range) {
                ForEach(HistoryRange.allCases) { range in
                    Text(range.label).tag(range)
                }
            }
            .pickerStyle(.segmented)
            if history.hasChart {
                chart(history)
                    .frame(height: chartHeight)
                if let notice = history.estimatedNotice {
                    Label(notice, systemImage: "info.circle")
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.textSecondary)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(Theme.screenTitle)
                        .foregroundStyle(Theme.brass)
                        .accessibilityHidden(true)
                    Text("History starts today")
                        .font(Theme.screenTitle)
                        .foregroundStyle(Theme.text)
                    Text("The chart appears once two days of balances are known.")
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: chartHeight)
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private func cards(_ history: NetWorthHistory) -> some View {
        let point = history.latest
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
            card("Assets", amount(point?.assets, history))
            card("Liabilities", amount(point?.liabilities, history))
            card("Liquid net worth", amount(point?.liquidNetWorth, history))
            card("Debt-to-assets", point?.debtToAssets.map { HistoryFormat.percent($0, signed: false) } ?? "–")
        }
    }

    private func card(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.secondary)
                .foregroundStyle(Theme.textSecondary)
            Text(value)
                .font(Theme.amountSecondary)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 8) {
            if model.isLoading && !model.hasSynced {
                ProgressView()
            } else if model.hasSynced {
                Text("No balance yet")
                    .font(Theme.screenTitle)
                    .foregroundStyle(Theme.text)
                Text("The history starts with the first bank sync.")
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.textSecondary)
            } else {
                Text("No history on this iPhone yet")
                    .font(Theme.screenTitle)
                    .foregroundStyle(Theme.text)
                Text("Pull down to try again.")
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }

    // MARK: - Chart

    /// One figure, so no legend: a 2 pt line in the accent colour on a quiet grid, dashed over the estimated days (#170),
    /// the last day marked, and a rule with the day's figure while the chart is scrubbed. The axis spans the range picked,
    /// even with less data.
    private func chart(_ history: NetWorthHistory) -> some View {
        let selected = selectedDate.flatMap { nearest(to: $0, in: history.points) }
        let segments = CurveSegments(history.points, isEstimated: \.isEstimated)
        return Chart {
            ForEach(segments.estimated) { point in
                line(point, series: "Estimated", currency: history.currency)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [4, 5]))
            }
            ForEach(segments.observed) { point in
                line(point, series: "Observed", currency: history.currency)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let last = history.points.last, selected == nil {
                PointMark(x: .value("Day", last.date), y: .value("Net worth", value(last.netWorth)))
                    .symbolSize(60)
                    .foregroundStyle(Color.accentColor)
            }
            if let selected {
                RuleMark(x: .value("Day", selected.date))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .foregroundStyle(Theme.textSecondary.opacity(0.6))
                    .annotation(
                        position: .top, spacing: 4,
                        overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                    ) {
                        VStack(spacing: 2) {
                            Text(selected.date.formatted(date: .abbreviated, time: .omitted))
                                .font(Theme.chartLabel)
                                .foregroundStyle(Theme.textSecondary)
                            Text(HistoryFormat.amount(selected.netWorth, currency: history.currency))
                                .font(Theme.chartValue)
                                .foregroundStyle(Theme.text)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Theme.background, in: RoundedRectangle(cornerRadius: 8))
                    }
                PointMark(x: .value("Day", selected.date), y: .value("Net worth", value(selected.netWorth)))
                    .symbolSize(60)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .chartXScale(domain: history.domain)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXSelection(value: $selectedDate)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { mark in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Theme.textSecondary.opacity(0.25))
                AxisValueLabel {
                    if let amount = mark.as(Double.self) {
                        Text(axisLabel(amount, currency: history.currency))
                            .font(Theme.chartLabel)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel()
                    .font(Theme.chartLabel)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityLabel("Net worth in \(currencyName(history.currency)), \(history.changeCaption)")
    }

    private func line(_ point: NetWorthPoint, series: String, currency: String) -> some ChartContent {
        LineMark(
            x: .value("Day", point.date), y: .value("Net worth", value(point.netWorth)),
            series: .value("Part", series)
        )
        .interpolationMethod(.linear)
        .foregroundStyle(Color.accentColor)
        // VoiceOver: the day and the amount in its currency, not the raw number of the plot.
        .accessibilityLabel(point.date.formatted(date: .abbreviated, time: .omitted))
        .accessibilityValue(HistoryFormat.amount(point.netWorth, currency: currency))
    }

    private func nearest(to date: Date, in points: [NetWorthPoint]) -> NetWorthPoint? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    // MARK: - Text

    private func value(_ amount: Decimal) -> Double { NSDecimalNumber(decimal: amount).doubleValue }

    private func amount(_ value: Decimal?, _ history: NetWorthHistory) -> String {
        value.map { HistoryFormat.amount($0, currency: history.currency) } ?? "–"
    }

    /// Short axis figure ("€48K"); a plain short number for the unknown currency.
    private func axisLabel(_ amount: Double, currency: String) -> String {
        guard currency != NetWorthSeries.unknownCurrency else {
            return amount.formatted(.number.notation(.compactName))
        }
        return amount.formatted(.currency(code: currency).notation(.compactName))
    }

    private func currencyName(_ code: String) -> String {
        code == NetWorthSeries.unknownCurrency ? "Unknown currency" : code
    }

    private func currencySelection(_ history: NetWorthHistory) -> Binding<String> {
        Binding(get: { history.currency }, set: { model.currency = $0 })
    }
}

#if DEBUG
    #Preview("History") {
        NavigationStack { NetWorthHistoryView(model: NetWorthHistoryFixtures.model(scenario: "history")) }
    }

    #Preview("Starts today") {
        NavigationStack { NetWorthHistoryView(model: NetWorthHistoryFixtures.model(scenario: "startsToday")) }
    }
#endif
