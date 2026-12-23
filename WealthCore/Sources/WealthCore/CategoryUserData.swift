import Foundation
import Observation

/// What the category screens need of the user's own data (#9, #38): read the categories and the hand-made choices,
/// queue edits. `UserDataModel` (#111) provides it in the app; `InMemoryCategoryUserData` in tests and fixtures.
/// An implementation is `@Observable`, so a screen follows its changes.
@MainActor
public protocol CategoryUserData: AnyObject {
    /// What the backend last said, with the edits still waiting in the queue applied on top
    /// (`CategoryBook.apply(_:)`, rows then edits): an edit shows as soon as it is queued, and is gone once refused.
    var categoryBook: CategoryBook { get }
    /// False once the backend answered that it has no user data: no category can be read nor stored.
    var isAvailable: Bool { get }
    /// Whether the user data was read at least once, from the phone or the backend: tells "no category yet" from
    /// "not known yet".
    var hasCategoryData: Bool { get }
    /// The `category` and `transaction` edits the backend refused, until dismissed. They are out of `categoryBook`.
    var refusedCategoryEdits: [EditFlushReport.Rejection] { get }
    /// One sentence when the last exchange failed; nil otherwise. Never a host or a body.
    var banner: String? { get }
    /// That failure, to tell a refused certificate from the rest.
    var error: APIError? { get }
    /// Whether an edit of a category, or of the category of a transaction, waits for the backend.
    var hasPendingCategoryEdits: Bool { get }
    /// False while the waiting edits could not be written on the phone: lost if the app closes before they are sent.
    var queueIsSaved: Bool { get }

    /// Queues edits, in this order, to be sent when possible. `categoryBook` holds them on return.
    func enqueue(_ edits: [Edit])
    func dismissRefusedCategoryEdits()
    /// Sends what waits and pulls what changed. A failure keeps everything as it is.
    func refresh() async
}

/// The app's own: the backend's copy and the edit queue, shared with the other kinds of user data.
extension UserDataModel: CategoryUserData {
    private static let categoryKinds: Set<String> = ["category", "transaction"]

    /// Built again each time: `rows` has none for a cleared field, so nothing older may stay.
    public var categoryBook: CategoryBook {
        var book = CategoryBook()
        book.apply(rows)
        return book
    }

    /// Read to the end once, now or before a relaunch; or categories are already there, edits waiting included.
    public var hasCategoryData: Bool { lastSyncedAt != nil || !rows.isEmpty }

    public var refusedCategoryEdits: [EditFlushReport.Rejection] {
        rejections.filter { Self.categoryKinds.contains($0.edit.kind) }.map { .init(edit: $0.edit, reason: $0.reason) }
    }

    public var hasPendingCategoryEdits: Bool { pendingKeys.contains { Self.categoryKinds.contains($0.kind) } }

    /// Leaves the refusals of the other kinds to their own screens.
    public func dismissRefusedCategoryEdits() {
        for edit in refusedCategoryEdits.map(\.edit) { dismissRejection(for: UserDataKey(edit)) }
    }

    public func refresh() async { await sync() }
}

/// Kept in memory only, never sent: tests and simulator fixtures.
@MainActor
@Observable
public final class InMemoryCategoryUserData: CategoryUserData {
    public private(set) var pending: [Edit] = []
    public private(set) var refusedCategoryEdits: [EditFlushReport.Rejection] = []
    public let hasCategoryData: Bool
    public let isAvailable = true
    public var banner: String? { nil }
    public var error: APIError? { nil }
    public var hasPendingCategoryEdits: Bool { !pending.isEmpty }
    public let queueIsSaved = true
    private var settled: CategoryBook

    public init(book: CategoryBook = CategoryBook(), hasCategoryData: Bool = true) {
        settled = book
        self.hasCategoryData = hasCategoryData
    }

    public var categoryBook: CategoryBook {
        var book = settled
        book.apply(pending)
        return book
    }

    public func enqueue(_ edits: [Edit]) { pending += edits }
    public func dismissRefusedCategoryEdits() { refusedCategoryEdits = [] }
    public func refresh() async {}

    /// Plays the backend's answer to everything queued: applied, except the edits refused here (id → reason).
    public func settle(refusing reasons: [String: String] = [:]) {
        for edit in pending {
            if let reason = reasons[edit.id] {
                refusedCategoryEdits.append(.init(edit: edit, reason: reason))
            } else {
                settled.apply([edit])
            }
        }
        pending = []
    }
}
