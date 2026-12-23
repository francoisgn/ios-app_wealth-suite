import Foundation

/// The user's corrections to the default classification (#25): the envelope of an account, the asset class of a
/// position, the asset class of an account without positions. Kept on the phone (`FileClassificationStore`); synced
/// through the backend's write API later (backend #11).
///
/// Written form, version 1 (a published version's file stays readable by every later one):
/// `{"version": 1, "envelopes": {"<account id>": "<Envelope raw value>"},
///   "assetClasses": {"<investment id>": "<AssetClass raw value>"},
///   "accountAssetClasses": {"<account id>": "<AssetClass raw value>"}}`.
/// Reading is tolerant: a missing or unreadable map is empty, an entry that is not text is skipped, unknown keys are
/// ignored. Values are kept as text, so a value this version does not know (written by a later one) is ignored when
/// classifying and still there after the next save. This version always writes `"version": 1`: it writes only the
/// three maps it knows, so it must not pass its file off as a later version's. An override for an account or a position that no longer exists stays stored and has no effect.
public struct ClassificationOverrides: Codable, Equatable, Sendable {
    static let currentVersion = 1

    private var envelopes: [String: String]
    private var assetClasses: [String: String]
    private var accountAssetClasses: [String: String]

    public init() {
        envelopes = [:]
        assetClasses = [:]
        accountAssetClasses = [:]
    }

    enum CodingKeys: String, CodingKey {
        case version, envelopes, assetClasses, accountAssetClasses
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        envelopes = Self.map(c, .envelopes)
        assetClasses = Self.map(c, .assetClasses)
        accountAssetClasses = Self.map(c, .accountAssetClasses)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(envelopes, forKey: .envelopes)
        try c.encode(assetClasses, forKey: .assetClasses)
        try c.encode(accountAssetClasses, forKey: .accountAssetClasses)
    }

