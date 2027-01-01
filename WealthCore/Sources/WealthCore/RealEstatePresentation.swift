import Foundation

/// What the screens say of one property, in words and amounts; "—" for a figure that would need a guess.
public struct PropertyCard: Equatable, Sendable, Identifiable {
    /// One credit set against it.
    public struct Credit: Equatable, Sendable, Identifiable {
        /// As in the accounts, for its line and its own screen.
        public let row: AccountsPresentation.Row
        /// "20 000 € of 200 000 € (10 %)"; nil when the bank does not give the amount borrowed.
        public let repaidText: String?
        /// The user's own part of the balance; nil when it is the whole, the whole is shown, or it
        /// is unknown.
        public let ownText: String?
        public var id: Int { row.id }
    }

    /// Under the gain, wherever it shows (realestate.unrealised-gain).
    public static let gainCaption = "Excluding works, notary and agency fees."

    public let id: String
    public let name: String
    public let currency: String
    /// "Your share: 60 %", with that of the credits when it differs; nil for a property that is not shared.
    public let shareText: String?
    /// "Market value", or "Purchase value" while there is no other.
    public let valueLabel: String
    public let valueText: String
    public let purchaseText: String
    public let marketText: String
    public let surfaceText: String
    public let pricePerSquareMetreText: String
    /// Market minus purchase, signed, with its share of the purchase value.
    public let gainText: String
    public let gainPerSquareMetreText: String
    /// Zero without a gain to show: no colour.
    public let gainSign: SummaryPresentation.Total.Sign
    public let equityText: String
    public let outstandingText: String
    public let repaidText: String
    /// 0 to 1, for a bar.
    public let repaidFraction: Double?
    public let credits: [Credit]
    /// Why a figure is missing or leaves something out.
    public let notes: [String]

    static let none = "—"

    /// - Parameters:
    ///   - accounts: nil while the phone does not know them.
    ///   - scope: of every amount; prices per m² and percentages are those of the whole.
    init(_ property: Property, accounts: [Account]?, locale: Locale, scope: PropertyScope = .mine) {
        let figures = PropertyFigures(property, accounts: accounts ?? [], scope: scope)
        let part = scope.ofValue(property)
        func percent(_ share: Decimal) -> String {
            (share / 100).formatted(.percent.precision(.fractionLength(0...2)).locale(locale))
        }
        let code = property.currency
        func amount(_ value: Decimal?) -> String {
            value.map { SummaryPresentation.format($0, code, locale) } ?? Self.none
        }
        func perSquareMetre(_ value: Decimal?, signed: Bool) -> String {
            guard let value else { return Self.none }
            let style = Decimal.FormatStyle.Currency(code: code).precision(.fractionLength(0)).locale(locale)
            return "\(value.formatted(signed ? style.sign(strategy: .always()) : style))/m²"
        }
        func repaid(_ repaid: Decimal?, of borrowed: Decimal?) -> String? {
            guard let repaid, let borrowed, borrowed > 0 else { return nil }
            let share = HistoryFormat.percent(repaid / borrowed, signed: false, locale: locale)
            return "\(amount(repaid)) of \(amount(borrowed)) (\(share))"
        }

        id = property.id
        name = property.label
        currency = code
        shareText =
            property.isShared
            ? "Your share: \(percent(property.share))"
                + (property.creditsShare.map { " of the property, \(percent($0)) of its credits" } ?? "") : nil
        valueLabel = property.marketValue == nil ? "Purchase value" : "Market value"
        valueText = amount(figures.value)
        purchaseText = amount(property.purchaseValue * part)
        marketText = amount(property.marketValue.map { $0 * part })
        surfaceText =
            property.surface.map {
                "\($0.formatted(.number.precision(.fractionLength(0...2)).locale(locale)))\u{A0}m²"
            } ?? Self.none
        pricePerSquareMetreText = perSquareMetre(property.pricePerSquareMetre, signed: false)
        if let gain = property.unrealisedGain {
            let share = property.unrealisedGainFraction.map {
                " (\(HistoryFormat.percent($0, signed: true, locale: locale)))"
            }
            gainText = HistoryFormat.change(gain * part, currency: code, locale: locale) + (share ?? "")
            gainSign = gain > 0 ? .positive : gain < 0 ? .negative : .zero
        } else {
            gainText = Self.none
            gainSign = .zero
        }
        gainPerSquareMetreText = perSquareMetre(property.unrealisedGainPerSquareMetre, signed: true)
        equityText = amount(figures.equity)
        outstandingText = amount(figures.outstanding)
        repaidText = repaid(figures.repaid, of: figures.borrowed) ?? Self.none
        repaidFraction = figures.repaidFraction.map { NSDecimalNumber(decimal: $0).doubleValue }
        credits = figures.credits.map {
            Credit(
                row: AccountsPresentation.row($0.account, locale), repaidText: repaid($0.repaid, of: $0.borrowed),
                ownText: scope.ofCredits(property) == 1 ? nil : $0.outstanding.map(amount))
        }
        notes = Self.notes(figures, areAccountsKnown: accounts != nil)
    }

