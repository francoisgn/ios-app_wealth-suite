import SwiftUI
import WealthCore

/// The user's properties (#144): their worth, each with its value, price per m² and gain, and a form to add one. Pushed
/// by the "Real estate" entry of the summary, which owns the `NavigationStack`. Everything shown is computed in
/// WealthCore (`RealEstateModel`).
struct RealEstateView: View {
    let model: RealEstateModel
    @State private var isAdding = false

    var body: some View {
        let presentation = model.presentation
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PropertyNotices(model: model)
                if presentation.cards.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No property yet")
                            .font(Theme.screenTitle)
                            .foregroundStyle(Theme.text)
                        Text("Add one with its purchase and market values, and set your mortgages against it.")
                            .font(Theme.body)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    if model.unsupportedNotice == nil {
                        Button("Add a property", systemImage: "plus") { isAdding = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
                if presentation.hasShared { PropertyScopePicker(model: model) }
                ForEach(presentation.worth) { worth in
                    RealEstateCard {
                        PropertyFigure(label: "Gross real estate", text: worth.grossText, isLarge: true)
                        PropertyFigure(label: "Net of the credits set against it", text: worth.netText)
                    }
                }
                ForEach(presentation.cards) { card in
                    NavigationLink(value: PropertyDestination(id: card.id)) {
                        RealEstateCard { row(card) }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(presentation.notes, id: \.self) { PropertyNote(text: $0) }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle("Real estate")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add a property", systemImage: "plus") { isAdding = true }
                    .disabled(model.unsupportedNotice != nil)
            }
        }
        .sheet(isPresented: $isAdding) { PropertyFormView(model: model, id: nil) }
    }

    @ViewBuilder private func row(_ card: PropertyCard) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(card.name)
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(Theme.secondaryEmphasis)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
        }
        if let share = card.shareText {
            Text(share)
                .font(Theme.secondary)
                .foregroundStyle(Theme.textSecondary)
        }
        PropertyFigure(label: card.valueLabel, text: card.valueText)
        PropertyLine(label: "Price per m²", text: card.pricePerSquareMetreText)
        PropertyLine(label: "Unrealised gain", text: card.gainText, sign: card.gainSign)
        PropertyLine(label: "Gain per m²", text: card.gainPerSquareMetreText, sign: card.gainSign)
        Text(PropertyCard.gainCaption)
            .font(Theme.secondary)
            .foregroundStyle(Theme.textSecondary)
        PropertyLine(label: "Equity", text: card.equityText)
        PropertyLine(label: "Capital repaid", text: card.repaidText)
        if let fraction = card.repaidFraction {
            ProgressView(value: fraction).accessibilityHidden(true)
        }
        if model.isWaiting(card.id) {
            PropertyNote(text: "Waiting to sync with your backend.", systemImage: "clock")
        }
    }
}

/// My share, or the whole (#174): one choice for the list and every property.
struct PropertyScopePicker: View {
    @Bindable var model: RealEstateModel

    var body: some View {
        Picker("Amounts shown", selection: $model.scope) {
            ForEach(PropertyScope.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
    }
}

/// Where a tap on a property leads.
struct PropertyDestination: Hashable {
    let id: String
}

/// What the backend refused, or cannot store yet; the same on the list and on a property.
struct PropertyNotices: View {
    let model: RealEstateModel

    var body: some View {
        let texts = [model.unsupportedNotice].compactMap { $0 } + model.refusals
        if !texts.isEmpty {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(texts, id: \.self) { text in
                        Label(text, systemImage: "exclamationmark.triangle")
                            .font(Theme.body)
                            .foregroundStyle(Theme.text)
                    }
                }
                Spacer(minLength: 8)
                if model.canDismiss {
                    Button("Dismiss", systemImage: "xmark") { model.dismissRefusals() }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warning.opacity(0.14), in: .rect(cornerRadius: 14))
        }
    }
}

struct RealEstateCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: .rect(cornerRadius: 20))
    }
}

/// A label over an amount.
struct PropertyFigure: View {
    let label: String
    let text: String
    var isLarge = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(Theme.secondary)
                .foregroundStyle(Theme.textSecondary)
            Group {
                if isLarge {
                    Text(text).font(Theme.amount())
                } else {
                    Text(text).font(Theme.amountSecondary)
                }
            }
            .monospacedDigit()
            .foregroundStyle(Theme.text)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A label and its value on one line, on two when they do not fit.
struct PropertyLine: View {
    let label: String
    let text: String
    /// The sign is written in the text: the colour only repeats it.
    var sign = SummaryPresentation.Total.Sign.zero

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                title
                Spacer(minLength: 12)
                value
            }
            VStack(alignment: .leading, spacing: 2) {
                title
                value
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(label).font(Theme.secondary).foregroundStyle(Theme.textSecondary)
    }

    private var value: some View {
        Text(text)
            .font(Theme.body)
            .monospacedDigit()
            .foregroundStyle(
                sign == .positive ? Theme.positive : sign == .negative ? Theme.negative : Theme.text)
    }
}

struct PropertyNote: View {
    let text: String
    var systemImage = "info.circle"

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(Theme.secondary)
            .foregroundStyle(Theme.textSecondary)
    }
}
