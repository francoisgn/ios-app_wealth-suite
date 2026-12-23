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
            "account-order.corrupt-2.json", "transaction-mirror.json", "user-data.json", "edit-queue.json",
            "edit-queue.unreadable-1.json", "spending-scope.json",
        ]
        for name in names { try Data("x".utf8).write(to: directory.appendingPathComponent(name)) }
        try Data("keep".utf8).write(to: directory.appendingPathComponent("unrelated.txt"))
        OnDeviceBankData.wipe(in: directory)
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(left == ["unrelated.txt"])
    }

    @Test("an order saved through FileAccountOrderStore reads as absent after the wipe")
    func wipeRemovesOrderSavedByTheStore() throws {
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

    @Test("wipeBackendData (new address) removes what the backend gave, keeps the account order and the edits to hold")
    func wipeBackendData() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "agent-setup5-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let names = [
            "summary-cache.json", "balance-history.json", "account-order.json", "account-order.corrupt-1.json",
            "user-data.json", "edit-queue.json",
        ]
        for name in names { try Data("x".utf8).write(to: directory.appendingPathComponent(name)) }
        OnDeviceBankData.wipeBackendData(in: directory)
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(left == ["account-order.corrupt-1.json", "account-order.json", "edit-queue.json"])
    }

    /// The unsent edits stay on the phone after an address change, held for the address they were made for.
    @MainActor
    @Test("after a new address, the unsent edits are on the phone and never reach the new backend on their own")
    func editsAfterANewAddress() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("address-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        func model(_ transport: UserDataTransport, _ address: String) -> UserDataModel {
            UserDataModel(
                client: transport.client(address), store: FileUserDataStore(directory: directory),
                queueStore: FileEditQueueStore(directory: directory))
        }
        let first = UserDataTransport()
        first.editsError = .unreachable
        let old = model(first, "https://a.example.com")
        old.enqueue([loanTypeEdit("e1", "mortgage")])
        await old.finishSync()
        OnDeviceBankData.wipeBackendData(in: directory)
        let second = UserDataTransport()
        let new = model(second, "https://b.example.com")
        await new.sync()
        #expect(second.sentBatches.isEmpty && new.heldCount == 1 && new.rows.isEmpty)
        // and they go with the certificate
        OnDeviceBankData.wipe(in: directory)
        #expect(model(second, "https://b.example.com").heldCount == 0)
    }

    /// #32, criterion 5: the corrections are the user's input, not bank data.
    @Test("neither wipe touches the classification, nor its unreadable copy; both remove the stored history")
    func classificationStays() throws {
        for wipe in [OnDeviceBankData.wipe(in:), OnDeviceBankData.wipeBackendData(in:)] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                "agent-entries-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            var overrides = ClassificationOverrides()
            overrides.setEnvelope(.pea, forAccount: 3)
            let classification = FileClassificationStore(directory: directory)
            #expect(classification.save(overrides))
            let aside = directory.appendingPathComponent("classification-overrides.unreadable-1.json")
            try Data("x".utf8).write(to: aside)
            let history = FileBalanceHistoryStore(directory: directory)
            history.save(
                StoredBalanceHistory(cursor: 1, rows: [observation(1, at: "2026-12-01T08:00:00+00:00", 1)]))
            #expect(history.load().cursor == 1)
            wipe(directory)
            #expect(classification.load() == overrides)
            #expect(FileManager.default.fileExists(atPath: aside.path))
            #expect(!FileManager.default.fileExists(atPath: history.fileURL.path))
        }
    }

    @Test("wipe in a missing directory does nothing")
    func missing() {
        OnDeviceBankData.wipe(in: FileManager.default.temporaryDirectory.appendingPathComponent("agent-setup5-none"))
    }
}