    /// A text value, or nothing for any other JSON value: one odd entry must not lose its whole map.
    private struct LenientText: Decodable {
        let text: String?
        init(from decoder: any Decoder) throws {
            text = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    private static func map(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [String: String] {
        ((try? c.decodeIfPresent([String: LenientText].self, forKey: key)) ?? [:]).compactMapValues(\.text)
    }

    /// The envelope the user chose for this account, if any.
    public func envelope(ofAccount id: Int) -> Envelope? {
        envelopes[String(id)].flatMap(Envelope.init(rawValue:))
    }

    /// The asset class the user chose for this position (`Investment.id`), if any.
    public func assetClass(ofInvestment id: Int) -> AssetClass? {
        assetClasses[String(id)].flatMap(AssetClass.init(rawValue:))
    }

    /// The asset class the user chose for this account as a whole (an account without positions), if any.
    public func assetClass(ofAccount id: Int) -> AssetClass? {
        accountAssetClasses[String(id)].flatMap(AssetClass.init(rawValue:))
    }

    /// - Parameter envelope: nil removes the override (back to the default).
    public mutating func setEnvelope(_ envelope: Envelope?, forAccount id: Int) {
        envelopes[String(id)] = envelope?.rawValue
    }

    public mutating func setAssetClass(_ assetClass: AssetClass?, forInvestment id: Int) {
        assetClasses[String(id)] = assetClass?.rawValue
    }

    public mutating func setAssetClass(_ assetClass: AssetClass?, forAccount id: Int) {
        accountAssetClasses[String(id)] = assetClass?.rawValue
    }
}

/// Effective classification: the user's override, else the default from the Powens data.
public struct Classifier: Sendable {
    public let overrides: ClassificationOverrides

    public init(overrides: ClassificationOverrides) {
        self.overrides = overrides
    }

    public func defaultEnvelope(of account: Account) -> Envelope {
        Envelope(powensType: account.type)
    }

    public func envelope(of account: Account) -> Envelope {
        overrides.envelope(ofAccount: account.id) ?? defaultEnvelope(of: account)
    }

    /// Default class of a position: its Powens category when it has one (an unknown category is to classify: the
    /// envelope is not a better guess than the user), else the default of its account's envelope, else to classify.
    /// - Parameter envelope: the effective envelope of the position's account.
    public func defaultAssetClass(of investment: Investment, in envelope: Envelope) -> AssetClass {
        AssetClass(category: investment.assetCategory) ?? envelope.defaultAssetClass ?? .toClassify
    }

    public func assetClass(of investment: Investment, in envelope: Envelope) -> AssetClass {
        overrides.assetClass(ofInvestment: investment.id) ?? defaultAssetClass(of: investment, in: envelope)
    }

    /// Class of an account without positions, counted as one line.
    public func assetClass(ofAccountWithoutPositions id: Int, in envelope: Envelope) -> AssetClass {
        overrides.assetClass(ofAccount: id) ?? envelope.defaultAssetClass ?? .toClassify
    }
}

/// What reading the stored overrides gave.
public enum ClassificationRead: Equatable, Sendable {
    /// The stored overrides; none stored yet gives empty ones.
    case stored(ClassificationOverrides)
    /// What was stored cannot be decoded and was renamed: the store is free again, the earlier choices are not applied.
    case setAside
    /// Something is stored and could not be read: the caller must not save over it.
    case unreadable
}

public protocol ClassificationStore: Sendable {
    /// The stored overrides; none stored yet gives empty overrides.
    /// - Returns: nil when something is stored and could not be read (I/O error, protected data not available yet):
    ///   the caller must not save over it.
    func load() -> ClassificationOverrides?
    /// `load`, telling a file that was set aside from no file at all.
    func read() -> ClassificationRead
    /// - Returns: false when the overrides could not be written.
    func save(_ overrides: ClassificationOverrides) -> Bool
}

extension ClassificationStore {
    public func read() -> ClassificationRead { load().map { .stored($0) } ?? .unreadable }
}

/// One JSON file. Unlike a cache it holds the user's own input: it is part of the backups, and a file that cannot
/// be decoded is renamed (`classification-overrides.unreadable-1.json`, then `-2`…: an earlier one is never
/// replaced), never deleted. A file that cannot be read at all, or that cannot be decoded and could not be renamed,
/// is left alone and `load` answers nil, so that nothing is saved over it. It holds ids and class names, no
/// amount. On iOS it is protected until the first unlock after a restart, not "complete": a file that is unreadable
/// while the phone is locked would load as "no override", and the next save would then erase the user's choices.
public struct FileClassificationStore: ClassificationStore {
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("classification-overrides.json")
    }

    public func load() -> ClassificationOverrides? {
        switch read() {
        case .stored(let overrides): overrides
        case .setAside: ClassificationOverrides()
        case .unreadable: nil
        }
    }

    public func read() -> ClassificationRead {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .stored(ClassificationOverrides()) }
        guard let data = try? Data(contentsOf: fileURL) else { return .unreadable }
        guard let overrides = try? JSONDecoder().decode(ClassificationOverrides.self, from: data) else {
            return keepUnreadableFileAside() ? .setAside : .unreadable
        }
        return .stored(overrides)
    }

    /// Same rule as `FileAccountOrderStore.keepCorruptFileAside`: the first free numbered name, and false when the
    /// file is still in place (no free name, or the move failed).
    private func keepUnreadableFileAside() -> Bool {
        let manager = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        for n in 1...20 {
            let aside = directory.appendingPathComponent("classification-overrides.unreadable-\(n).json")
            if !manager.fileExists(atPath: aside.path) {
                return (try? manager.moveItem(at: fileURL, to: aside)) != nil
            }
        }
        return false
    }

    public func save(_ overrides: ClassificationOverrides) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(overrides) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(iOS)
                try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
                try data.write(to: fileURL, options: .atomic)
            #endif
            return true
        } catch {
            return false
        }
    }
}

/// A store that lives as long as the process: tests, previews and the synthetic data of Debug builds.
public final class InMemoryClassificationStore: ClassificationStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: ClassificationOverrides

    public init(_ value: ClassificationOverrides = ClassificationOverrides()) {
        self.value = value
    }

    public func load() -> ClassificationOverrides? { lock.withLock { value } }

    public func save(_ overrides: ClassificationOverrides) -> Bool {
        lock.withLock { value = overrides }
        return true
    }
}
