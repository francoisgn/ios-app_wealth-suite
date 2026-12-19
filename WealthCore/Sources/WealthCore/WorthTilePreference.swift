/// Which figure the summary tile shows large (#132, decision of 2026-12-18, Q3: kept after a relaunch): the gross
/// worth by default, the net worth excluding mortgages once the user tapped. A display choice, no bank data: a Bool
/// in `UserDefaults.standard`, read and written by the app's `WorthTile` through `@AppStorage`, so the summary and
/// the All tab of the accounts follow the same choice live (#140).
public enum WorthTilePreference {
    /// Never renamed once released: the choice already stored is read under it.
    public static let key = "summary.worthNetFirst"
}
