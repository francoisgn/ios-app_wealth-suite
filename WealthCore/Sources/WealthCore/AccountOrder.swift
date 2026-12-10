import Foundation

/// The order the user gave to the account groups and to the accounts inside each group (#36). It is user data:
/// kept on the phone, never recomputed from the backend. Reading is tolerant (docs: CONVENTIONS.md › Persistence):
/// - a missing or wrongly typed field reads as empty;
/// - an entry that is not a string (group) or an integer (account id) is skipped, the others are kept, so one odd
///   entry never sends the whole order to the corrupt file;
/// - a top-level key this version does not know (a later `version`, say) is kept and written back as it was.
/// An entry skipped on read is not written back: only whole unknown keys are carried through.
///
/// Groups are stored by raw name (`AccountGroup.rawValue`), not as the enum, so a group name added by a later
/// version stays in the saved order. A group or an account missing from the order simply follows in the default
/// order (`AccountsPresentation`).
public struct AccountOrder: Codable, Equatable, Sendable {
    /// Group names, first to last.
    public var groups: [String]
    /// Account ids per group name, first to last.
    public var accounts: [String: [Int]]
    /// Top-level keys of the saved file that this version does not know, written back unchanged.
    var unknownKeys: [String: JSONValue] = [:]

    public init(groups: [String] = [], accounts: [String: [Int]] = [:]) {
        self.groups = groups
        self.accounts = accounts
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let entries = (try? c.decode([JSONValue].self, forKey: AnyKey("groups"))) ?? []
        groups = entries.compactMap { if case .string(let name) = $0 { name } else { nil } }
        let lists = (try? c.decode([String: JSONValue].self, forKey: AnyKey("accounts"))) ?? [:]
        accounts = lists.compactMapValues { value in
            guard case .array(let items) = value else { return nil }
            return items.compactMap { if case .integer(let id) = $0 { id } else { nil } }
        }
        for key in c.allKeys where key.stringValue != "groups" && key.stringValue != "accounts" {
            unknownKeys[key.stringValue] = try? c.decode(JSONValue.self, forKey: key)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        for (key, value) in unknownKeys { try c.encode(value, forKey: AnyKey(key)) }
        try c.encode(groups, forKey: AnyKey("groups"))
        try c.encode(accounts, forKey: AnyKey("accounts"))
    }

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

    /// `clear()` and the `account-order.corrupt-<n>.json` copies: the whole order goes with the certificate.
    public func wipe() {
        clear()
        let directory = fileURL.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix("account-order.corrupt-") && name.hasSuffix(".json") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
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

struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ text: String) { stringValue = text }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Any JSON value, for what this version does not understand and must hand back unchanged.
enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case integer(Int)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Int.self) {
            self = .integer(value)
        } else if let value = try? c.decode(Double.self) {
            self = .number(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .integer(let value): try c.encode(value)
        case .number(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }
}
