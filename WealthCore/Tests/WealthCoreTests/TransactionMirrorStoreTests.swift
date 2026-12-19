import Foundation
import Testing

@testable import WealthCore

/// #18 (first lot): the transaction mirror survives a relaunch, read from one file on the phone.
@Suite("Transaction mirror store (#18): the phone's copy on disk")
struct TransactionMirrorStoreTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mirror-\(UUID().uuidString)")
    }

    private func sample() -> TransactionMirror {
        TransactionMirror(
            keepFrom: LocalDay(iso: "2025-11-01"), cursor: 42,
            transactions: [
                BankTransaction(
                    id: 1, idAccount: 11, date: "2026-11-30", value: Decimal(string: "-300.25")!, wording: "RELEVE",
                    type: "summary_card", coming: false),
                BankTransaction(id: 2, idAccount: 12, date: nil, value: nil, wording: nil),
            ])
    }

    @Test("what is saved comes back: cursor, window start, every field of every transaction")
    func roundTrip() {
        let store = FileTransactionMirrorStore(directory: directory())
        #expect(store.load() == nil)
        store.save(sample())
        #expect(store.load() == sample())
    }

    @Test("a file written by this version stays readable: the saved format is pinned")
    func pinnedFormat() throws {
        let saved = #"""
            {"version": 1, "cursor": 42, "keep_from": "2025-11-01", "transactions": [
              {"id": 1, "id_account": 11, "date": "2026-11-30", "value": -300.25, "wording": "RELEVE",
               "type": "summary_card", "coming": false},
              {"id": 2, "id_account": 12}
            ]}
            """#
        let dir = directory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = FileTransactionMirrorStore(directory: dir)
        try Data(saved.utf8).write(to: store.fileURL)
        #expect(store.load() == sample())
    }

    @Test("a corrupt or unknown file is a miss and is removed: the next pull starts again from 0")
    func corrupt() throws {
        for bad in ["not json", #"{"version": 0, "cursor": 1, "transactions": []}"#, #"{"cursor": "x"}"#] {
            let dir = directory()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let store = FileTransactionMirrorStore(directory: dir)
            try Data(bad.utf8).write(to: store.fileURL)
            #expect(store.load() == nil, "\(bad)")
            #expect(!FileManager.default.fileExists(atPath: store.fileURL.path), "\(bad)")
        }
    }

    @Test("a file from a later version (app downgraded) is a miss but is kept")
    func laterVersionKept() throws {
        let dir = directory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = FileTransactionMirrorStore(directory: dir)
        try Data(#"{"version": 2, "cursor": 1, "transactions": [], "shards": 3}"#.utf8).write(to: store.fileURL)
        #expect(store.load() == nil)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("the sync time round-trips; a format-1 file without it reads as never synced (#134)")
    func syncedAt() throws {
        let store = FileTransactionMirrorStore(directory: directory())
        var mirror = TransactionMirror(cursor: 2, transactions: [])
        mirror.syncedAt = Date(timeIntervalSince1970: 1_800_000_000)
        store.save(mirror)
        #expect(store.load()?.syncedAt == Date(timeIntervalSince1970: 1_800_000_000))
        try Data(#"{"version": 1, "cursor": 2, "transactions": []}"#.utf8).write(to: store.fileURL)
        #expect(store.load()?.syncedAt == nil)
        try Data(#"{"version": 1, "cursor": 2, "transactions": [], "synced_at": "garbage"}"#.utf8).write(
            to: store.fileURL)
        #expect(store.load()?.cursor == 2 && store.load()?.syncedAt == nil)
    }

    @Test("clear wipes the copy (certificate removed)")
    func clear() {
        let store = FileTransactionMirrorStore(directory: directory())
        store.save(sample())
        store.clear()
        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("footprint: 13 months of the synthetic household stay small")
    func footprint() throws {
        let today = LocalDay(iso: "2026-12-09")!
        let start = LocalDay(iso: "2025-11-09")!
        let backend = SyntheticBackend(today: today)
        let kept = backend.transactions.filter { ($0.date.flatMap(LocalDay.init(iso:)) ?? today) >= start }
        let store = FileTransactionMirrorStore(directory: directory())
        store.save(TransactionMirror(keepFrom: start, cursor: kept.count, transactions: kept))
        let size = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.size] as? Int ?? 0
        print("mirror footprint: \(kept.count) transactions, \(size) bytes")
        #expect(kept.count > 500)
        #expect(size < 200 * kept.count)
    }
}
