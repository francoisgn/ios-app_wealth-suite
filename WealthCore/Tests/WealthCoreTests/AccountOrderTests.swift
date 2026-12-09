import Foundation
import Testing

@testable import WealthCore

@Suite struct AccountOrderTests {
    @Test func movesAreSwiftUiMoves() {
        #expect(AccountOrder.moved([1, 2, 3, 4], fromOffsets: [0], toOffset: 3) == [2, 3, 1, 4])
        #expect(AccountOrder.moved([1, 2, 3, 4], fromOffsets: [3], toOffset: 0) == [4, 1, 2, 3])
        #expect(AccountOrder.moved([1, 2, 3, 4], fromOffsets: [1, 2], toOffset: 4) == [1, 4, 2, 3])
        #expect(AccountOrder.moved([1, 2, 3], fromOffsets: [1], toOffset: 1) == [1, 2, 3])
        #expect(AccountOrder.moved([1, 2, 3], fromOffsets: [9], toOffset: 0) == [1, 2, 3])
    }

    @Test func decodesTolerantlyFromAnyOlderOrPartialShape() throws {
        let empty = try JSONDecoder().decode(AccountOrder.self, from: Data("{}".utf8))
        #expect(empty == AccountOrder())
        let full = try JSONDecoder().decode(
            AccountOrder.self,
            from: Data(#"{"groups": ["credit"], "accounts": {"current": [2, 1]}, "added_later": 1}"#.utf8))
        #expect(full.groups == ["credit"])
        #expect(full.accounts == ["current": [2, 1]])
        #expect(full.unknownKeys == ["added_later": .integer(1)])
    }

    @Test func oneBadEntryDoesNotLoseTheRest() throws {
        let json =
            #"{"groups": ["credit", 3, null, "savings"], "accounts": {"savings": [1, null, "x", 2], "current": "oops", "credit": [5]}}"#
        let order = try JSONDecoder().decode(AccountOrder.self, from: Data(json.utf8))
        #expect(order.groups == ["credit", "savings"])
        #expect(order.accounts == ["savings": [1, 2], "credit": [5]])
    }

    @Test func wrongTypeOfTopLevelFieldIsAnEmptyFieldNotAFailure() throws {
        let order = try JSONDecoder().decode(
            AccountOrder.self, from: Data(#"{"groups": "oops", "accounts": [1, 2]}"#.utf8))
        #expect(order == AccountOrder())
    }

    @Test func unknownTopLevelKeysSurviveASave() throws {
        let json = #"{"groups": ["credit"], "version": 2, "hidden": {"a": [1, 2.5, null, true, "x"]}}"#
        var order = try JSONDecoder().decode(AccountOrder.self, from: Data(json.utf8))
        order.groups = ["savings"]
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(order)) as? [String: Any]
        #expect(saved?["groups"] as? [String] == ["savings"])
        #expect(saved?["version"] as? Int == 2)
        let hidden = saved?["hidden"] as? [String: Any]
        let values = hidden?["a"] as? [Any]
        #expect(values?.count == 5)
        #expect(values?[1] as? Double == 2.5)
        #expect(values?[2] is NSNull)
        #expect(values?[4] as? String == "x")
    }

    @Test func storeKeepsUnknownKeysAcrossLoadAndSave() throws {
        let store = FileAccountOrderStore(directory: try temporaryDirectory())
        try Data(#"{"groups": ["credit"], "version": 2}"#.utf8).write(to: store.fileURL)
        guard case .stored(var order) = store.load() else {
            Issue.record("not stored")
            return
        }
        order.groups = ["savings"]
        #expect(store.save(order))
        let text = String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self)
        #expect(text.contains(#""version":2"#))
    }

    @Test func encodeThenDecodeKeepsEverything() throws {
        let order = AccountOrder(
            groups: ["credit", "future_group"], accounts: ["current": [2, 1], "future_group": [5]])
        let back = try JSONDecoder().decode(AccountOrder.self, from: JSONEncoder().encode(order))
        #expect(back == order)
    }
}

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("account-order-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct FileAccountOrderStoreTests {
    @Test func missingFileIsAbsent() throws {
        let store = FileAccountOrderStore(directory: try temporaryDirectory())
        #expect(store.load() == .absent)
    }

    @Test func savedOrderComesBack() throws {
        let store = FileAccountOrderStore(directory: try temporaryDirectory())
        let order = AccountOrder(groups: ["credit"], accounts: ["current": [2, 1]])
        #expect(store.save(order))
        #expect(store.load() == .stored(order))
    }

    @Test func corruptFileIsKeptAsideNotErasedAndSavingThenWorks() throws {
        let directory = try temporaryDirectory()
        let store = FileAccountOrderStore(directory: directory)
        try Data("not json {".utf8).write(to: store.fileURL)
        #expect(store.load() == .corrupt)
        // The bytes are still there for a repair, and a save does not destroy them.
        #expect(store.save(AccountOrder(groups: ["credit"])))
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter {
            $0.hasPrefix("account-order.corrupt")
        }
        #expect(kept.count == 1)
        let bytes = try Data(contentsOf: directory.appendingPathComponent(kept[0]))
        #expect(String(decoding: bytes, as: UTF8.self) == "not json {")
        #expect(store.load() == .stored(AccountOrder(groups: ["credit"])))
    }

    @Test func fileThatCannotBeReadIsUnavailableAndIsNotOverwritten() throws {
        let directory = try temporaryDirectory()
        let store = FileAccountOrderStore(directory: directory)
        #expect(store.save(AccountOrder(groups: ["credit"])))
        // A directory where the file should be: it exists but cannot be read as data (stands for a locked file).
        try FileManager.default.removeItem(at: store.fileURL)
        try FileManager.default.createDirectory(at: store.fileURL, withIntermediateDirectories: true)
        #expect(store.load() == .unavailable)
        #expect(!store.save(AccountOrder(groups: ["savings"])))
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }

    @Test func clearRemovesTheOrder() throws {
        let store = FileAccountOrderStore(directory: try temporaryDirectory())
        _ = store.save(AccountOrder(groups: ["credit"]))
        store.clear()
        #expect(store.load() == .absent)
    }
}
