import Foundation
import Observation

/// The user's own data on the phone and its edits (#111, #18): credit types, owners, categories… whatever the kind.
/// What it shows is the copy of the backend's values (`UserDataMirror`) with the edits still queued on top, so an edit
/// shows at once, offline included, and a refused one gives the previous value back by leaving the queue.
///
/// A screen reads `rows` (for `CategoryBook`, `AccountAssignments`…) or `value(for:)`, writes with `set`, `clear` or
/// `enqueue`, and says `isPending(_:)` and `rejection(for:)`. `WealthSession` owns it and syncs it after every summary
/// refresh.
@MainActor
@Observable
public final class UserDataModel {
    /// An edit the backend refused: its value is not kept anywhere.
    public struct Rejection: Equatable, Sendable {
        public let edit: Edit
        /// The backend's words, e.g. `not a credit` (its README lists them), or those of `EditFlushReport.Rejection`.
        public let reason: String
        public var key: UserDataKey { UserDataKey(edit) }
    }

    /// The current values, one row per field, queued edits included; a cleared field has no row.
    public private(set) var rows: [UserDataRow] = []
    /// The refused edits not dismissed and not replaced by a newer edit of the same field, oldest first; one per
    /// field. Kept until the app closes.
    public private(set) var rejections: [Rejection] = []
    /// The last sync error (sending or reading), nil after a successful one. A cancelled sync leaves it as it was.
    public private(set) var error: APIError?
    /// False once the backend answered that it does not have `/api/user-data` (a version from before it): the screens
    /// that need it are hidden (#38). A later reading that succeeds brings them back.
    public private(set) var isAvailable = true
    /// False while the last edits could not be written on this iPhone (disk full, file not readable yet): they are
    /// lost if the app closes before they are sent. Tried again at every sync.
    public private(set) var queueIsSaved = true
    /// Edits waiting for the backend's answer.
    public var pendingCount: Int { queue.pending.count }
    /// When the backend was last read to the end; kept across launches.
    public var lastSyncedAt: Date? { mirror.syncedAt }
    /// Called after `rows` changed: the models computed from them follow (`WealthSession`).
    @ObservationIgnored public var didChange: @MainActor () -> Void = {}

    private var mirror: UserDataMirror
    private var queue = EditQueue()
    /// Ids of the edits of `queue.unconfirmed` whose value, or a newer one, is in `mirror`, not yet in its file: kept
    /// for the next launch, not shown over the mirror.
    private var unsaved: Set<String> = []
    /// The user chose to send the held edits while a sync runs: done when its round ends, once it is known which of
    /// them a newer edit overtook.
    private var releasesHeld = false
    private var values: [UserDataKey: UserDataRow] = [:]
    private(set) var pendingKeys: Set<UserDataKey> = []
    /// False until the mirror file has been read, or a full pull has replaced what it held: it is not written before.
    private var mirrorWasRead = false
    /// False until the queue file has been read: it is then never written over, and nothing is sent past the older
    /// edits it may hold.
    private var queueWasRead = false
    private var sendingFailed = false

    private let client: APIClient
    private let store: any UserDataStore
    private let queueStore: any EditQueueStore
    private let timeZone: TimeZone
    private let now: @Sendable () -> Date
    private let isCurrent: @MainActor () -> Bool
    /// The sync running now. Everything goes through it, one at a time, so an edit is never sent by two at once and
    /// the reading always starts after the sending.
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false

    /// - Parameter isCurrent: false once the setup changed (certificate removed, other backend): an answer that lands
    ///   later is dropped, nothing is written after the wipe, and no edit is taken any more.
    public init(
        client: APIClient, store: any UserDataStore, queueStore: any EditQueueStore, timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = Date.init, isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        self.client = client
        self.store = store
        self.queueStore = queueStore
        self.timeZone = timeZone
        self.now = now
        self.isCurrent = isCurrent
        mirror = UserDataMirror()
        readMirrorIfNeeded()
        readQueueIfNeeded()
        rebuild()
    }

    // MARK: Reading

