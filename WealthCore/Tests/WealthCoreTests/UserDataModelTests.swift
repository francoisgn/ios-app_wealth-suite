import Foundation
import Testing

@testable import WealthCore

/// #111 and #18: the user's own data on the phone, and the edits on their way to the backend.
@MainActor
@Suite("User data model (#111): the backend's copy with the queued edits on top")
struct UserDataModelTests {
    private let loan = UserDataKey(kind: "account", item: .number(108), field: "loan_type")
    private let now = ISO8601DateFormatter().date(from: "2026-12-09T23:30:00Z")!

    private func model(
        _ transport: UserDataTransport, store: any UserDataStore = InMemoryUserDataStore(),
        queue: any EditQueueStore = ScriptedEditQueueStore(), isCurrent: @escaping @MainActor () -> Bool = { true }
    ) -> UserDataModel {
        let instant = now
        return UserDataModel(
            client: transport.client(), store: store, queueStore: queue,
            timeZone: TimeZone(identifier: "Europe/Paris")!,
            now: { instant }, isCurrent: isCurrent)
    }

    @Test("an edit shows at once, is sent, and its value then comes from the backend")
    func edit() async throws {
        let transport = UserDataTransport()
        let store = InMemoryUserDataStore()
        let queue = ScriptedEditQueueStore()
        let m = model(transport, store: store, queue: queue)
        m.set(.string("mortgage"), for: loan)
        #expect(m.value(for: loan) == .string("mortgage"))
        #expect(m.isPending(loan) && m.pendingCount == 1)
        #expect(queue.stored?.pending.count == 1, "kept on the phone before anything is sent")
        await m.finishSync()
        #expect(!m.isPending(loan) && m.pendingCount == 0 && queue.stored?.pending.isEmpty == true)
        #expect(m.value(for: loan) == .string("mortgage") && m.rejections.isEmpty && m.error == nil)
        #expect(m.lastSyncedAt == now)
        #expect(store.load()?[loan]?.value == .string("mortgage"))
        #expect(transport.sentBatches.count == 1)
        // another launch, no network
        transport.readError = .unreachable
        #expect(model(transport, store: store, queue: queue).value(for: loan) == .string("mortgage"))
    }

    @Test("the edit's date is the user's local time with its offset, its id one the backend takes")
    func stamps() async throws {
        let transport = UserDataTransport()
        transport.editsError = .unreachable
        let queue = ScriptedEditQueueStore()
        let m = model(transport, queue: queue)
        m.set(.string("other"), for: loan)
        m.clear(loan)
        let edits = try #require(queue.stored?.pending)
        #expect(edits.map(\.madeAt) == ["2026-12-10T00:30:00+01:00", "2026-12-10T00:30:00+01:00"])
        #expect(edits.map(\.op) == [.set, .clear] && edits[1].value == nil)
        #expect(Set(edits.map(\.id)).count == 2)
        #expect(edits.allSatisfy { $0.id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil })
        await m.finishSync()
    }

    @Test("a clear shows the field as unset at once, also after the backend applied it")
    func clear() async throws {
        let transport = UserDataTransport()
        let m = model(transport)
        m.set(.string("other"), for: loan)
        await m.finishSync()
        m.clear(loan)
        #expect(m.value(for: loan) == nil && m.isPending(loan))
        await m.finishSync()
        #expect(m.value(for: loan) == nil && !m.isPending(loan) && m.rows.isEmpty)
    }

    @Test(
        "a transport failure or a 5xx keeps the edit queued, across a relaunch, and it is sent again",
        arguments: [nil, 500, 503] as [Int?])
    func keptOnFailure(status: Int?) async throws {
        let transport = UserDataTransport()
        if let status { transport.editsStatus = status } else { transport.editsError = .unreachable }
        let queue = ScriptedEditQueueStore()
        let m = model(transport, queue: queue)
        m.set(.string("other"), for: loan)
        await m.finishSync()
        #expect(m.isPending(loan) && m.value(for: loan) == .string("other") && m.error != nil)
        #expect(m.rejections.isEmpty)
        // relaunched, the network is back
        transport.editsStatus = nil
        transport.editsError = nil
        let again = model(transport, queue: queue)
        #expect(again.isPending(loan) && again.value(for: loan) == .string("other"))
        await again.sync()
        #expect(!again.isPending(loan) && again.value(for: loan) == .string("other") && again.error == nil)
    }