    private static func notes(_ figures: PropertyFigures, areAccountsKnown: Bool) -> [String] {
        guard areAccountsKnown else {
            return figures.property.credits.isEmpty ? [] : ["Your accounts are not loaded yet."]
        }
        var notes: [String] = []
        switch figures.missingCredits.count {
        case 0: break
        case 1:
            notes.append("1 credit set against it is no longer among your accounts: edit the property to drop it.")
        case let count:
            notes.append(
                "\(count) credits set against it are no longer among your accounts: edit the property to drop them.")
        }
        let unknown = figures.credits.filter { $0.outstanding == nil }
        if unknown.contains(where: { $0.account.currency != figures.property.currency }) {
            notes.append("A credit is not in \(figures.property.currency): it cannot be compared with the property.")
        }
        if unknown.contains(where: { $0.account.currency == figures.property.currency }) {
            notes.append("The balance of a credit is unknown.")
        }
        if figures.credits.contains(where: \.account.disabled) { notes.append("A closed credit is not counted.") }
        return notes
    }
}

/// The real-estate screen (#144): the worth of the properties, and each of them.
public struct RealEstatePresentation: Equatable, Sendable {
    /// Per currency: the value of the properties, and what is left once their own credits are deducted.
    public struct Worth: Equatable, Sendable, Identifiable {
        public let currency: String
        public let grossText: String
        /// "—" when the equity of one of them is unknown.
        public let netText: String
        public var id: String { currency }
    }

    /// Empty when a property cannot be read: a total without it would look complete.
    public let worth: [Worth]
    /// By name.
    public let cards: [PropertyCard]
    public let notes: [String]
    /// Whether one of them is shared: the two scopes differ, and the screens offer the switch.
    public let hasShared: Bool

    /// - Parameters:
    ///   - scope: of every amount.
    ///   - accounts: nil while the phone does not know them.
    ///   - creditTypes: the types the user set, over the bank's.
    public init(
        _ book: PropertyBook, accounts: [Account]?, creditTypes: [Int: CreditType], locale: Locale,
        scope: PropertyScope = .mine
    ) {
        hasShared = book.properties.contains(where: \.isShared)
        cards = book.properties.map { PropertyCard($0, accounts: accounts, locale: locale, scope: scope) }
        let byCurrency = Dictionary(grouping: book.properties, by: \.currency)
        worth = (book.hasUnreadable ? [] : byCurrency.keys.sorted()).map { code in
            let figures = (byCurrency[code] ?? []).map { PropertyFigures($0, accounts: accounts ?? [], scope: scope) }
            let equities = figures.compactMap(\.equity)
            return Worth(
                currency: code,
                grossText: SummaryPresentation.format(figures.reduce(0) { $0 + $1.value }, code, locale),
                netText: equities.count == figures.count
                    ? SummaryPresentation.format(equities.reduce(0, +), code, locale) : PropertyCard.none)
        }
        var notes: [String] = []
        if book.hasUnreadable {
            notes.append(
                "A property could not be read: the app may need an update. The worth including real estate is not shown."
            )
        }
        let free = (accounts ?? []).filter {
            !$0.disabled && $0.isMortgage(creditTypes) && book.holder(of: $0.id) == nil
        }
        if !book.properties.isEmpty, !free.isEmpty {
            notes.append(
                free.count == 1
                    ? "1 mortgage is not set against a property: it is not in these figures."
                    : "\(free.count) mortgages are not set against a property: they are not in these figures.")
        }
        self.notes = notes
    }
}

extension Account {
    /// A mortgage by the user's type when set, else by the bank's (networth.loan-type-override).
    func isMortgage(_ types: [Int: CreditType]) -> Bool {
        isCredit && (types[id] ?? bankCreditType) == .mortgage
    }
}
