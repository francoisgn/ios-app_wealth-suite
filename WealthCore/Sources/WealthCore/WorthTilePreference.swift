import Foundation

/// Which figure the summary tile shows large (#132, decision of 2026-12-18, Q3: kept after a relaunch): the gross
/// worth by default, the net worth excluding mortgages once the user tapped. A display choice, no bank data: kept in
/// `UserDefaults`.
public struct WorthTilePreference: Sendable {
    /// Also read by the app's tile through `@AppStorage`, so the summary and the All tab of the accounts follow the
    /// same choice live (#140).
    public static let key = "summary.worthNetFirst"
    nonisolated(unsafe) private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// True when the net worth is the large figure.
    public var netFirst: Bool { defaults.bool(forKey: Self.key) }

    /// Keeps the order shown on screen: the caller passes the state it displays, so the stored value cannot drift
    /// from it (no flip of whatever was stored).
    public func set(netFirst: Bool) { defaults.set(netFirst, forKey: Self.key) }
}