    @Test("a 5xx on the edits does not stop the reading")
    func readsDespiteEditsError() async throws {
        let transport = UserDataTransport()
        try await transport.otherDevice([loanTypeEdit("o1", "consumercredit")])
        transport.editsStatus = 500
        let m = model(transport)
        m.set(.string("Food"), for: UserDataKey(kind: "category", item: .string("food"), field: "data"))
        await m.finishSync()
        #expect(m.value(for: loan) == .string("consumercredit"))
        #expect(m.error == .server(route: "/api/edits", status: 500))
    }

    @Test("a rejection puts the previous value back, with the reason, until dismissed or edited again")
    func rejection() async throws {
        let transport = UserDataTransport()
        let m = model(transport)
        m.set(.string("other"), for: loan)
        await m.finishSync()
        m.set(.string("gold"), for: loan)
        #expect(m.value(for: loan) == .string("gold"))
        await m.finishSync()
        #expect(m.value(for: loan) == .string("other") && !m.isPending(loan))
        #expect(m.rejection(for: loan)?.reason == "bad value")
        m.dismissRejection(for: loan)
        #expect(m.rejections.isEmpty)
        m.set(.string("gold"), for: loan)
        await m.finishSync()
        #expect(m.rejections.count == 1)
        m.set(.string("mortgage"), for: loan)
        #expect(m.rejection(for: loan) == nil, "a new choice makes the old refusal void")
        await m.finishSync()
    }

    @Test("a refused edit followed by an accepted one on the same field leaves no message")
    func rejectedThenApplied() async throws {
        let transport = UserDataTransport()
        transport.editsError = .unreachable
        let m = model(transport)
        m.set(.string("gold"), for: loan)
        m.set(.string("mortgage"), for: loan)
        await m.finishSync()
        transport.editsError = nil
        await m.sync()
        #expect(m.value(for: loan) == .string("mortgage") && m.rejections.isEmpty && m.pendingCount == 0)
    }

    @Test("an edit made while another is being sent is kept and sent next, neither twice")
    func editDuringSend() async throws {
        let transport = UserDataTransport()
        let queue = ScriptedEditQueueStore()
        let m = model(transport, queue: queue)
        transport.holdPath = "/api/edits"
        m.set(.string("other"), for: loan)
        #expect(await eventually { transport.isHolding })
        m.set(.string("mortgage"), for: loan)
        #expect(queue.stored?.pending.count == 2)
        transport.release()
        await m.finishSync()
        #expect(m.value(for: loan) == .string("mortgage") && m.pendingCount == 0)
        #expect(transport.sentBatches.count == 2 && Set(transport.sentBatches).count == 2)
    }

    @Test("a refusal that lands while a newer edit of the same field waits says nothing")
    func refusedWhileANewerWaits() async throws {
        let transport = UserDataTransport()
        let m = model(transport)
        transport.holdPath = "/api/edits"
        m.set(.string("gold"), for: loan)
        #expect(await eventually { transport.isHolding })
        m.set(.string("mortgage"), for: loan)
        transport.readError = .unreachable  // the round after the refusal fails: the newer edit still waits
        transport.release()
        await m.finishSync()
        #expect(m.value(for: loan) == .string("mortgage") && m.isPending(loan))
        #expect(m.rejections.isEmpty)
    }

    @Test("an edit made while the data is being read is not overwritten by the older answer")
    func editDuringRead() async throws {
        let transport = UserDataTransport()
        try await transport.otherDevice([loanTypeEdit("o1", "consumercredit")])
        let m = model(transport)
        transport.holdPath = "/api/user-data"
        let sync = Task { await m.sync() }
        #expect(await eventually { transport.isHolding })
        m.set(.string("mortgage"), for: loan)
        transport.release()
        await sync.value
        await m.finishSync()
        #expect(m.value(for: loan) == .string("mortgage") && m.pendingCount == 0)
    }

    @Test("two syncs at once send the queue once")
    func singleFlight() async throws {
        let transport = UserDataTransport()
        transport.editsError = .unreachable
        let m = model(transport)
        m.set(.string("other"), for: loan)
        await m.finishSync()
        transport.editsError = nil
        async let a: Void = m.sync()
        async let b: Void = m.sync()
        _ = await (a, b)
        #expect(transport.sentBatches.count == 2, "the failed one, then one: \(transport.sentBatches)")
    }

