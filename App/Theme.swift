import SwiftUI

/// Cerne identity (docs/DECISIONS.md › app.identity): colours from the asset catalog, light and dark; New York for
/// titles and amounts, SF Pro for the rest.
enum Theme {
    static let background = Color("CerneBackground")
    static let surface = Color("CerneSurface")
    static let text = Color("CerneText")
    static let textSecondary = Color("CerneTextSecondary")
    static let positive = Color("CernePositive")
    static let negative = Color("CerneNegative")
    static let warning = Color("CerneWarning")
    /// Brass for interface elements, darkened in light mode for 3.8:1 on the background (light `#9A7415`, dark
    /// `#E3BC5A`); the icon itself keeps the canvas brass `#EBD38C` on its green.
    static let brass = Color("CerneBrass")
    /// Brass of the Cerne mark only (docs/DECISIONS.md › app.mark-brass): the README header's brass, light `#C9A13F`,
    /// dark `#E3BC5A`. The mark is decorative, so it does not need the contrast of `brass`.
    static let markBrass = Color("CerneMarkBrass")

    // Typography (docs/DECISIONS.md › app.typography, #135): every font of the app is one of these roles, checked by
    // the pre-commit hook `fonts-through-theme`. All follow Dynamic Type; New York for titles and amounts, SF Pro for
    // the rest; two weights, regular and semibold.

    /// Screen and empty-state titles, the app's name.
    static let screenTitle = Font.system(.title2, design: .serif, weight: .semibold)
    /// The large amount of a screen or tile. `style` is for the steps of a `ViewThatFits` that keeps a long amount
    /// whole (`AmountRow`, group totals); elsewhere use the default.
    static func amount(_ style: Font.TextStyle = .largeTitle) -> Font {
        .system(style, design: .serif, weight: .semibold).monospacedDigit()
    }
    /// Section totals and second amounts (the small figure of the worth tile).
    static let amountSecondary = amount(.title3)
    /// Card and section titles, tabs.
    static let cardTitle = Font.headline
    /// Running text and rows.
    static let body = Font.body
    /// The emphasised line of a row or banner.
    static let bodyEmphasis = Font.body.weight(.semibold)
    /// Secondary lines: captions, notices, ages, labels.
    static let secondary = Font.footnote
    /// A secondary line that needs the eye (an action to take).
    static let secondaryEmphasis = Font.footnote.weight(.semibold)
    /// Chart axes and the selected point's date: the only text below footnote size, where space is counted.
    static let chartLabel = Font.caption2
    /// The selected point's value on a chart.
    static let chartValue = Font.caption.weight(.semibold)
}
