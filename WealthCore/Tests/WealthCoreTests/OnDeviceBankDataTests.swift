import Foundation
import Testing

@testable import WealthCore

@Suite("On-device bank data")
struct OnDeviceBankDataTests {
    @Test("wipe removes the summary cache, the balance history, the account order and its corrupt copies; nothing else")
    func wipe() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "agent-setup5-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let names = [
            "summary-cache.json", "balance-history.json", "account-order.json", "account-order.corrupt-1.json",
            "account-order.corrupt-2.json",
        ]
        for name in names { try Data("x".utf8).write(to: directory.appendingPathComponent(name)) }
        try Data("keep".utf8).write(to: directory.appendingPathComponent("unrelated.txt"))
        OnDeviceBankData.wipe(in: directory)
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(left == ["unrelated.txt"])
    }

    @Test("an order saved by the production store (Application Support folder) is removed by the certificate wipe")
    func wipeRemovesSavedOrder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "agent-r0nav-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileAccountOrderStore(directory: directory)
        #expect(store.save(AccountOrder(groups: ["Savings"], accounts: ["Savings": [2, 1]])))
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        OnDeviceBankData.wipe(in: directory)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        if case .absent = store.load() {} else { Issue.record("the order should be gone") }
    }

    @Test("wipeBackendData (new address) removes the summary cache and the balance history, keeps the account order")
    func wipeBackendData() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "agent-setup5-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let names = [
            "summary-cache.json", "balance-history.json", "account-order.json", "account-order.corrupt-1.json",
        ]
        for name in names { try Data("x".utf8).write(to: directory.appendingPathComponent(name)) }
        OnDeviceBankData.wipeBackendData(in: directory)
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(left == ["account-order.corrupt-1.json", "account-order.json"])
    }

    @Test("wipe in a missing directory does nothing")
    func missing() {
        OnDeviceBankData.wipe(in: FileManager.default.temporaryDirectory.appendingPathComponent("agent-setup5-none"))
    }
}
