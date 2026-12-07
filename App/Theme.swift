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
    /// Brass of the icon core (light `#EBD38C`, dark `#E3BC5A`).
    static let brass = Color("CerneBrass")

    static func title(_ style: Font.TextStyle = .largeTitle) -> Font {
        .system(style, design: .serif, weight: .semibold)
    }
}
