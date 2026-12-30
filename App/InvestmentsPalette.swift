import SwiftUI
import WealthCore

/// Colours of the allocation charts (#25). Seven categorical hues from the asset catalog (`CerneSeries1`…`7`, light
/// and dark steps of the same hues), given to an asset class or an envelope once and for all: a colour follows the
/// entity, not its rank, so hiding a slice never repaints the others. "Other" is a neutral, "to classify" wears the
/// warning colour (it asks for an action, and always comes with its label).
///
/// The hues pass the colour-blind and normal-vision separation checks for neighbours in this order on the Cerne
/// surfaces (`CerneSurface` light `#FBFCF8`, dark `#18231C`). Four light steps are under 3:1 against the surface:
/// the chart therefore always comes with its legend (name, amount and share in text), never colour alone.
enum InvestmentsPalette {
    private static func series(_ slot: Int) -> Color { Color("CerneSeries\(slot)") }
    static let neutral = Theme.textSecondary.opacity(0.55)
    static let toClassify = Theme.warning

    static func color(_ assetClass: AssetClass) -> Color {
        switch assetClass {
        case .equities: series(1)
        case .bonds: series(2)
        case .euroFund: series(3)
        case .realEstate: series(4)
        case .moneyMarket: series(5)
        case .cash: series(6)
        case .crypto: series(7)
        case .other: neutral
        case .toClassify: toClassify
        }
    }

    static func color(_ envelope: Envelope) -> Color {
        switch envelope {
        case .passbookSavings: series(1)
        case .pea: series(2)
        case .securitiesAccount: series(3)
        case .lifeInsurance: series(4)
        case .retirement: series(5)
        case .realEstate: series(6)
        case .crowdlending: series(7)
        // Out of the allocation (`Envelope.isSavingsOrInvestment`); a colour all the same, for a legend dot.
        case .current, .debts: neutral
        case .toClassify: toClassify
        }
    }

    /// A user category (#38), from `CategoryColor.slot`; nil is "Uncategorised", neutral. Neighbours in a spending
    /// chart come in any order, so they are always separated by a gap and named in the list below.
    static func color(categorySlot slot: Int?) -> Color {
        guard let slot, (1...CategoryColor.count).contains(slot) else { return neutral }
        return series(slot)
    }
}