    @Test("a lost reply: the edit is resent with the same id, and the backend's newer value wins")
    func lostReply() async throws {
        let transport = UserDataTransport()
        let m = model(transport)
        transport.losesEditsReply = true
        m.set(.string("other"), for: loan)
        await m.finishSync()
        #expect(m.isPending(loan))
        // meanwhile the phone read it, then another device changed it
        transport.losesEditsReply = false
        transport.editsStatus = 500
        await m.sync()
        try await transport.otherDevice([loanTypeEdit("o1", "consumercredit")])
        await m.sync()
        #expect(m.value(for: loan) == .string("other"), "still waiting: the phone's choice shows")
        transport.editsStatus = nil
        await m.sync()
        #expect(m.pendingCount == 0)
        #expect(m.value(for: loan) == .string("consumercredit"), "a duplicate changes nothing on the backend")
    }

    @Test("applied, then the reading fails: the value stays the edited one, also after a relaunch")
    func appliedThenReadFails() async throws {
        let transport = UserDataTransport()
        transport.readError = .timedOut
        let store = InMemoryUserDataStore()
        let queue = ScriptedEditQueueStore()
        let m = model(transport, store: store, queue: queue)
        m.set(.string("other"), for: loan)
        await m.finishSync()
        #expect(m.pendingCount == 0 && m.value(for: loan) == .string("other") && m.error == .timedOut)
        #expect(model(transport, store: store, queue: queue).value(for: loan) == .string("other"))
    }

    @Test("a duplicate, then the reading fails: the value does not jump back")
    func duplicateThenReadFails() async throws {
        let transport = UserDataTransport()
        transport.readError = .timedOut
        transport.losesEditsReply = true
        let m = model(transport)
        m.set(.string("other"), for: loan)
        await m.finishSync()
        transport.losesEditsReply = false
        await m.sync()
        #expect(m.pendingCount == 0 && m.value(for: loan) == .string("other"))
    }

    @Test("a queue file that cannot be read now is never written over nor sent past; it is merged once readable")
    func unreadableQueue() async throws {
        let transport = UserDataTransport()
        let queue = ScriptedEditQueueStore(EditQueue(pending: [loanTypeEdit("old", "other")]))
        queue.isReadable = false
        let m = model(transport, queue: queue)
        m.set(.string("mortgage"), for: loan)
        await m.finishSync()
        #expect(m.value(for: loan) == .string("mortgage") && m.isPending(loan))
        #expect(queue.saves == 0 && transport.sentBatches.isEmpty && !m.queueIsSaved)
        queue.isReadable = true
        await m.sync()
        #expect(m.value(for: loan) == .string("mortgage") && m.pendingCount == 0 && m.queueIsSaved)
        #expect(transport.sentBatches.first?.contains(#"["old", "#) == true, "the older edit goes first")
    }

    @Test("a queue that cannot be written is said, kept in memory, still sent")
    func diskFull() async throws {
        let transport = UserDataTransport()
        transport.editsError = .unreachable
        let queue = ScriptedEditQueueStore()
        queue.isWritable = false
        let m = model(transport, queue: queue)
        m.set(.string("other"), for: loan)
        #expect(!m.queueIsSaved && m.isPending(loan))
        await m.finishSync()
        queue.isWritable = true
        await m.sync()
        #expect(m.queueIsSaved && queue.stored?.pending.count == 1)
    }

    @Test("a late answer of a replaced session writes nothing and shows nothing; a stale screen cannot queue")
    func replacedSession() async throws {
        let transport = UserDataTransport()
        let store = InMemoryUserDataStore()
        let queue = ScriptedEditQueueStore()
        var current = true
        let m = model(transport, store: store, queue: queue, isCurrent: { current })
        transport.holdPath = "/api/edits"
        m.set(.string("other"), for: loan)
        #expect(await eventually { transport.isHolding })
        current = false
        queue.clear()
        transport.release()
        await m.finishSync()
        #expect(store.load() == nil && queue.stored == nil)
        #expect(!transport.log.contains("GET /api/user-data"), "nothing more is asked")
        m.set(.string("mortgage"), for: loan)
        await m.finishSync()
        #expect(queue.stored == nil && transport.sentBatches.count == 1)
    }

    @Test("a reading that lands after the session was replaced is dropped")
    func lateRead() async throws {
        let transport = UserDataTransport()
        try await transport.otherDevice([loanTypeEdit("o1", "other")])
        let store = InMemoryUserDataStore()
        var current = true
        let m = model(transport, store: store, isCurrent: { current })
        transport.holdPath = "/api/user-data"
        let sync = Task { await m.sync() }
        #expect(await eventually { transport.isHolding })
        current = false
        transport.release()
        await sync.value
        #expect(store.load() == nil && m.rows.isEmpty)
    }

