import Foundation

/// The figures of the worth tile (#168, docs/DECISIONS.md › summary.tile-swap), in the order a tap goes through
/// them. One more figure is one more case, its amount in `SummaryPresentation.Worth` and its label.
public enum WorthFigure: String, CaseIterable, Sendable, Identifiable {
    // The raw values are stored (`WorthTilePreference`): never renamed once released.
    case gross
    case net
    case grossWithRealEstate
    case netWithRealEstate

    public var id: String { rawValue }

    /// - Parameter besideRealEstate: the figures including real estate are shown too, so the two others say that they
    ///   leave it out.
    func label(besideRealEstate: Bool) -> String {
        switch self {
        case .gross: besideRealEstate ? "Gross excl. real estate" : "Gross worth"
        case .net: besideRealEstate ? "Net excl. real estate" : "Net worth excl. mortgage"
        case .grossWithRealEstate: "Gross incl. real estate"
        case .netWithRealEstate: "Net incl. real estate"
        }
    }

    /// What stands in while this figure is not shown (no property any more): the same without real estate.
    fileprivate var fallback: WorthFigure {
        switch self {
        case .gross, .grossWithRealEstate: .gross
        case .net, .netWithRealEstate: .net
        }
    }
}

/// Which figure the worth tile shows large, kept after a relaunch. A display choice, no bank data: in
/// `UserDefaults.standard`, read and written by the app's `WorthTile` through `@AppStorage`, so the summary and the All
/// tab of the accounts follow the same choice live (#140).
public enum WorthTilePreference {
    /// Holds a `WorthFigure.rawValue`. Never renamed once released.
    public static let key = "summary.worthFigure"
    /// The Bool of the two-figure tile (#132): true for the net worth. Read while nothing is stored under `key`, never
    /// written again.
    public static let legacyKey = "summary.worthNetFirst"

    /// - Parameter stored: empty, or a value of a later version, when there is no choice this one knows.
    public static func figure(stored: String, legacyNetFirst: Bool) -> WorthFigure {
        WorthFigure(rawValue: stored) ?? (legacyNetFirst ? .net : .gross)
    }
}

/// What the worth tile shows: one figure large, all the others smaller (#168).
public struct WorthTileContent: Equatable, Sendable {
    public struct Item: Equatable, Sendable, Identifiable {
        public let figure: WorthFigure
        public let label: String
        /// One per currency.
        public let totals: [SummaryPresentation.Total]
        public var id: WorthFigure { figure }
        fileprivate var spoken: String { "\(label): \(totals.map(\.text).joined(separator: ", "))" }
    }

    public let large: Item
    /// The other figures, always in the order of `WorthFigure`, so that a tap moves the size and not the list.
    public let others: [Item]
    /// The figure the next tap makes large; the first one after the last.
    public let next: WorthFigure

    /// nil without a figure to show (only the backend's total is known).
    /// - Parameter chosen: the stored choice; while it is not among the figures shown, the same without real estate.
    public init?(worth: [SummaryPresentation.Worth], chosen: WorthFigure) {
        guard !worth.isEmpty else { return nil }
        let shown = WorthFigure.allCases.filter { figure in worth.allSatisfy { $0[figure] != nil } }
        let current = shown.contains(chosen) ? chosen : chosen.fallback
        guard let index = shown.firstIndex(of: current) else { return nil }
        let items = shown.map { figure in
            Item(
                figure: figure, label: figure.label(besideRealEstate: shown.contains(.grossWithRealEstate)),
                totals: worth.compactMap { $0[figure] })
        }
        large = items[index]
        others = items.filter { $0.figure != current }
        next = shown[(index + 1) % shown.count]
    }

    /// Every figure with its label, the large one first.
    public var accessibilityLabel: String { ([large] + others).map(\.spoken).joined(separator: ". ") }
}
