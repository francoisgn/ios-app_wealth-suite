import Charts
import SwiftUI
import WealthCore

/// One property (#144): its equity and how much of its credits is repaid, its value and unrealised gain, their past, and
/// the credits set against it, each leading to its account.
struct PropertyDetailView: View {
    let id: String
    let model: RealEstateModel
    @Environment(\.dismiss) private var dismiss
    @State private var isEditing = false

    var body: some View {
        let card = model.card(id)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PropertyNotices(model: model)
                if let card { content(card, history: model.history(of: id)) }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle(card?.name ?? "Property")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { isEditing = true }.disabled(card == nil)
            }
        }
        .sheet(isPresented: $isEditing) { PropertyFormView(model: model, id: id) }
        .refreshable { await model.refresh() }
        // Again once an edit has reached the backend: its history has one more value.
        .task(id: model.isWaiting(id)) { await model.refreshHistory() }
        // Deleted, or refused by the backend: the list says which.
        .onChange(of: card == nil) { _, isGone in
            if isGone { dismiss() }
        }
    }

    @ViewBuilder private func content(_ card: PropertyCard, history: PropertyHistory?) -> some View {
        if model.isWaiting(id) {
            PropertyNote(text: "Waiting to sync with your backend.", systemImage: "clock")
        }
        if let share = card.shareText {
            PropertyScopePicker(model: model)
            PropertyNote(text: share, systemImage: "person.2")
        }
        RealEstateCard {
            PropertyFigure(label: "Equity", text: card.equityText, isLarge: true)
            PropertyLine(label: card.valueLabel, text: card.valueText)
            PropertyLine(label: "Owed on its credits", text: card.outstandingText)
            PropertyLine(label: "Capital repaid", text: card.repaidText)
            if let fraction = card.repaidFraction {
                ProgressView(value: fraction).accessibilityHidden(true)
            }
            ForEach(card.notes, id: \.self) { PropertyNote(text: $0) }
            if let equity = history?.equity, equity.count > 1 {
                title("Equity over time")
                PropertyChart(points: equity, currency: card.currency, isStepped: false)
                if equity.contains(where: \.isEstimated) {
                    PropertyNote(text: "Dashed: a credit was first seen later, its first known balance stands in.")
                }
            }
        }
        RealEstateCard {
            title("Value")
            PropertyLine(label: "Purchase value", text: card.purchaseText)
            PropertyLine(label: "Market value", text: card.marketText)
            PropertyLine(label: "Unrealised gain", text: card.gainText, sign: card.gainSign)
            Text(PropertyCard.gainCaption)
                .font(Theme.secondary)
                .foregroundStyle(Theme.textSecondary)
            PropertyLine(label: "Surface", text: card.surfaceText)
            PropertyLine(label: "Price per m²", text: card.pricePerSquareMetreText)
            PropertyLine(label: "Gain per m²", text: card.gainPerSquareMetreText, sign: card.gainSign)
            if let values = history?.marketValues, values.count > 1 {
                title("Market value over time")
                PropertyChart(points: values, currency: card.currency, isStepped: true)
            } else if history?.marketValues.count == 1 {
                PropertyNote(text: "The curve of the market value starts with the next one you enter.")
            }
        }
        if let notice = model.historyNotice {
            PropertyNote(text: notice, systemImage: "wifi.exclamationmark")
        }
        if !card.credits.isEmpty {
            RealEstateCard {
                title("Credits")
                ForEach(card.credits) { credit in
                    if credit.id != card.credits.first?.id { Divider() }
                    NavigationLink(value: AccountTransactionsDestination(credit.row)) {
                        VStack(alignment: .leading, spacing: 2) {
                            AccountRow(row: credit.row)
                            if let own = credit.ownText {
                                Text("Your share: \(own)")
                                    .font(Theme.secondary)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Text("Repaid: \(credit.repaidText ?? "—")")
                                .font(Theme.secondary)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(Theme.cardTitle)
            .foregroundStyle(Theme.textSecondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The curve of a property, in the look of the net worth history: solid where observed, dashed where estimated.
private struct PropertyChart: View {
    let points: [PropertyPoint]
    let currency: String
    /// Values that hold until the next one (the market values entered), each marked.
    let isStepped: Bool

    var body: some View {
        let segments = CurveSegments(points, isEstimated: \.isEstimated)
        Chart {
            ForEach(segments.estimated) { point in
                line(point, series: "Estimated")
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [4, 5]))
            }
            ForEach(segments.observed) { point in
                line(point, series: "Observed")
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if isStepped {
                ForEach(points) { point in
                    PointMark(x: .value("Day", point.date), y: .value("Amount", value(point)))
                        .symbolSize(40)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { mark in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Theme.textSecondary.opacity(0.25))
                AxisValueLabel {
                    if let amount = mark.as(Double.self) {
                        Text(amount.formatted(.currency(code: currency).notation(.compactName)))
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
        .frame(height: 160)
    }

    private func line(_ point: PropertyPoint, series: String) -> some ChartContent {
        LineMark(
            x: .value("Day", point.date), y: .value("Amount", value(point)), series: .value("Part", series)
        )
        .interpolationMethod(isStepped ? .stepStart : .linear)
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel(point.date.formatted(date: .abbreviated, time: .omitted))
        .accessibilityValue(HistoryFormat.amount(point.amount, currency: currency))
    }

    private func value(_ point: PropertyPoint) -> Double { NSDecimalNumber(decimal: point.amount).doubleValue }
}
