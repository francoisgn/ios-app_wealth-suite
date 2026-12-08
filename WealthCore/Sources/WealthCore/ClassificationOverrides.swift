import Foundation

/// The user's corrections to the default classification (#25): the envelope of an account, the asset class of a
/// position, the asset class of an account without positions. Kept on the phone (`FileClassificationStore`); synced
/// through the backend's write API later (backend #11).
///
/// Written form, version 1 (a published version's file stays readable by every later one):
/// `{"version": 1, "envelopes": {"<account id>": "<Envelope raw value>"},
///   "assetClasses": {"<investment id>": "<AssetClass raw value>"},
///   "accountAssetClasses": {"<account id>": "<AssetClass raw value>"}}`.
/// Reading is tolerant: a missing or unreadable map is empty, unknown keys are ignored. Values are kept as text, so
/// a value this version does not know (written by a later one) is ignored when classifying and still there after
/// the next save. An override for an account or a position that no longer exists stays stored and has no effect.
public struct ClassificationOverrides: Codable, Equatable, Sendable {
    static let currentVersion = 1

    private var version: Int
    private var envelopes: [String: String]
    private var assetClasses: [String: String]
    private var accountAssetClasses: [String: String]

    public init() {
        version = Self.currentVersion
        envelopes = [:]
        assetClasses = [:]
        accountAssetClasses = [:]
    }

    enum CodingKeys: String, CodingKey {
        case version, envelopes, assetClasses, accountAssetClasses
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A file of a later version keeps its number when this version writes it back.
        version = max((try? c.decodeIfPresent(Int.self, forKey: .version)) ?? Self.currentVersion, Self.currentVersion)
        envelopes = (try? c.decodeIfPresent([String: String].self, forKey: .envelopes)) ?? [:]
        assetClasses = (try? c.decodeIfPresent([String: String].self, forKey: .assetClasses)) ?? [:]
        accountAssetClasses = (try? c.decodeIfPresent([String: String].self, forKey: .accountAssetClasses)) ?? [:]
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

public protocol ClassificationStore: Sendable {
    func load() -> ClassificationOverrides
    /// - Returns: false when the overrides could not be written.
    func save(_ overrides: ClassificationOverrides) -> Bool
}

/// One JSON file. Unlike a cache it holds the user's own input: it is part of the backups, and a file that cannot
/// be read is renamed (`classification-overrides.unreadable.json`), never deleted. It holds ids and class names, no
/// amount. On iOS it is protected until the first unlock after a restart, not "complete": a file that is unreadable
/// while the phone is locked would load as "no override", and the next save would then erase the user's choices.
public struct FileClassificationStore: ClassificationStore {
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("classification-overrides.json")
    }

    public func load() -> ClassificationOverrides {
        guard let data = try? Data(contentsOf: fileURL) else { return ClassificationOverrides() }
        guard let overrides = try? JSONDecoder().decode(ClassificationOverrides.self, from: data) else {
            let aside = fileURL.deletingLastPathComponent()
                .appendingPathComponent("classification-overrides.unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            return ClassificationOverrides()
        }
        return overrides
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
