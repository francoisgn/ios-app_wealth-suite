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

    static func title(_ style: Font.TextStyle = .largeTitle) -> Font {
        .system(style, design: .serif, weight: .semibold)
    }
}
