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
        #expect(full == AccountOrder(groups: ["credit"], accounts: ["current": [2, 1]]))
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
