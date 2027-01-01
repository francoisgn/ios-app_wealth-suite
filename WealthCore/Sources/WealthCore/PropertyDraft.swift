import Foundation

/// An amount or a surface as the user types it, in the locale's way of writing numbers.
enum DecimalInput {
    /// nil for anything that is not one plain, unsigned number, or that reads two ways: "300.000" where the point is
    /// neither the locale's decimal nor its grouping separator could be 300 or 300 000, so it is refused.
    static func parse(_ text: String, locale: Locale) -> Decimal? {
        let decimalMark = Character(locale.decimalSeparator ?? ".")
        let grouping = locale.groupingSeparator.flatMap(\.first)
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines).map { $0.isWhitespace ? " " : $0 }
        /// The point or comma this locale has no use for: taken as the decimal mark (a hardware keyboard).
        let foreignMark = [Character("."), ","].first { $0 != decimalMark && $0 != grouping }
        let marks = typed.indices.filter { typed[$0] == decimalMark || typed[$0] == foreignMark }
        guard marks.count <= 1 else { return nil }
        let whole = typed[..<(marks.first ?? typed.endIndex)]
        let fraction = marks.first.map { typed[($0 + 1)...] }
        if let mark = marks.first, typed[mark] == foreignMark, fraction?.count == 3 { return nil }

        let separators = Set(whole.filter { $0.wholeNumberValue == nil })
        guard separators.count <= 1, separators.allSatisfy({ $0 == " " || $0 == "'" || $0 == "’" || $0 == grouping })
        else { return nil }
        let groups = whole.split(omittingEmptySubsequences: false) { separators.contains($0) }
        if groups.count > 1 {
            guard (1...3).contains(groups[0].count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else {
                return nil
            }
        }
        guard let digits = digits(groups.joined()), !digits.isEmpty else { return nil }
        guard let fraction else { return Decimal(string: digits) }
        guard let decimals = self.digits(fraction), !decimals.isEmpty else { return nil }
        return Decimal(string: "\(digits).\(decimals)", locale: Locale(identifier: "en_US_POSIX"))
    }

    /// The characters as ASCII digits; nil when one is not a digit.
    private static func digits(_ characters: some Sequence<Character>) -> String? {
        var text = ""
        for character in characters {
            guard let value = character.wholeNumberValue, (0...9).contains(value) else { return nil }
            text += String(value)
        }
        return text
    }

    /// What `parse` reads back as `value`: every decimal a `Decimal` can hold, none rounded.
    static func text(_ value: Decimal, locale: Locale) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...38)).locale(locale))
    }
}

/// The add / edit form of a property (#144): the texts as typed, and one reason per field that cannot be saved. The
/// rules are the backend's (backend README › Properties), said before the edit is queued.
public struct PropertyDraft: Equatable, Sendable {
    public enum Field: Hashable, Sendable {
        case label, currency, purchaseValue, marketValue, surface, share, creditsShare
    }

    /// The backend's largest surface (`store.py` › `MAX_SURFACE`), in square metres.
    static let maxSurface: Decimal = 1_000_000

    /// Given when the form opens, so that saving twice writes the same property.
    public let id: String
    public var label = ""
    public var currency: String
    public var purchaseText = ""
    public var marketText = ""
    public var surfaceText = ""
    public var credits: Set<Int> = []
    /// In percent; blank is 100.
    public var shareText = ""
    /// In percent; blank is the same as `shareText`.
    public var creditsShareText = ""
    private let locale: Locale

    public init(id: String, currency: String, locale: Locale) {
        self.id = id
        self.currency = currency
        self.locale = locale
    }

    public init(_ property: Property, locale: Locale) {
        self.init(id: property.id, currency: property.currency, locale: locale)
        label = property.label
        purchaseText = DecimalInput.text(property.purchaseValue, locale: locale)
        marketText = property.marketValue.map { DecimalInput.text($0, locale: locale) } ?? ""
        surfaceText = property.surface.map { DecimalInput.text($0, locale: locale) } ?? ""
        credits = Set(property.credits)
        shareText = property.share == 100 ? "" : DecimalInput.text(property.share, locale: locale)
        creditsShareText = property.creditsShare.map { DecimalInput.text($0, locale: locale) } ?? ""
    }

    private var trimmedLabel: String { label.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why the form cannot be saved, per field; empty when it can.
    public var problems: [Field: String] {
        var found: [Field: String] = [:]
        if !ManualItem.isVisibleLabel(trimmedLabel) {
            found[.label] = "Give the property a name."
        } else if trimmedLabel.unicodeScalars.count > ManualItem.maxLabelLength {
            found[.label] = "The name is too long: \(ManualItem.maxLabelLength) characters at most."
        }
        if !ManualItem.isCurrencyCode(currency) { found[.currency] = "Choose a currency." }
        if purchaseText.isBlank {
            found[.purchaseValue] = "Give the purchase value."
        } else if amount(purchaseText) == nil {
            found[.purchaseValue] = Self.amountProblem
        }
        if !marketText.isBlank, amount(marketText) == nil { found[.marketValue] = Self.amountProblem }
        if !surfaceText.isBlank, surface == nil {
            found[.surface] = "Not a surface: a number above 0, in m²."
        }
        if !shareText.isBlank, share(shareText) == nil { found[.share] = Self.shareProblem }
        if !creditsShareText.isBlank, share(creditsShareText) == nil { found[.creditsShare] = Self.shareProblem }
        return found
    }

    private static let amountProblem = "Not an amount: a number, 0 or more."

    private static let shareProblem = "Not a share: a number from 1 to 100."

    private func share(_ text: String) -> Decimal? {
        DecimalInput.parse(text, locale: locale).flatMap { Property.shares.contains($0) ? $0 : nil }
    }

    private func amount(_ text: String) -> Decimal? {
        DecimalInput.parse(text, locale: locale).flatMap { $0 <= ManualItem.maxAmount ? $0 : nil }
    }

    private var surface: Decimal? {
        DecimalInput.parse(surfaceText, locale: locale).flatMap { $0 > 0 && $0 <= Self.maxSurface ? $0 : nil }
    }

    /// The property to save; nil while there is a problem.
    public var property: Property? {
        guard problems.isEmpty, let purchase = amount(purchaseText) else { return nil }
        return Property(
            id: id, label: trimmedLabel, currency: currency, purchaseValue: purchase, marketValue: amount(marketText),
            surface: surface, credits: credits.sorted(), share: share(shareText) ?? 100,
            creditsShare: share(creditsShareText))
    }
}

extension String {
    fileprivate var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