    @Test("reading fails: the last data stays, with the reason; a cancelled one says nothing")
    func readFails() async throws {
        let transport = UserDataTransport()
        try await transport.otherDevice([loanTypeEdit("o1", "other")])
        let m = model(transport)
        await m.sync()
        #expect(m.banner == nil)
        transport.readStatus = 503
        await m.sync()
        #expect(m.value(for: loan) == .string("other"))
        #expect(
            m.banner
                == "The backend returned an error (HTTP 503). Your own settings could not be updated: showing the last ones."
        )
        transport.readStatus = nil
        transport.readError = .cancelled
        await m.sync()
        #expect(m.error == .server(route: "/api/user-data", status: 503), "as it was")
        transport.readError = nil
        await m.sync()
        #expect(m.error == nil)
    }

    /// The Spending lot (#38, #9) uses the same model for `category.data` and `transaction.category`.
    @Test("generic: the edits of CategoryEdits go through the queue, and `rows` feed CategoryBook")
    func categories() async throws {
        let transport = UserDataTransport()
        let transaction = try #require(transport.backend.transactions.first?.id)
        let m = model(transport)
        let food = UserCategory(id: "food", label: "Food", kind: .spending)
        m.set(food.editValue, for: UserDataKey(kind: "category", item: .string("food"), field: "data"))
        var book = CategoryBook()
        book.apply(m.rows)
        let edits = try #require(
            CategoryEdits.recategorise(
                [transaction], to: "food", in: book, madeAt: m.madeAt(), newID: UserDataModel.newEditID))
        m.enqueue(edits)
        book = CategoryBook()
        book.apply(m.rows)
        #expect(book.category(of: transaction) == food, "at once")
        #expect(m.pendingCount == 2)
        await m.finishSync()
        #expect(m.pendingCount == 0 && m.rejections.isEmpty)
        let other = model(transport)
        await other.sync()
        book = CategoryBook()
        book.apply(other.rows)
        #expect(book.category(of: transaction) == food, "another device reads it back")
    }

    @Test("observers are told when a value changes, and only then")
    func didChange() async throws {
        let transport = UserDataTransport()
        let m = model(transport)
        var changes = 0
        m.didChange = { changes += 1 }
        await m.sync()
        #expect(changes == 0)
        m.set(.string("other"), for: loan)
        #expect(changes == 1)
    }
}

@Suite("Synthetic backend: user data and edits (#111)")
struct SyntheticUserDataTests {
    private let client = UserDataTransport().client()

    @Test("as the backend: applied, duplicate, id reused, refusals, null after a clear, cursor")
    func edits() async throws {
        let client = client
        func one(_ edit: Edit) async throws -> String {
            let result = try #require(try await client.sendEdits([edit]).first)
            return [result.status, result.reason].compactMap { $0 }.joined(separator: ": ")
        }
        #expect(try await one(loanTypeEdit("e1", "mortgage")) == "applied")
        #expect(try await one(loanTypeEdit("e1", "mortgage")) == "duplicate")
        #expect(try await one(loanTypeEdit("e1", "other")) == "rejected: id already used for another edit")
        #expect(try await one(loanTypeEdit("e2", "loan")) == "rejected: bad value")
        #expect(try await one(loanTypeEdit("e3", "other", account: 101)) == "rejected: not a credit")
        #expect(try await one(loanTypeEdit("e4", "other", account: 999)) == "rejected: unknown item")
        let odd = Edit(
            id: "e5", kind: "account", item: .number(108), field: "colour", op: .set, value: .string("red"),
            madeAt: "2026-12-09T10:00:00Z")
        #expect(try await one(odd) == "rejected: unknown kind or field")
        var page = try await client.userData(after: 0)
        #expect(page.rows.map(\.value) == [.string("mortgage")] && page.next == 1 && page.latest == 1)
        #expect(try await one(loanTypeEdit("e6", nil)) == "applied")
        page = try await client.userData(after: 1)
        #expect(page.rows.count == 1 && page.rows[0].value == nil && page.next == 2)
        page = try await client.userData(after: 2)
        #expect(page.rows.isEmpty && page.next == 2 && page.more == false)
    }

    @Test("a malformed body or a bad edit id is a 400, a batch over 500 a 413")
    func envelope() async throws {
        await #expect(throws: APIError.server(route: "/api/edits", status: 400)) {
            _ = try await client.sendEdits([loanTypeEdit("bad id", "other")])
        }
        await #expect(throws: APIError.server(route: "/api/edits", status: 413)) {
            _ = try await client.sendEdits((0...500).map { loanTypeEdit("e\($0)", "other") })
        }
    }
}
