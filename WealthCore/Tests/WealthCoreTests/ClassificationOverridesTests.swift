import Foundation
import Testing

@testable import WealthCore

private func decode(_ json: String) throws -> ClassificationOverrides {
    try JSONDecoder().decode(ClassificationOverrides.self, from: Data(json.utf8))
}

private func object(_ overrides: ClassificationOverrides) throws -> [String: [String: String]] {
    let data = try JSONEncoder().encode(overrides)
    let any = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    return any.compactMapValues { $0 as? [String: String] }
}

@Suite("Classification overrides: what is written on the phone")
struct ClassificationOverridesTests {
    @Test("the written form: a version and three maps of raw values keyed by id")
    func writtenForm() throws {
        var overrides = ClassificationOverrides()
        overrides.setEnvelope(.pea, forAccount: 12)
        overrides.setAssetClass(.euroFund, forInvestment: 501)
        overrides.setAssetClass(.other, forAccount: 14)
        let data = try JSONEncoder().encode(overrides)
        let any = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(any["version"] as? Int == 1)
        #expect(Set(any.keys) == ["version", "envelopes", "assetClasses", "accountAssetClasses"])
        #expect(
            try object(overrides) == [
                "envelopes": ["12": "pea"], "assetClasses": ["501": "euroFund"], "accountAssetClasses": ["14": "other"],
            ])
        #expect(try decode(String(decoding: data, as: UTF8.self)) == overrides)
    }

    @Test("a file of version 1 stays readable: this exact text is what version 1 writes")
    func version1() throws {
        let overrides = try decode(
            #"{"version":1,"envelopes":{"12":"pea"},"assetClasses":{"501":"euroFund"},"accountAssetClasses":{"14":"other"}}"#
        )
        #expect(overrides.envelope(ofAccount: 12) == .pea)
        #expect(overrides.assetClass(ofInvestment: 501) == .euroFund)
        #expect(overrides.assetClass(ofAccount: 14) == .other)
        #expect(overrides.envelope(ofAccount: 13) == nil && overrides.assetClass(ofInvestment: 12) == nil)
    }

    @Test(
        "missing keys, keys of another type and unknown keys are tolerated",
        arguments: [
            "{}",
            #"{"version": 1}"#,
            #"{"envelopes": [1, 2], "assetClasses": "x", "accountAssetClasses": null}"#,
            #"{"version": "seven", "envelopes": {}, "somethingNew": {"a": 1}}"#,
        ])
    func tolerant(_ json: String) throws {
        #expect(try decode(json) == ClassificationOverrides())
    }

    @Test("one unreadable map does not lose the others")
    func partial() throws {
        let overrides = try decode(#"{"envelopes": 3, "assetClasses": {"501": "bonds"}}"#)
        #expect(overrides.assetClass(ofInvestment: 501) == .bonds)
    }

    @Test("one entry that is not text does not lose the other entries of its map")
    func partialMap() throws {
        let overrides = try decode(#"{"envelopes": {"1": "pea", "2": null, "3": 7, "4": "debts"}}"#)
        #expect(overrides.envelope(ofAccount: 1) == .pea && overrides.envelope(ofAccount: 4) == .debts)
        #expect(overrides.envelope(ofAccount: 2) == nil && overrides.envelope(ofAccount: 3) == nil)
    }

    @Test("this version always writes its own version number, whatever it read")
    func writtenVersion() throws {
        let overrides = try decode(#"{"version": 2, "envelopes": {"1": "pea"}, "somethingNew": {"a": "b"}}"#)
        let data = try JSONEncoder().encode(overrides)
        let any = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(any["version"] as? Int == 1 && any["somethingNew"] == nil)
    }

    @Test("a value written by a later version is ignored, and still there after the next save")
    func unknownValues() throws {
        var overrides = try decode(
            #"{"version": 2, "envelopes": {"12": "tontine", "13": "pea"}, "assetClasses": {"501": "art", "x": "cash"}}"#
        )
        #expect(overrides.envelope(ofAccount: 12) == nil && overrides.envelope(ofAccount: 13) == .pea)
        #expect(overrides.assetClass(ofInvestment: 501) == nil)
        overrides.setAssetClass(.cash, forInvestment: 502)
        let written = try object(overrides)
        #expect(written["envelopes"] == ["12": "tontine", "13": "pea"])
        #expect(written["assetClasses"] == ["501": "art", "x": "cash", "502": "cash"])
        // Replacing or removing an unknown value works like any other.
        overrides.setEnvelope(.retirement, forAccount: 12)
        overrides.setAssetClass(nil, forInvestment: 501)
        #expect(overrides.envelope(ofAccount: 12) == .retirement)
        #expect(try object(overrides)["assetClasses"] == ["x": "cash", "502": "cash"])
    }
}

@Suite("Classification store: one JSON file")
struct FileClassificationStoreTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("wealthcore-tests-\(UUID().uuidString)")
    }

    @Test("nothing saved yet: no override")
    func missing() {
        #expect(FileClassificationStore(directory: directory()).load() == ClassificationOverrides())
    }

    @Test("saved overrides come back, the directory is created")
    func roundTrip() throws {
        let dir = directory().appendingPathComponent("nested")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let store = FileClassificationStore(directory: dir)
        var overrides = ClassificationOverrides()
        overrides.setEnvelope(.lifeInsurance, forAccount: 4)
        overrides.setAssetClass(.bonds, forInvestment: 42)
        #expect(store.save(overrides))
        #expect(FileClassificationStore(directory: dir).load() == overrides)
        #expect(store.fileURL.lastPathComponent == "classification-overrides.json")
    }

    @Test("an unreadable file is set aside, not destroyed, and the store starts empty")
    func corrupt() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = FileClassificationStore(directory: dir)
        try Data("not json {".utf8).write(to: store.fileURL)
        #expect(store.load() == ClassificationOverrides())
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        let aside = dir.appendingPathComponent("classification-overrides.unreadable-1.json")
        #expect(try Data(contentsOf: aside) == Data("not json {".utf8))
        // The next save works.
        var overrides = ClassificationOverrides()
        overrides.setEnvelope(.pea, forAccount: 1)
        #expect(store.save(overrides) && store.load() == overrides)
    }

    @Test("a second unreadable file is set aside next to the first one, which stays")
    func corruptTwice() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = FileClassificationStore(directory: dir)
        try Data("first {".utf8).write(to: store.fileURL)
        #expect(store.load() == ClassificationOverrides())
        try Data("second {".utf8).write(to: store.fileURL)
        #expect(store.load() == ClassificationOverrides())
        let first = dir.appendingPathComponent("classification-overrides.unreadable-1.json")
        let second = dir.appendingPathComponent("classification-overrides.unreadable-2.json")
        #expect(try Data(contentsOf: first) == Data("first {".utf8))
        #expect(try Data(contentsOf: second) == Data("second {".utf8))
    }

    @Test("an unreadable file that cannot be set aside stays where it is: the store says it could not read")
    func corruptAndNotSetAside() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = FileClassificationStore(directory: dir)
        // Every aside name is taken: the move has nowhere to go.
        for n in 1...20 {
            try Data("old \(n)".utf8).write(
                to: dir.appendingPathComponent("classification-overrides.unreadable-\(n).json"))
        }
        try Data("not json {".utf8).write(to: store.fileURL)
        // Not "no override": a caller that saved now would write over the user's file.
        #expect(store.load() == nil)
        #expect(try Data(contentsOf: store.fileURL) == Data("not json {".utf8))
        for n in 1...20 {
            let aside = dir.appendingPathComponent("classification-overrides.unreadable-\(n).json")
            #expect(try Data(contentsOf: aside) == Data("old \(n)".utf8))
        }
    }

    // A root user ignores directory permissions: the move would succeed, so the test is skipped there.
    @Test(
        "a free aside name but a move that fails leaves the file in place: the store says it could not read",
        .enabled(if: geteuid() != 0))
    func corruptAndMoveFails() throws {
        let dir = directory()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = FileClassificationStore(directory: dir)
        try Data("not json {".utf8).write(to: store.fileURL)
        // The directory cannot be written: "unreadable-1" is free, but renaming into it fails.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        // Not "no override": a caller that saved now would write over the user's file.
        #expect(store.load() == nil)
        let aside = dir.appendingPathComponent("classification-overrides.unreadable-1.json")
        #expect(!FileManager.default.fileExists(atPath: aside.path))
        #expect(try Data(contentsOf: store.fileURL) == Data("not json {".utf8))
    }

    @Test("a file that exists and cannot be read is not 'no override': the store says it could not read")
    func unreadable() throws {
        // A directory where the file should be: it exists, and reading it fails.
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileClassificationStore(directory: dir)
        try FileManager.default.createDirectory(at: store.fileURL, withIntermediateDirectories: true)
        #expect(store.load() == nil)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("a save that cannot be written says so")
    func unwritable() throws {
        // The "directory" is a file: nothing can be created under it.
        let file = directory()
        defer { try? FileManager.default.removeItem(at: file) }
        try Data().write(to: file)
        #expect(!FileClassificationStore(directory: file.appendingPathComponent("sub")).save(ClassificationOverrides()))
    }
}
