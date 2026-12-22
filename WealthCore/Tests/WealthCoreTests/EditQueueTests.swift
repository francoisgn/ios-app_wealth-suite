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

    @Test("an edit the backend gives no clear answer for is asked once more alone, then set aside; the rest goes")
    func unanswered() async {
        var queue = EditQueue()
        for id in ["a", "b", "c"] { queue.enqueue(edit(id)) }
        let backend = Backend()
        backend.omit = ["b"]
        let report = await queue.flush(backend.send)
        // c was answered with b missing, but stays behind it: the order is kept, its resend comes back `duplicate`
        #expect(backend.batches == [["a", "b", "c"], ["b"], ["c"]])
        #expect(queue.pending.isEmpty && report.done == ["a", "c"] && report.error == nil)
        #expect(report.rejected.map(\.edit.id) == ["b"] && report.rejected.first?.reason == "no clear answer")
    }

    @Test("a refused batch of 500 finds its culprit in few requests, in order")
    func culpritIsFoundFast() async {
        final class Refuses: @unchecked Sendable {
            var batches: [[String]] = []
            var applied: [String] = []
            func send(_ edits: [Edit]) async throws(APIError) -> [EditResult] {
                batches.append(edits.map(\.id))
                if edits.contains(where: { $0.id == "e333" }) { throw .server(route: "/api/edits", status: 413) }
                applied += edits.map(\.id)
                return edits.map { EditResult(id: $0.id, status: "applied") }
            }
        }
        var queue = EditQueue()
        for i in 0..<500 { queue.enqueue(edit("e\(i)")) }
        let backend = Refuses()
        let report = await queue.flush(backend.send)
        #expect(queue.pending.isEmpty && report.rejected.map(\.edit.id) == ["e333"])
        #expect(backend.applied == (0..<500).filter { $0 != 333 }.map { "e\($0)" }, "in order, each once")
        #expect(backend.batches.count <= 60, "\(backend.batches.count) requests")
    }

    /// Answers each batch by a rule; records them.
    private final class Rule: @unchecked Sendable {
        private(set) var batches: [[String]] = []
        let answer: ([String]) -> Result<[EditResult], APIError>
        init(_ answer: @escaping ([String]) -> Result<[EditResult], APIError>) { self.answer = answer }
        func send(_ edits: [Edit]) async throws(APIError) -> [EditResult] {
            batches.append(edits.map(\.id))
            return try answer(edits.map(\.id)).get()
        }
    }

    private static let refusal = APIError.server(route: "/api/edits", status: 400)

    private func queue(_ ids: [String]) -> EditQueue {
        var queue = EditQueue()
        for id in ids { queue.enqueue(edit(id)) }
        return queue
    }

    private func applied(_ ids: [String]) -> [EditResult] { ids.map { EditResult(id: $0, status: "applied") } }

    @Test(
        "a server that refuses everything, or answers nothing, empties no queue: a few requests, all is kept",
        arguments: [1, 2, 20, 600])
    func refusesEverything(count: Int) async {
        let ids = (0..<count).map { "e\($0)" }
        for (answer, error) in [
            (Result<[EditResult], APIError>.failure(Self.refusal), Self.refusal),
            (.success([]), .badResponse(route: "/api/edits")),
        ] {
            var queue = queue(ids)
            let backend = Rule { _ in answer }
            let report = await queue.flush(backend.send)
            #expect(queue.pending.map(\.id) == ids, "all kept, in order")
            #expect(report.rejected.isEmpty && report.done.isEmpty && report.error == error)
            #expect(backend.batches.count <= 4, "\(backend.batches.count) requests")
            if count == 1 { #expect(backend.batches.count == 1, "one try") }
        }
    }

    @Test("the proof can come after the culprit, or before it; a refusal with a reason is a proof")
    func proof() async {
        for ids in [["bad", "a"], ["a", "bad"], ["bad", "bad2", "a"], ["a", "bad", "bad2", "bad3"]] {
            var queue = queue(ids)
            let backend = Rule { [self] sent in
                sent.contains { $0.hasPrefix("bad") } ? .failure(Self.refusal) : .success(applied(sent))
            }
            let report = await queue.flush(backend.send)
            #expect(queue.pending.isEmpty && report.error == nil && report.done == ["a"], "\(ids)")
            #expect(report.rejected.map(\.edit.id) == ids.filter { $0 != "a" }, "\(ids)")
        }
        var queue = queue(["bad", "a"])
        let backend = Rule { sent in
            sent.contains("bad")
                ? .failure(Self.refusal) : .success([EditResult(id: "a", status: "rejected", reason: "bad value")])
        }
        let report = await queue.flush(backend.send)
        #expect(queue.pending.isEmpty && Set(report.rejected.map(\.reason)) == ["HTTP 400", "bad value"])
    }

    @Test("a server that starts refusing in the middle of a flush keeps the rest of the queue")
    func breaksMidway() async {
        var queue = queue((0..<1_000).map { "e\($0)" })
        let backend = Rule { [self] sent in
            sent.contains("e0") ? .success(applied(sent)) : .failure(Self.refusal)
        }
        let report = await queue.flush(backend.send)
        #expect(report.done.count == 500 && report.rejected.isEmpty && report.error == Self.refusal)
        #expect(queue.pending.map(\.id) == (500..<1_000).map { "e\($0)" } && backend.batches.count <= 5)
    }

    @Test("a suspect is kept, first in the queue, when the network drops before the proof")
    func suspectThenOffline() async {
        var queue = queue(["bad", "a"])
        let backend = Rule { sent in sent.contains("bad") ? .failure(Self.refusal) : .failure(.unreachable) }
        let report = await queue.flush(backend.send)
        #expect(queue.pending.map(\.id) == ["bad", "a"] && report.error == .unreachable && report.rejected.isEmpty)
    }

    /// The limit is on the body as sent: `{"edits":[…]}` with its commas, not on the edits alone.
    @Test("the byte limit counts the envelope and the commas, to the byte")
    func byteLimitIsExact() async throws {
        let encoder = JSONEncoder()
        let envelope = #"{"edits":[]}"#.utf8.count
        func sized(_ id: String, _ bytes: Int) throws -> Edit {
            let empty = try encoder.encode(edit(id, value: .string(""))).count
            return edit(id, value: .string(String(repeating: "x", count: bytes - empty)))
        }
        // a + "," + b + "," + c + envelope = the limit exactly, then one byte over it
        let part = 300_000
        let last = EditQueue.maxBytes - envelope - 2 - 2 * part
        for (size, expected) in [(last, [["a", "b", "c"]]), (last + 1, [["a", "b"], ["c"]])] {
            var queue = EditQueue()
            queue.enqueue(try sized("a", part))
            queue.enqueue(try sized("b", part))
            queue.enqueue(try sized("c", size))
            let backend = Backend()
            _ = await queue.flush(backend.send)
            #expect(backend.batches == expected)
        }
        // the real body has the size the queue counted
        let transport = HistoryTransport([.failure(.unreachable)])
        let edits = [try sized("a", part), try sized("b", part), try sized("c", last)]
        _ = try? await transport.client().sendEdits(edits)
        #expect(transport.requests.first?.body?.count == EditQueue.maxBytes)
    }

    @Test("an address change holds the edits of the first backend; each address finds its own again")
    func bind() {
        var queue = EditQueue(pending: [edit("a")])
        queue.bind(to: "A")
        #expect(queue.pending.map(\.id) == ["a"] && queue.heldCount == 0)
        queue.bind(to: "B")
        queue.enqueue(edit("b"))
        #expect(queue.pending.map(\.id) == ["b"] && queue.heldCount == 1)
        queue.bind(to: "C")
        #expect(queue.pending.isEmpty && queue.heldCount == 2)
        queue.bind(to: "A")
        #expect(queue.pending.map(\.id) == ["a"] && queue.heldCount == 1)
        queue.enqueue(edit("a2"))
        queue.releaseHeld()
        #expect(queue.pending.map(\.id) == ["b", "a", "a2"] && queue.heldCount == 0, "the older ones first")
    }

    @Test("the held edits and the address survive a relaunch")
    func heldStore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileEditQueueStore(directory: dir)
        var queue = EditQueue(pending: [edit("a")], backend: "A")
        queue.bind(to: "B")
        queue.enqueue(edit("b"))
        try store.save(queue)
        #expect(store.load() == .loaded(queue))
        // the format is pinned: a later version must keep reading this
        let text =
            #"{"version": 1, "backend": "B", "pending": [], "held": [{"backend": "A", "pending": [{"id": "a", "kind": "account", "item": 11, "field": "assignment", "op": "set", "value": "me", "made_at": "2026-12-09T10:00:00Z"}]}]}"#
        try Data(text.utf8).write(to: store.fileURL)
        var expected = EditQueue(pending: [edit("a")], backend: "A")
        expected.bind(to: "B")
        #expect(store.load() == .loaded(expected))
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
