import Foundation

/// Which figure the summary tile shows large (#132, decision of 2026-12-18, Q3: kept after a relaunch): the gross
/// worth by default, the net worth excluding mortgages once the user tapped. A display choice, no bank data: kept in
/// `UserDefaults`.
public struct WorthTilePreference: Sendable {
    static let key = "summary.worthNetFirst"
    nonisolated(unsafe) private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// True when the net worth is the large figure.
    public var netFirst: Bool { defaults.bool(forKey: Self.key) }

    /// Swaps the two figures and keeps the choice.
    public func toggle() { defaults.set(!netFirst, forKey: Self.key) }
}
