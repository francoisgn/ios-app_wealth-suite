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
        queue: any EditQueueStore = ScriptedEditQueueStore(), address: String = "https://wealth.example.com",
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) -> UserDataModel {
        let instant = now
        return UserDataModel(
            client: transport.client(address), store: store, queueStore: queue,
            timeZone: TimeZone(identifier: "Europe/Paris")!,
            now: { instant }, isCurrent: isCurrent)
    }

    @Test("an edit shows at once, is sent, and its value then comes from the backend")
    func edit() async throws {
        let transport = UserDataTransport()
        let store = ScriptedUserDataStore()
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
        #expect(store.stored?[loan]?.value == .string("mortgage"))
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
        let queue = ScriptedEditQueueStore()
        let m = model(transport, queue: queue)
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
        #expect(queue.stored?.unconfirmed.isEmpty == true, "not shown again at the next launch")
    }

    @Test("applied, then the reading fails: the value stays the edited one, also after a relaunch")
    func appliedThenReadFails() async throws {
        let transport = UserDataTransport()
        transport.readError = .timedOut
        let store = ScriptedUserDataStore()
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
        let store = ScriptedUserDataStore()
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
        #expect(store.stored == nil && queue.stored == nil)
        #expect(!transport.log.contains("GET /api/user-data"), "nothing more is asked")
        m.set(.string("mortgage"), for: loan)
        await m.finishSync()
        #expect(queue.stored == nil && transport.sentBatches.count == 1)
    }

    /// The rest of the queue belongs to the new session: it holds or sends it (#156 review).
    @Test(
        "the session is replaced during a flush: no other batch, no retry goes to the old backend",
        arguments: [200, 400])
    func noPostAfterReplacement(status: Int) async throws {
        let transport = UserDataTransport()
        if status != 200 { transport.refusedBatches = ["e0": status] }
        let current = Guarded(wrappedValue: true)
        let m = model(transport, isCurrent: { current.wrappedValue })
        transport.holdPath = "/api/edits"
        // two batches when all goes well; retries one by one after a 400
        m.enqueue((0..<600).map { loanTypeEdit("e\($0)", "other") })
        #expect(await eventually { transport.isHolding })
        current.wrappedValue = false
        transport.release()
        await m.finishSync()
        #expect(transport.sentBatches.count == 1, "\(transport.sentBatches.count) requests")
    }

    @Test("a reading that lands after the session was replaced is dropped")
    func lateRead() async throws {
        let transport = UserDataTransport()
        try await transport.otherDevice([loanTypeEdit("o1", "other")])
        let store = ScriptedUserDataStore()
        var current = true
        let m = model(transport, store: store, isCurrent: { current })
        transport.holdPath = "/api/user-data"
        let sync = Task { await m.sync() }
        #expect(await eventually { transport.isHolding })
        current = false
        transport.release()
        await sync.value
        #expect(store.stored == nil && m.rows.isEmpty)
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

    @Test("what a pull brings is kept on the phone: read at the next launch without network")
    func pullIsSaved() async throws {
        let transport = UserDataTransport()
        try await transport.otherDevice([loanTypeEdit("o1", "consumercredit")])
        let store = ScriptedUserDataStore()
        await model(transport, store: store).sync()
        #expect(store.stored?[loan]?.value == .string("consumercredit"))
        #expect(model(transport, store: store).value(for: loan) == .string("consumercredit"))
    }

    @Test("the banner says what failed: the sending, or the reading alone")
    func bannerWording() async throws {
        let transport = UserDataTransport()
        let m = model(transport)
        transport.editsStatus = 500
        m.set(.string("other"), for: loan)
        await m.finishSync()
        #expect(
            m.banner
                == "The backend returned an error (HTTP 500). Your changes are kept and sent again at the next refresh."
        )
        transport.editsStatus = nil
        transport.readStatus = 503
        await m.sync()
        #expect(m.pendingCount == 0)
        #expect(
            m.banner
                == "The backend returned an error (HTTP 503). Your own settings could not be updated: showing the last ones."
        )
    }

    // MARK: A batch that is refused for good

    private let four = ["e1", "e2", "bad", "e4"]

    @Test(
        "a 4xx on the whole batch: only the culprit is set aside, with a message; the others go", arguments: [400, 413])
    func culprit(status: Int) async throws {
        let transport = UserDataTransport(
            SyntheticBackend(today: LocalDay(iso: "2026-12-09")!, months: 1, untypedCredits: true))
        transport.refusedBatches = ["bad": status]
        let m = model(transport)
        m.enqueue([
            loanTypeEdit("e1", "other"), loanTypeEdit("e2", "other", account: 109),
            loanTypeEdit("bad", "other", account: 110), loanTypeEdit("e4", "mortgage"),
        ])
        await m.finishSync()
        #expect(m.pendingCount == 0 && m.error == nil)
        #expect(m.rejections.map(\.edit.id) == ["bad"] && m.rejections.first?.reason == "HTTP \(status)")
        #expect(m.value(for: loan) == .string("mortgage"), "the order is kept")
        #expect(m.rows.count == 2 && m.refusalNotice != nil)
        #expect(transport.sentBatches.first == "POST /api/edits \(four)")
        #expect(transport.sentBatches.filter { $0.contains("bad") }.last == #"POST /api/edits ["bad"]"#)
    }

    @Test(
        "an answer with no status, an unknown one, or none for one edit: that edit is set aside, the next ones go",
        arguments: [
            (#""id":"bad","status":"applied""#, #""id":"bad""#),
            (#""id":"bad","status":"applied""#, #""id":"bad","status":"queued""#),
            (#""id":"bad","status":"applied""#, #""id":"someone-else","status":"applied""#),
        ])
    func unclearAnswer(find: String, replace: String) async throws {
        let transport = UserDataTransport()
        transport.rewriteEditsReply = {
            $0.replacingOccurrences(of: find, with: replace)
                .replacingOccurrences(of: find.replacingOccurrences(of: "applied", with: "duplicate"), with: replace)
        }
        let m = model(transport)
        let owner = Edit(
            id: "bad", kind: "account", item: .number(108), field: "assignment", op: .set,
            value: .object(["owner": .string("me"), "share": .number(100)]), madeAt: "2026-12-09T10:00:00Z")
        m.enqueue([loanTypeEdit("e1", "other"), owner, loanTypeEdit("e2", "mortgage")])
        await m.finishSync()
        #expect(m.pendingCount == 0 && m.error == nil && m.value(for: loan) == .string("mortgage"))
        #expect(m.rejections.map(\.edit.id) == ["bad"] && m.rejections.first?.reason == "no clear answer")
        #expect(transport.sentBatches.contains(#"POST /api/edits ["bad"]"#), "asked once more, alone")
    }

    @Test(
        "certificate, old backend, throttling: nothing is set aside, the edits wait, with the right words",
        arguments: [
            (
                401,
                "The backend returned an error (HTTP 401). Your changes are kept and sent once the certificate is accepted."
            ),
            (
                403,
                "The backend refused this iPhone's certificate. Import a valid .p12. Your changes are kept and sent once the certificate is accepted."
            ),
            (404, "This backend cannot store your changes: it may need an update. They are kept and sent when it can."),
            (
                429,
                "The backend returned an error (HTTP 429). Your changes are kept and sent again at the next refresh."
            ),
        ])
    func waits(status: Int, banner: String) async throws {
        let transport = UserDataTransport()
        transport.editsStatus = status
        let m = model(transport)
        m.enqueue([loanTypeEdit("e1", "other"), loanTypeEdit("e2", "mortgage")])
        await m.finishSync()
        #expect(m.pendingCount == 2 && m.rejections.isEmpty && transport.sentBatches.count == 1)
        #expect(m.banner == banner)
        transport.editsStatus = nil
        await m.sync()
        #expect(m.pendingCount == 0 && m.banner == nil)
    }

    @Test("an old backend without /api/user-data is said as such")
    func oldBackend() async throws {
        let transport = UserDataTransport()
        transport.readStatus = 404
        let m = model(transport)
        await m.sync()
        #expect(
            m.banner
                == "This backend does not serve your own settings: it may need an update. Showing the last ones.")
    }

    // MARK: Another backend address

    @Test("edits made for another address are held: not sent, not shown on the new backend's values, said")
    func heldForAnotherAddress() async throws {
        let first = UserDataTransport()
        first.editsError = .unreachable
        let queue = ScriptedEditQueueStore()
        let old = model(first, queue: queue)
        old.set(.string("mortgage"), for: loan)
        await old.finishSync()

        let second = UserDataTransport()
        let m = model(second, queue: queue, address: "https://other.example.com")
        #expect(m.pendingCount == 0 && m.heldCount == 1 && m.value(for: loan) == nil && !m.isPending(loan))
        #expect(
            m.heldNotice
                == "1 change made for another backend address was not sent. Send it to this backend only if it is the same one, moved."
        )
        #expect(m.heldNotice?.contains("example.com") == false)
        m.set(.string("other"), for: loan)
        await m.finishSync()
        #expect(second.sentBatches.count == 1 && m.heldCount == 1 && m.value(for: loan) == .string("other"))
        #expect(queue.stored?.heldCount == 1, "still on the phone")

        // back on the first address: sent as before
        first.editsError = nil
        let back = model(first, queue: queue)
        #expect(back.heldCount == 0 && back.pendingCount == 1 && back.value(for: loan) == .string("mortgage"))
        #expect(back.heldNotice == nil)
        await back.sync()
        #expect(back.pendingCount == 0 && back.value(for: loan) == .string("mortgage"))
    }

    @Test("held edits are sent to this backend when the user says so")
    func sendHeld() async throws {
        let queue = ScriptedEditQueueStore(
            EditQueue(pending: [loanTypeEdit("old", "mortgage")], backend: "https://old.example.com"))
        let transport = UserDataTransport()
        let m = model(transport, queue: queue)
        await m.sync()
        #expect(transport.sentBatches.isEmpty && m.heldCount == 1)
        m.sendHeld()
        #expect(m.heldCount == 0 && m.value(for: loan) == .string("mortgage") && m.isPending(loan))
        await m.finishSync()
        #expect(transport.sentBatches == [#"POST /api/edits ["old"]"#] && m.pendingCount == 0)
        #expect(queue.stored?.heldCount == 0)
    }

    @Test("held edits are discarded when the user says so, those of this backend stay")
    func discardHeld() async throws {
        let queue = ScriptedEditQueueStore(
            EditQueue(pending: [loanTypeEdit("old", "mortgage")], backend: "https://old.example.com"))
        let transport = UserDataTransport()
        transport.editsError = .unreachable
        let m = model(transport, queue: queue)
        m.set(.string("other"), for: loan)
        m.discardHeld()
        #expect(m.heldCount == 0 && m.heldNotice == nil && m.pendingCount == 1)
        #expect(queue.stored?.heldCount == 0 && queue.stored?.pending.count == 1)
        await m.finishSync()
    }

    @Test("a queue file without an address belongs to the address of the first launch that reads it, from then on")
    func unboundFile() async throws {
        let transport = UserDataTransport()
        transport.editsError = .unreachable
        let queue = ScriptedEditQueueStore(EditQueue(pending: [loanTypeEdit("e1", "other")]))
        #expect(model(transport, queue: queue).pendingCount == 1)
        let other = model(transport, queue: queue, address: "https://other.example.com")
        #expect(other.pendingCount == 0 && other.heldCount == 1)
    }

    @Test("the same backend written another way (case, default port, trailing slash) is the same")
    func sameAddress() async throws {
        let transport = UserDataTransport()
        transport.editsError = .unreachable
        let queue = ScriptedEditQueueStore()
        let m = model(transport, queue: queue)
        m.set(.string("other"), for: loan)
        await m.finishSync()
        #expect(model(transport, queue: queue, address: "https://Wealth.Example.com:443/").pendingCount == 1)
        #expect(model(transport, queue: queue, address: "https://wealth.example.com:8443").heldCount == 1)
        #expect(model(transport, queue: queue, address: "https://wealth.example.com/b").heldCount == 1)
    }

    private func heldQueue(madeAt: String) -> ScriptedEditQueueStore {
        ScriptedEditQueueStore(
            EditQueue(
                pending: [
                    loanTypeEdit("old", "mortgage", madeAt: madeAt),
                    loanTypeEdit("old2", nil, account: 101, madeAt: madeAt),
                ], backend: "https://old.example.com"))
    }

    /// The equal case: made in the same second, the edit applied here is the later one, since the held one was made
    /// before the address changed.
    @Test(
        "a held edit loses to an edit of the same field applied since, by the time they were made, also after a relaunch",
        arguments: [
            ("2026-12-09T11:00:00+01:00", "2026-12-09T10:30:00Z", "other"),  // applied later
            ("2026-12-09T11:00:00+01:00", "2026-12-09T10:00:00Z", "other"),  // the same instant
            ("2026-12-09T11:00:00Z", "2026-12-09T11:30:00+01:00", "mortgage"),  // the held one is the later
        ], [false, true])
    func heldOvertaken(times: (String, String, String), relaunch: Bool) async throws {
        let transport = UserDataTransport()
        let queue = heldQueue(madeAt: times.0)
        var m = model(transport, queue: queue)
        m.enqueue([loanTypeEdit("new", "other", madeAt: times.1)])
        await m.finishSync()
        #expect(m.heldCount == 2, "still held: they are the other backend's until the user says")
        if relaunch { m = model(transport, queue: queue) }
        m.sendHeld()
        await m.finishSync()
        #expect(m.value(for: loan) == .string(times.2) && m.pendingCount == 0 && m.heldCount == 0)
        #expect(transport.sentBatches.last?.contains("old2") == true, "the other fields go")
        #expect(transport.sentBatches.contains { $0.contains(#""old""#) } == (times.2 == "mortgage"))
    }

    @Test("an overtaken held edit is still sent to its own backend")
    func overtakenElsewhereOnly() async throws {
        let queue = heldQueue(madeAt: "2026-12-09T10:00:00Z")
        let m = model(UserDataTransport(), queue: queue)
        m.enqueue([loanTypeEdit("new", "other")])
        await m.finishSync()
        let first = UserDataTransport()
        let back = model(first, queue: queue, address: "https://old.example.com")
        #expect(back.pendingCount == 2 && back.heldCount == 0)
        await back.sync()
        #expect(back.value(for: loan) == .string("mortgage"))
    }

    @Test("held edits sent while a newer one is on its way do not win over it")
    func sendHeldDuringASend() async throws {
        let transport = UserDataTransport()
        let m = model(transport, queue: heldQueue(madeAt: "2026-12-09T10:00:00Z"))
        transport.holdPath = "/api/edits"
        m.enqueue([loanTypeEdit("new", "other", madeAt: "2026-12-09T11:00:00Z")])
        #expect(await eventually { transport.isHolding })
        m.sendHeld()
        #expect(m.heldNotice == nil, "the choice is made")
        transport.release()
        await m.finishSync()
        #expect(m.value(for: loan) == .string("other") && m.pendingCount == 0 && m.heldCount == 0)
        #expect(transport.sentBatches.last?.contains("old2") == true)
    }

    @Test("a screen of a replaced session cannot choose for the held edits")
    func staleSessionHeld() async throws {
        let transport = UserDataTransport()
        let queue = heldQueue(madeAt: "2026-12-09T10:00:00Z")
        let current = Guarded(wrappedValue: true)
        let m = model(transport, queue: queue, isCurrent: { current.wrappedValue })
        current.wrappedValue = false
        let saves = queue.saves
        m.sendHeld()
        m.discardHeld()
        await m.finishSync()
        #expect(m.heldCount == 2 && m.pendingCount == 0 && queue.stored?.heldCount == 2 && queue.saves == saves)
        #expect(transport.log.isEmpty)
    }

    @Test("the session is replaced between the choice and the end of the sync: the held edits stay held")
    func sendHeldThenReplaced() async throws {
        let transport = UserDataTransport()
        let queue = heldQueue(madeAt: "2026-12-09T10:00:00Z")
        let current = Guarded(wrappedValue: true)
        let m = model(transport, queue: queue, isCurrent: { current.wrappedValue })
        transport.holdPath = "/api/edits"
        m.enqueue([loanTypeEdit("new", "other")])
        #expect(await eventually { transport.isHolding })
        m.sendHeld()
        current.wrappedValue = false
        transport.release()
        await m.finishSync()
        #expect(queue.stored?.heldCount == 2 && queue.stored?.pending.map(\.id) == ["new"])
    }

    @Test("a backend that refuses everything: kept, said as it is, one try per sync, sent once it accepts")
    func refusesEverything() async throws {
        let transport = UserDataTransport()
        transport.editsStatus = 400
        let m = model(transport)
        m.set(.string("other"), for: loan)
        await m.finishSync()
        #expect(m.isPending(loan) && m.value(for: loan) == .string("other") && m.rejections.isEmpty)
        #expect(transport.sentBatches.count == 1)
        #expect(
            m.banner
                == "The backend refuses your changes (HTTP 400). They are kept on this iPhone and tried again at each refresh; the backend or the app may need an update."
        )
        await m.sync()
        #expect(transport.sentBatches.count == 2 && m.isPending(loan))
        transport.editsStatus = nil
        transport.rewriteEditsReply = { _ in #"{"results": []}"# }
        await m.sync()
        #expect(m.isPending(loan) && transport.sentBatches.count == 3)
        #expect(
            m.banner
                == "The backend's answer could not be read. Is the app up to date? Your changes are kept and sent again at the next refresh."
        )
        transport.rewriteEditsReply = nil
        await m.sync()
        #expect(!m.isPending(loan) && m.banner == nil && m.value(for: loan) == .string("other"))
    }

    // MARK: A mirror file that cannot be read at launch

    private var otherMirror: UserDataMirror {
        UserDataMirror(cursor: 0, rows: [UserDataRow(loanTypeEdit("x", "consumercredit"))])
    }

    @Test("a mirror file locked at launch is read again later, and never written over before")
    func lockedMirror() async throws {
        let transport = UserDataTransport()
        let store = ScriptedUserDataStore(otherMirror)
        store.isReadable = false
        transport.readError = .unreachable
        let m = model(transport, store: store)
        #expect(m.value(for: loan) == nil)
        let owner = UserDataKey(kind: "account", item: .number(108), field: "assignment")
        m.set(.object(["owner": .string("me"), "share": .number(100)]), for: owner)
        await m.finishSync()
        #expect(m.pendingCount == 0 && m.value(for: owner) != nil, "applied, shown")
        #expect(store.saves == 0, "nothing read yet: nothing written")
        store.isReadable = true
        await m.sync()
        #expect(m.value(for: loan) == .string("consumercredit"), "read again, though the backend is unreachable")
        #expect(m.value(for: owner) != nil)
    }

    @Test("applied while the mirror is locked and the reading fails: still there at the next launch")
    func appliedWhileLocked() async throws {
        let transport = UserDataTransport()
        let store = ScriptedUserDataStore(otherMirror)
        store.isReadable = false
        transport.readError = .unreachable
        let queue = ScriptedEditQueueStore()
        let m = model(transport, store: store, queue: queue)
        m.set(.string("mortgage"), for: loan)
        await m.finishSync()
        #expect(m.pendingCount == 0 && store.saves == 0)
        // never shown on another backend
        #expect(
            model(transport, queue: ScriptedEditQueueStore(queue.stored), address: "https://other.example.com")
                .rows.isEmpty)
        store.isReadable = true
        let next = model(transport, store: store, queue: queue)
        #expect(next.value(for: loan) == .string("mortgage") && !next.isPending(loan))
        await next.sync()
        #expect(next.value(for: loan) == .string("mortgage"), "the reading fails again")
        // read at last: the backend tells
        try await transport.otherDevice([loanTypeEdit("o1", "other")])
        transport.readError = nil
        await next.sync()
        #expect(next.value(for: loan) == .string("other"))
        #expect(model(transport, store: store, queue: queue).value(for: loan) == .string("other"))
    }

    @Test(
        "applied, but the mirror cannot be written: kept with the queue, for the next launch", arguments: [true, false])
    func mirrorNotWritten(readFails: Bool) async throws {
        let transport = UserDataTransport()
        let store = ScriptedUserDataStore()
        let queue = ScriptedEditQueueStore()
        store.isWritable = false
        if readFails { transport.readError = .unreachable }
        let m = model(transport, store: store, queue: queue)
        m.set(.string("mortgage"), for: loan)
        await m.finishSync()
        #expect(m.pendingCount == 0 && m.value(for: loan) == .string("mortgage") && store.stored == nil)
        transport.readError = .unreachable
        #expect(model(transport, store: store, queue: queue).value(for: loan) == .string("mortgage"), "relaunched")
        // the disk has room again: written at the next sync, even without the backend, and the copy is let go
        store.isWritable = true
        await m.sync()
        #expect(store.stored?[loan]?.value == .string("mortgage") && queue.stored?.unconfirmed.isEmpty == true)
    }

    @Test("the copy kept because the mirror cannot be written never hides a newer value of the backend")
    func keptCopyDoesNotHide() async throws {
        let transport = UserDataTransport()
        let store = ScriptedUserDataStore()
        store.isWritable = false
        let m = model(transport, store: store)
        m.set(.string("mortgage"), for: loan)
        await m.finishSync()
        try await transport.otherDevice([loanTypeEdit("o1", "other")])
        await m.sync()
        #expect(m.value(for: loan) == .string("other"))
        m.set(.string("consumercredit"), for: loan)
        await m.finishSync()
        #expect(m.value(for: loan) == .string("consumercredit"))
    }

    @Test("a mirror file that stays locked is replaced by a full pull only")
    func lockedMirrorFullPull() async throws {
        let transport = UserDataTransport()
        try await transport.otherDevice([loanTypeEdit("o1", "other")])
        let store = ScriptedUserDataStore(otherMirror)
        store.isReadable = false
        let m = model(transport, store: store)
        await m.sync()
        #expect(store.saves == 1 && store.stored?.cursor == 1 && m.value(for: loan) == .string("other"))
    }

    @Test("a queue file unlocked while the backend is unreachable shows its edits at once")
    func queueUnlockedOffline() async throws {
        let transport = UserDataTransport()
        transport.editsError = .unreachable
        let queue = ScriptedEditQueueStore(EditQueue(pending: [loanTypeEdit("old", "other")]))
        queue.isReadable = false
        let m = model(transport, queue: queue)
        #expect(m.value(for: loan) == nil)
        queue.isReadable = true
        await m.sync()
        #expect(m.value(for: loan) == .string("other") && m.isPending(loan))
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
