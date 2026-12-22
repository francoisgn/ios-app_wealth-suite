import Foundation
import Observation

/// What the category screens need of the user's own data (#9, #38): read the categories and the hand-made choices,
/// queue edits. The user-data model of #111 provides it in the app; `InMemoryCategoryUserData` in tests and fixtures.
/// An implementation is `@Observable`, so a screen follows its changes.
@MainActor
public protocol CategoryUserData: AnyObject, Sendable {
    /// What the backend last said, with the edits still waiting in the queue applied on top
    /// (`CategoryBook.apply(_:)`, rows then edits): an edit shows as soon as it is queued, and is gone once refused.
    var categoryBook: CategoryBook { get }
    /// Whether the user data was read at least once, from the phone or the backend: tells "no category yet" from
    /// "not known yet".
    var hasCategoryData: Bool { get }
    /// The `category` and `transaction` edits the backend refused, until dismissed. They are out of `categoryBook`.
    var refusedCategoryEdits: [EditFlushReport.Rejection] { get }

    /// Queues edits, in this order, to be sent when possible. `categoryBook` holds them on return.
    func enqueue(_ edits: [Edit])
    func dismissRefusedCategoryEdits()
    /// Sends what waits and pulls what changed. A failure keeps everything as it is.
    func refresh() async
}

/// Kept in memory only, never sent: tests and simulator fixtures.
@MainActor
@Observable
public final class InMemoryCategoryUserData: CategoryUserData {
    public private(set) var pending: [Edit] = []
    public private(set) var refusedCategoryEdits: [EditFlushReport.Rejection] = []
    public let hasCategoryData: Bool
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