    /// The value of a field now, a queued edit included; nil when unset or cleared.
    public func value(for key: UserDataKey) -> EditJSONValue? { values[key]?.value }

    /// Whether an edit of this field waits for the backend ("waiting to sync").
    public func isPending(_ key: UserDataKey) -> Bool { pendingKeys.contains(key) }

    /// Why the last edit of this field was refused, until dismissed or edited again.
    public func rejection(for key: UserDataKey) -> Rejection? { rejections.first { $0.key == key } }

    /// One or two sentences for the last error; nil when there is none. Never a host or a body.
    public var banner: String? {
        guard let error else { return nil }
        switch error {
        case .server(_, 404), .server(_, 405):
            // The other routes answer, or the summary would say so: this backend is older than these ones.
            return sendingFailed
                ? "This backend cannot store your changes: it may need an update. They are kept and sent when it can."
                : "This backend does not serve your own settings: it may need an update. Showing the last ones."
        case _ where !sendingFailed:
            return "\(error.userMessage) Your own settings could not be updated: showing the last ones."
        case .certificateRequired, .certificateRefused, .server(_, 401):
            return "\(error.userMessage) Your changes are kept and sent once the certificate is accepted."
        case .server(_, let status) where error.refusesTheBatch:
            return "The backend refuses your changes (HTTP \(status)). They are kept on this iPhone and tried again at "
                + "each refresh; the backend or the app may need an update."
        default:
            return "\(error.userMessage) Your changes are kept and sent again at the next refresh."
        }
    }

    // MARK: Edits of another backend address

    /// Unsent edits made while the app used another address: neither sent nor shown in `rows`, until the user chooses
    /// or the app is back on that address.
    public var heldCount: Int { releasesHeld ? 0 : queue.heldCount }

    /// What to say about them, above the two choices; nil when there is none. It never names the address.
    public var heldNotice: String? {
        switch heldCount {
        case 0: nil
        case 1:
            "1 change made for another backend address was not sent. Send it to this backend only if it is the same one, moved."
        case let count:
            "\(count) changes made for another backend address were not sent. Send them to this backend only if it is the same one, moved."
        }
    }

    /// The user's choice: this is the same backend, moved. The held edits show again and are sent, before newer ones;
    /// one whose field has got a later edit here since is dropped.
    public func sendHeld() {
        guard isCurrent(), heldCount > 0 else { return }
        releasesHeld = true
        if running == nil { releaseHeldIfChosen() }
        Task { await sync() }
    }

    /// The user's choice: the held edits are lost.
    public func discardHeld() {
        guard isCurrent(), heldCount > 0 else { return }
        queue.discardHeld()
        saveQueue()
    }

    private func releaseHeldIfChosen() {
        guard releasesHeld, isCurrent() else { return }
        releasesHeld = false
        queue.releaseHeld()
        saveQueue()
        rebuild()
    }

    // MARK: Writing

    /// Gives a field its value, written whole: shown at once, kept on the phone, then sent.
    public func set(_ value: EditJSONValue, for key: UserDataKey) {
        enqueue([edit(key, .set, value)])
    }

    /// Unsets a field: the backend's own value comes back (a rule's owner, the bank's credit type), or the item is
    /// deleted (a category).
    public func clear(_ key: UserDataKey) {
        enqueue([edit(key, .clear, nil)])
    }

    /// Queues edits built elsewhere (`CategoryEdits`), in order, and starts sending them. Their ids come from
    /// `newEditID()` and their date from `madeAt()`.
    public func enqueue(_ edits: [Edit]) {
        guard isCurrent(), !edits.isEmpty else { return }
        readQueueIfNeeded()
        for edit in edits { queue.enqueue(edit) }
        let keys = Set(edits.map { UserDataKey($0) })
        rejections.removeAll { keys.contains($0.key) }
        saveQueue()
        rebuild()
        Task { await sync() }
    }

    /// One sentence about the refused edits, for a screen that is not the item's own; nil when there is none.
    public var refusalNotice: String? {
        switch rejections.count {
        case 0: nil
        case 1: "1 change was not saved: the backend refused it. The previous value is back."
        case let count: "\(count) changes were not saved: the backend refused them. The previous values are back."
        }
    }

