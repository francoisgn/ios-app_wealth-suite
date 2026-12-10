import Foundation
import Testing

@testable import WealthCore

/// #18 (second lot): the offline edit queue, replayed in order against `POST /api/edits` (backend README).
@Suite("Edit queue (#18): offline edits replayed in order")
struct EditQueueTests {
    private func edit(_ id: String, item: EditJSONValue = .number(11), value: EditJSONValue? = .string("me")) -> Edit {
        Edit(
            id: id, kind: "account", item: item, field: "assignment", op: value == nil ? .clear : .set, value: value,
            madeAt: "2026-12-09T10:00:00Z")
    }

    /// Answers each batch with the scripted status per id ("applied" when absent); records the batches.
    private final class Backend: @unchecked Sendable {
        var statuses: [String: (String, String?)] = [:]
        var batches: [[String]] = []
        var failOnCall: Int?
        var omit: Set<String> = []

        func send(_ edits: [Edit]) async throws(APIError) -> [EditResult] {
            batches.append(edits.map(\.id))
            if failOnCall == batches.count { throw .unreachable }
            return edits.filter { !omit.contains($0.id) }.map {
                let (status, reason) = statuses[$0.id] ?? ("applied", nil)
                return EditResult(id: $0.id, status: status, reason: reason)
            }
        }
    }

