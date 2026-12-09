import Foundation

/// The order the user gave to the account groups and to the accounts inside each group (#36). It is user data:
/// kept on the phone, never recomputed from the backend. Everything is optional on read, and keys and group names
/// this version does not know are carried through untouched, so a save by an older or newer version never loses
/// what it did not understand (docs: CONVENTIONS.md › Persistence).
///
/// Groups are stored by raw name (`AccountGroup.rawValue`), not as the enum, for that reason. A group or an account
/// missing from the order simply follows in the default order (`AccountsPresentation`).
public struct AccountOrder: Codable, Equatable, Sendable {
    /// Group names, first to last.
    public var groups: [String]
    /// Account ids per group name, first to last.
    public var accounts: [String: [Int]]

    public init(groups: [String] = [], accounts: [String: [Int]] = [:]) {
        self.groups = groups
        self.accounts = accounts
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = try c.decodeIfPresent([String].self, forKey: .groups) ?? []
        accounts = try c.decodeIfPresent([String: [Int]].self, forKey: .accounts) ?? [:]
    }

    enum CodingKeys: String, CodingKey { case groups, accounts }

    /// `array` after moving the elements at `offsets` to `toOffset` (an index of the array before the move), the
    /// same contract as SwiftUI's `move(fromOffsets:toOffset:)`; offsets out of range are ignored.
    static func moved<T>(_ array: [T], fromOffsets offsets: IndexSet, toOffset: Int) -> [T] {
        let valid = offsets.filter { array.indices.contains($0) }
        guard !valid.isEmpty else { return array }
        let moving = valid.map { array[$0] }
        let destination = min(max(toOffset, 0), array.count)
        let before = valid.filter { $0 < destination }.count
        var rest = array
        for index in valid.reversed() { rest.remove(at: index) }
        rest.insert(contentsOf: moving, at: destination - before)
        return rest
    }
}

/// Outcome of reading the saved order. A failed read is never a "nothing saved": the caller must not write over
/// data it could not read.
public enum AccountOrderLoad: Equatable, Sendable {
    /// Nothing was ever saved.
    case absent
    case stored(AccountOrder)
    /// The file exists and its bytes are not an order this version can read. It is kept aside by the next `save`.
    case corrupt
    /// The file exists and could not be read (phone locked, I/O error). Never overwritten: `save` refuses.
    case unavailable
}

public protocol AccountOrderStore: Sendable {
    func load() -> AccountOrderLoad
    /// - Returns: whether the order is now on disk.
    func save(_ order: AccountOrder) -> Bool
}

/// One JSON file, written with complete Data Protection and excluded from backups on iOS (it is small user data,
/// not a cache: it goes only with the certificate, `clear()`).
///
/// - A missing file is `absent`.
/// - A file that exists but cannot be read is `unavailable`: `save` returns false and leaves it alone.
/// - A file that reads but does not decode is `corrupt`: the next `save` first moves it to
///   `account-order.corrupt-<n>.json`, so a bug in a decoder never destroys what the user set up.
public struct FileAccountOrderStore: AccountOrderStore {
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("account-order.json")
    }

    public func load() -> AccountOrderLoad {
        let manager = FileManager.default
        guard manager.fileExists(atPath: fileURL.path) else { return .absent }
        guard let data = try? Data(contentsOf: fileURL) else { return .unavailable }
        guard let order = try? JSONDecoder().decode(AccountOrder.self, from: data) else { return .corrupt }
        return .stored(order)
    }

    public func save(_ order: AccountOrder) -> Bool {
        let manager = FileManager.default
        switch load() {
        case .unavailable: return false
        case .corrupt: guard keepCorruptFileAside() else { return false }
        case .absent, .stored: break
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(order) else { return false }
        try? manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
            guard (try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])) != nil else {
                return false
            }
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            return true
        #else
            return (try? data.write(to: fileURL, options: .atomic)) != nil
        #endif
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func keepCorruptFileAside() -> Bool {
        let manager = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        for n in 1...20 {
            let aside = directory.appendingPathComponent("account-order.corrupt-\(n).json")
            if !manager.fileExists(atPath: aside.path) {
                return (try? manager.moveItem(at: fileURL, to: aside)) != nil
            }
        }
        return false
    }
}