    public func dismissRejections() { rejections = [] }

    public func dismissRejection(for key: UserDataKey) {
        rejections.removeAll { $0.key == key }
    }

    /// A new edit id: the backend applies an id once, so it is never reused.
    public nonisolated static func newEditID() -> String { UUID().uuidString }

    /// Now, for `Edit.madeAt`: the user's local time with its offset, so a change made at the turn of a month belongs
    /// to the month the user saw (`BudgetPlan`).
    public func madeAt() -> String {
        now().formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone))
    }

    private func edit(_ key: UserDataKey, _ op: Edit.Op, _ value: EditJSONValue?) -> Edit {
        Edit(
            id: Self.newEditID(), kind: key.kind, item: key.item, field: key.field, op: op, value: value,
            madeAt: madeAt())
    }

    // MARK: Sync

    /// Sends the queue, then reads what changed. Called while one runs, it waits for it and for one more round, so an
    /// edit made meanwhile is sent too.
    public func sync() async {
        if let running {
            syncAgain = true
            await running.value
            return
        }
        // Its own task: a screen that goes away does not cancel edits half sent.
        let task = Task {
            repeat {
                syncAgain = false
                await round()
                releaseHeldIfChosen()
            } while syncAgain && error == nil && isCurrent()
            running = nil
        }
        running = task
        await task.value
    }

    /// Waits for the sync an edit started, for tests.
    func finishSync() async {
        // `enqueue` starts it in a task of its own: let that one run first.
        for _ in 0..<100 where running == nil { await Task.yield() }
        while let task = running { await task.value }
    }

    private func round() async {
        guard isCurrent() else { return }
        readMirrorIfNeeded()
        readQueueIfNeeded()
        if !queueIsSaved { saveQueue() }
        // A file just unlocked shows, even if the backend cannot be reached.
        rebuild()
        var failure: APIError?
        if queueWasRead, !queue.pending.isEmpty {
            let sent = queue.pending
            let report = await Self.flush(client, queue, while: isCurrent)
            guard isCurrent() else { return }
            settle(sent, report)
            failure = report.error
            sendingFailed = failure != nil
        }
        // The backend answered, if only with an error of its own: it can still be read. Not reached: it cannot.
        var canRead = failure == nil
        switch failure {
        case .server, .badResponse: canRead = true
        default: break
        }
        if canRead {
            var state = mirror
            var readFailure: APIError?
            do throws(APIError) {
                try await Self.pull(client, into: &state)
            } catch {
                readFailure = error
            }
            guard isCurrent() else { return }
            if case .server(UserDataMirror.route, 404) = readFailure { isAvailable = false }
            if readFailure == nil {
                isAvailable = true
                state.syncedAt = now()
                // Everything the backend holds: it may replace a file that could not be read.
                mirrorWasRead = true
            }
            // Read to the end, the mirror tells about every edit applied so far.
            if readFailure == nil { unsaved.formUnion(queue.unconfirmed.map(\.id)) }
            if state != mirror || !unsaved.isEmpty {
                mirror = state
                saveMirror()
            }
            rebuild()
            failure = failure ?? readFailure
        }
        if failure != .cancelled { error = failure }
    }

    /// Takes the answers of a flush made on a copy of the queue: edits queued meanwhile stay.
    private func settle(_ sent: [Edit], _ report: EditFlushReport) {
        let done = Set(report.done)
        let refused = Dictionary(report.rejected.map { ($0.edit.id, $0.reason) }, uniquingKeysWith: { a, _ in a })
        guard !done.isEmpty || !refused.isEmpty else { return }
        for edit in sent {
            let key = UserDataKey(edit)
            if done.contains(edit.id) {
                rejections.removeAll { $0.key == key }
                queue.markOvertaken(by: edit)
                queue.unconfirmed.removeAll { UserDataKey($0) == key }
                // A duplicate was applied before, so the value may have changed since: shown until the next reading
                // tells. So is any edit while the mirror file has not been read, as that file cannot take it. The
                // others are in the mirror, and kept here until it is saved.
                queue.unconfirmed.append(edit)
                if !report.duplicates.contains(edit.id), mirrorWasRead {
                    mirror.apply(edit)
                    unsaved.insert(edit.id)
                }
            } else if let reason = refused[edit.id] {
                rejections.removeAll { $0.key == key }
                rejections.append(Rejection(edit: edit, reason: reason))
            }
        }
        queue.remove(done.union(refused.keys))
        // A newer edit of the field still waits: the refused one is no longer what the user asked for.
        let waiting = Set(queue.pending.map { UserDataKey($0) })
        rejections.removeAll { waiting.contains($0.key) }
        // The values first: if the app dies between the two, the edits are sent again and come back `duplicate`.
        saveMirror()
        saveQueue()
        rebuild()
    }

    /// - Parameter isCurrent: asked before each request: once the session is replaced, the edits not sent yet are the
    ///   new session's to hold or send, never the old backend's.
    private nonisolated static func flush(
        _ client: APIClient, _ queue: EditQueue, while isCurrent: @MainActor () -> Bool
    ) async -> EditFlushReport {
        var copy = queue
        return await copy.flush { edits throws(APIError) in
            guard await isCurrent() else { throw .cancelled }
            return try await client.sendEdits(edits)
        }
    }

    private nonisolated static func pull(_ client: APIClient, into mirror: inout UserDataMirror)
        async throws(APIError)
    {
        try await mirror.pull { cursor throws(APIError) in try await client.userData(after: cursor) }
    }

    // MARK: Local state

    /// The mirror file may be locked at launch, like the queue's: read again until it answers. The pull that follows
    /// brings what the pages pulled meanwhile held.
    private func readMirrorIfNeeded() {
        guard !mirrorWasRead else { return }
        switch store.load() {
        case .unavailable: return
        case .empty: break
        case .loaded(let kept): mirror = kept
        }
        mirrorWasRead = true
    }

    /// Once written, the mirror file holds the values of `unsaved`: the queue lets those edits go.
    private func saveMirror() {
        guard mirrorWasRead, store.save(mirror) else { return }
        let kept = queue.unconfirmed.count
        queue.unconfirmed.removeAll { unsaved.contains($0.id) }
        unsaved = []
        if queue.unconfirmed.count != kept { saveQueue() }
    }

    /// The queue file may be locked at launch (complete Data Protection): read again until it answers, then the
    /// edits made meanwhile go after the ones it holds.
    private func readQueueIfNeeded() {
        guard !queueWasRead else { return }
        var stored = EditQueue()
        switch queueStore.load() {
        case .unavailable: return
        case .empty: break
        case .loaded(let kept): stored = kept
        }
        let before = stored
        stored.bind(to: client.baseURL.identity)
        for edit in queue.pending { stored.enqueue(edit) }
        queue = stored
        queueWasRead = true
        // The address is written at once: the edits of a file without one are this backend's from now on.
        if stored != before, stored.pending.count + stored.heldCount > 0 { saveQueue() }
    }

    private func saveQueue() {
        queueIsSaved = queueWasRead && (try? queueStore.save(queue)) != nil
    }

    private func rebuild() {
        let kept = mirror.rows
        var next = Dictionary(
            kept.compactMap { row in UserDataKey(row).map { ($0, row) } }, uniquingKeysWith: { _, last in last })
        let local = queue.unconfirmed.filter { !unsaved.contains($0.id) } + queue.pending
        for edit in local {
            let row = UserDataRow(edit)
            next[UserDataKey(edit)] = row.value == nil ? nil : row
        }
        pendingKeys = Set(queue.pending.map { UserDataKey($0) })
        guard next != values else { return }
        values = next
        let overlaid = Set(local.map { UserDataKey($0) })
        var seen: Set<UserDataKey> = []
        rows =
            kept.filter { UserDataKey($0).map { !overlaid.contains($0) } ?? false }
            + local.map { UserDataKey($0) }.compactMap { key in seen.insert(key).inserted ? next[key] : nil }
        didChange()
    }
}