    @Test("the wire format is the backend's: id, kind, item, field, op, value, made_at")
    func wireFormat() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let set = String(decoding: try encoder.encode(edit("e1")), as: UTF8.self)
        #expect(
            set
                == #"{"field":"assignment","id":"e1","item":11,"kind":"account","made_at":"2026-12-09T10:00:00Z","op":"set","value":"me"}"#
        )
        let object: EditJSONValue = .object([
            "owner": .string("joint"), "share": .number(50), "x": .null, "ok": .bool(true),
        ])
        let back = try JSONDecoder().decode(EditJSONValue.self, from: try encoder.encode(object))
        #expect(back == object)
        let clear = String(decoding: try encoder.encode(edit("e2", value: nil)), as: UTF8.self)
        #expect(clear.contains(#""op":"clear""#) && !clear.contains("value"))
    }

    @Test("applied and duplicate leave the queue; rejected leaves it and is reported for a local revert")
    func outcomes() async {
        var queue = EditQueue()
        for id in ["a", "b", "c"] { queue.enqueue(edit(id)) }
        let backend = Backend()
        backend.statuses = ["b": ("duplicate", nil), "c": ("rejected", "item does not exist")]
        let report = await queue.flush(backend.send)
        #expect(queue.pending.isEmpty)
        #expect(report.done == ["a", "b"])
        #expect(report.rejected.map(\.edit.id) == ["c"] && report.rejected.first?.reason == "item does not exist")
        #expect(report.error == nil)
    }

    @Test("a network error keeps every edit, in order; the next flush sends them again")
    func networkError() async {
        var queue = EditQueue()
        for id in ["a", "b"] { queue.enqueue(edit(id)) }
        let backend = Backend()
        backend.failOnCall = 1
        let report = await queue.flush(backend.send)
        #expect(report.error == .unreachable)
        #expect(queue.pending.map(\.id) == ["a", "b"])
        backend.failOnCall = nil
        _ = await queue.flush(backend.send)
        #expect(queue.pending.isEmpty)
        #expect(backend.batches == [["a", "b"], ["a", "b"]])
    }

    @Test("batches of at most 500 edits, sent in order")
    func batchCount() async {
        var queue = EditQueue()
        for i in 0..<1_201 { queue.enqueue(edit("e\(i)")) }
        let backend = Backend()
        _ = await queue.flush(backend.send)
        #expect(backend.batches.map(\.count) == [500, 500, 201])
        #expect(backend.batches.flatMap { $0 } == (0..<1_201).map { "e\($0)" })
        #expect(queue.pending.isEmpty)
    }

    @Test("a batch never exceeds 1 MiB; a single edit too large on its own is rejected locally")
    func batchBytes() async {
        let big = EditJSONValue.string(String(repeating: "x", count: 400_000))
        var queue = EditQueue()
        for id in ["a", "b", "c"] { queue.enqueue(edit(id, value: big)) }
        queue.enqueue(edit("huge", value: .string(String(repeating: "y", count: 1_100_000))))
        queue.enqueue(edit("d"))
        let backend = Backend()
        let report = await queue.flush(backend.send)
        #expect(backend.batches == [["a", "b"], ["c"], ["d"]])
        #expect(report.rejected.map(\.edit.id) == ["huge"])
        #expect(queue.pending.isEmpty)
    }

    @Test("an edit the backend did not answer stays queued and stops the flush (no loop)")
    func unanswered() async {
        var queue = EditQueue()
        for id in ["a", "b", "c"] { queue.enqueue(edit(id)) }
        let backend = Backend()
        backend.omit = ["b"]
        let report = await queue.flush(backend.send)
        // c was answered but stays behind b: the order is kept, and its resend comes back `duplicate`
        #expect(queue.pending.map(\.id) == ["b", "c"])
        #expect(report.done == ["a"])
        #expect(backend.batches.count == 1)
        backend.omit = []
        backend.statuses = ["b": ("something_new", nil)]
        _ = await queue.flush(backend.send)
        #expect(queue.pending.map(\.id) == ["b", "c"])
    }

    @Test("an id already queued is not queued twice")
    func uniqueIDs() {
        var queue = EditQueue()
        queue.enqueue(edit("a"))
        queue.enqueue(edit("a", value: .string("partner")))
        #expect(queue.pending.count == 1)
    }

    @Test("the queue survives a relaunch; an unreadable file is set aside, never deleted")
    func store() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        let store = FileEditQueueStore(directory: dir)
        #expect(store.load() == .empty)
        var queue = EditQueue()
        queue.enqueue(edit("a"))
        queue.enqueue(edit("b", item: .string("car-1"), value: .object(["value": .number(Decimal(string: "12.5")!)])))
        try store.save(queue)
        #expect(store.load() == .loaded(queue))

        for garbage in ["garbage", "more garbage"] {
            try Data(garbage.utf8).write(to: store.fileURL)
            #expect(store.load() == .empty)
            #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        }
        let kept = try store.asideURLs.map { try String(contentsOf: $0, encoding: .utf8) }.sorted()
        #expect(kept == ["garbage", "more garbage"])

        try store.save(queue)
        store.clear()
        #expect(store.load() == .empty)
        #expect(store.asideURLs.isEmpty)
    }

    @Test("a file from a later version is unavailable and left untouched: never saved over")
    func laterVersion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = FileEditQueueStore(directory: dir)
        let later = #"{"version": 2, "pending": [], "groups": []}"#
        try Data(later.utf8).write(to: store.fileURL)
        #expect(store.load() == .unavailable)
        #expect(try String(contentsOf: store.fileURL, encoding: .utf8) == later)
        #expect(store.asideURLs.isEmpty)
    }

    @Test("an existing file that cannot be read now (phone locked) is unavailable, not empty")
    func unreadableNow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        let store = FileEditQueueStore(directory: dir)
        // a directory where the file should be: it exists, and reading it fails, like a protected file
        try FileManager.default.createDirectory(at: store.fileURL, withIntermediateDirectories: true)
        #expect(store.load() == .unavailable)
    }

    @Test("a save that cannot write throws, so the caller keeps the queue")
    func saveFailure() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        let store = FileEditQueueStore(directory: dir)
        try FileManager.default.createDirectory(at: store.fileURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: store.fileURL.appendingPathComponent("child"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try store.save(EditQueue()) }
    }

    @Test("a queue file written by this version stays readable: the format is pinned")
    func pinnedFormat() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = FileEditQueueStore(directory: dir)
        let saved = #"""
            {"version": 1, "pending": [
              {"id": "a", "kind": "account", "item": 11, "field": "assignment", "op": "set", "value": "me",
               "made_at": "2026-12-09T10:00:00Z"}]}
            """#
        try Data(saved.utf8).write(to: store.fileURL)
        var expected = EditQueue()
        expected.enqueue(edit("a"))
        #expect(store.load() == .loaded(expected))
    }
}
