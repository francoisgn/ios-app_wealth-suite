import Foundation
import Testing

@testable import WealthCore

private func page(_ rows: String, next: Int, more: Bool = false, latest: Int? = nil) throws -> UserDataPage {
    let latest = latest ?? next
    return try JSONDecoder().decode(
        UserDataPage.self,
        from: Data(#"{"rows": [\#(rows)], "next": \#(next), "more": \#(more), "latest": \#(latest)}"#.utf8))
}

private func type(_ seq: Int, _ account: Int, _ value: String?) -> String {
    #"{"seq": \#(seq), "kind": "account", "item": \#(account), "field": "loan_type", "value": \#(value.map { "\"\($0)\"" } ?? "null"), "source": \#(value == nil ? "null" : "\"iphone\""), "updated_at": "2026-12-09T10:00:00+00:00"}"#
}

private let key14 = UserDataKey(kind: "account", item: .number(14), field: "loan_type")

@Suite("User data on the wire (#111)")
struct UserDataClientTests {
    @Test("GET /api/user-data sends the cursor and the clamped limit, and reads every field; unknown ones are ignored")
    func read() async throws {
        let body = #"""
            {"rows": [
              {"seq": 3, "kind": "account", "item": 14, "field": "assignment", "value": {"owner": "joint", "share": 60},
               "source": "rule", "updated_at": "2026-12-09T10:00:00+00:00", "brand_new": {"x": [1]}},
              {"seq": 4, "kind": "category", "item": "food", "field": "data",
               "value": {"label": "Food", "kind": "spending"}, "source": "iphone"},
              {"seq": 5, "kind": "account", "item": 14, "field": "loan_type", "value": null, "source": null}
            ], "next": 5, "more": false, "latest": 5, "unknown": true}
            """#
        let transport = HistoryTransport([.success(HTTPReply(status: 200, body: Data(body.utf8)))])
        let page = try await transport.client().userData(after: 2, limit: 99_999)
        #expect(transport.requests.map(\.method) == ["GET"])
        #expect(transport.requests.first?.url.path == "/api/user-data")
        #expect(transport.queries == ["after=2&limit=5000"])
        #expect(transport.requests.first?.body == nil)
        #expect(page.next == 5 && page.more == false && page.latest == 5)
        #expect(page.rows.map(\.seq) == [3, 4, 5])
        #expect(page.rows[0].accountID == 14 && page.rows[0].source == "rule")
        #expect(page.rows[0].assignment == AccountAssignment.joint(share: 60))
        #expect(page.rows[1].item == .string("food") && page.rows[1].accountID == nil)
        #expect(page.rows[2].value == nil)
    }

    @Test("POST /api/edits sends the batch as the backend takes it, and reads one result per edit")
    func send() async throws {
        let reply = #"""
            {"results": [{"id": "e1", "status": "applied", "notes": ["matches 0 accounts"]}, {"id": "e2", "status": "duplicate"},
             {"id": "e3", "status": "rejected", "reason": "category in use", "in_use": {"transactions": 1}}]}
            """#
        let transport = HistoryTransport([.success(HTTPReply(status: 200, body: Data(reply.utf8)))])
        let results = try await transport.client().sendEdits([
            loanTypeEdit("e1", "mortgage", account: 14), loanTypeEdit("e2", nil, account: 14),
        ])
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST" && request.url.absoluteString == "https://wealth.example.com/api/edits")
        let body = try JSONDecoder().decode(EditJSONValue.self, from: try #require(request.body))
        let first: EditJSONValue = .object([
            "id": .string("e1"), "kind": .string("account"), "item": .number(14), "field": .string("loan_type"),
            "op": .string("set"), "value": .string("mortgage"), "made_at": .string("2026-12-09T10:00:00Z"),
        ])
        let second: EditJSONValue = .object([
            "id": .string("e2"), "kind": .string("account"), "item": .number(14), "field": .string("loan_type"),
            "op": .string("clear"), "made_at": .string("2026-12-09T10:00:00Z"),
        ])
        #expect(body == .object(["edits": .array([first, second])]))
        #expect(results.map(\.status) == ["applied", "duplicate", "rejected"])
        #expect(results[2].reason == "category in use")
    }

    @Test("a row built in code equals the one decoded from the backend's JSON")
    func rowRoundTrip() throws {
        let json =
            #"{"seq": 1, "kind": "account", "item": 14, "field": "assignment", "value": {"owner": "me", "share": 100}, "source": "iphone"}"#
        let decoded = try JSONDecoder().decode(UserDataRow.self, from: Data(json.utf8))
        let built = UserDataRow(
            seq: 1, kind: "account", item: .number(14), field: "assignment",
            value: .object(["owner": .string("me"), "share": .number(100)]), source: "iphone")
        #expect(decoded == built)
        #expect(built.accountID == 14 && built.assignment == .me)
        #expect(try JSONDecoder().decode(UserDataRow.self, from: JSONEncoder().encode(built)) == built)
    }
}

@Suite("User-data mirror (#111): pulled by cursor")
struct UserDataMirrorTests {
    @Test("pages are followed to the end; the last value of a field wins, a null removes it")
    func pull() async throws {
        var mirror = UserDataMirror()
        var asked: [Int] = []
        let pages = [
            0: try page(type(1, 14, "other") + "," + type(2, 15, "mortgage"), next: 2, more: true, latest: 4),
            2: try page(type(3, 14, "mortgage") + "," + type(4, 15, nil), next: 4),
        ]
        try await mirror.pull { cursor throws(APIError) in
            asked.append(cursor)
            return pages[cursor]!
        }
        #expect(asked == [0, 2] && mirror.cursor == 4)
        #expect(mirror.rows.map(\.item) == [.number(14)])
        #expect(mirror[key14]?.value == .string("mortgage"))
    }

    @Test("an error keeps the pages already pulled; the next pull resumes after them")
    func resume() async throws {
        var mirror = UserDataMirror()
        let first = try page(type(1, 14, "other"), next: 1, more: true, latest: 2)
        await #expect(throws: APIError.unreachable) {
            try await mirror.pull { cursor throws(APIError) in
                if cursor == 0 { return first }
                throw .unreachable
            }
        }
        #expect(mirror.cursor == 1 && mirror[key14]?.value == .string("other"))
    }

    @Test("a restored database (latest below the cursor) is pulled again from 0 and replaces the copy once complete")
    func restored() async throws {
        let old = UserDataMirror(
            cursor: 9,
            rows: [
                UserDataRow(
                    seq: 9, kind: "account", item: .number(14), field: "loan_type", value: .string("other"),
                    source: "iphone")
            ])
        var mirror = old
        let behind = try page("", next: 9, latest: 2)
        let half = try page(type(1, 15, "mortgage"), next: 1, more: true, latest: 2)
        await #expect(throws: APIError.timedOut) {
            try await mirror.pull { cursor throws(APIError) in
                switch cursor {
                case 9: return behind
                case 0: return half
                default: throw .timedOut
                }
            }
        }
        #expect(mirror == old, "nothing lost while the new copy is incomplete")
        let rest = try page(type(2, 16, "other"), next: 2)
        try await mirror.pull { cursor throws(APIError) in cursor == 9 ? behind : cursor == 0 ? half : rest }
        #expect(mirror.cursor == 2 && mirror[key14] == nil)
        #expect(mirror.rows.map(\.item) == [.number(15), .number(16)])
    }

    @Test("a page that breaks the cursor contract is refused, never an endless loop")
    func contract() async throws {
        let stuck = try page(type(1, 14, "other"), next: 0, more: true, latest: 5)
        let missing = try JSONDecoder().decode(UserDataPage.self, from: Data(#"{"rows": []}"#.utf8))
        for bad in [stuck, missing] {
            var mirror = UserDataMirror()
            var calls = 0
            await #expect(throws: APIError.badResponse(route: "/api/user-data")) {
                try await mirror.pull { _ throws(APIError) in
                    calls += 1
                    return bad
                }
            }
            #expect(calls == 1, "refused at once, not at the page limit")
        }
    }

    @Test("a row this version cannot place is skipped, the cursor still moves past it")
    func unreadableRow() async throws {
        var mirror = UserDataMirror()
        let odd = try page(#"{"seq": 1, "kind": 7}, "# + type(2, 14, "other"), next: 2)
        try await mirror.pull { _ throws(APIError) in odd }
        #expect(mirror.cursor == 2 && mirror.rows.count == 1)
    }
}

@Suite("User-data mirror on disk (#111)")
struct UserDataMirrorStoreTests {
    private func withStore(_ body: (FileUserDataStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("userdata-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(FileUserDataStore(directory: directory))
    }

    @Test("saved then loaded: the same copy, values of any shape included")
    func roundTrip() throws {
        try withStore { store in
            #expect(store.load() == .empty)
            let mirror = UserDataMirror(
                cursor: 7,
                rows: [
                    UserDataRow(
                        seq: 3, kind: "account", item: .number(14), field: "loan_type", value: .string("other"),
                        source: "iphone"),
                    UserDataRow(
                        seq: 7, kind: "budget", item: .string("food"), field: "data",
                        value: .object([
                            "amount": .number(Decimal(string: "120.35")!), "currency": .string("EUR"),
                            "rollover": .bool(true),
                        ]),
                        source: "iphone"),
                ], syncedAt: Date(timeIntervalSince1970: 1_800_000_000))
            #expect(store.save(mirror))
            #expect(store.load() == .loaded(mirror))
            store.clear()
            #expect(store.load() == .empty)
        }
    }

    /// Format 1, frozen: this text must stay readable by every later version.
    @Test("a file of format 1 is read; a corrupt one is removed; one of a later version is left in place")
    func versions() throws {
        try withStore { store in
            let folder = store.fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let rows = #"[{"field":"loan_type","item":14,"kind":"account","seq":3,"source":"iphone","value":"other"}]"#
            try Data(#"{"cursor":3,"rows":\#(rows),"synced_at":"2026-12-09T10:00:00Z","version":1}"#.utf8)
                .write(to: store.fileURL)
            guard case .loaded(let mirror) = store.load() else {
                Issue.record("format 1 must be read")
                return
            }
            #expect(mirror.cursor == 3 && mirror[key14]?.value == .string("other") && mirror.syncedAt != nil)
            try Data(#"{"cursor":3,"rows":[],"version":2}"#.utf8).write(to: store.fileURL)
            #expect(store.load() == .unavailable)
            #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
            try Data("{".utf8).write(to: store.fileURL)
            #expect(store.load() == .empty)
            #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        }
    }

    @Test("a file that exists and cannot be read now (phone locked) is unavailable, not empty")
    func locked() throws {
        try withStore { store in
            // a directory where the file should be: it exists, and reading it fails, like a protected file
            try FileManager.default.createDirectory(at: store.fileURL, withIntermediateDirectories: true)
            #expect(store.load() == .unavailable)
            try FileManager.default.createDirectory(
                at: store.fileURL.appendingPathComponent("child"), withIntermediateDirectories: true)
            #expect(!store.save(UserDataMirror()), "a failed write is said")
        }
    }
}
