import Foundation
import Observation

/// An add that completed in the Powens webview but whose bank is not in the connection list yet (#109): one object
/// owned by `WealthSession` and shared by the Banks and the summary models, so both screens show the same "Adding your
/// bank…" row and leaving a screen does not forget it. It ends when the bank is listed, or `lifetime` after the add
/// (the same three minutes as the polling bound), measured with the injected clock.
@MainActor
@Observable
public final class PendingBankAdd {
    public struct Entry: Equatable, Sendable {
        /// The id Powens returned; nil when the callback carried none (then any id not in `knownIDs` ends it, and with
        /// no `knownIDs` nothing but expiry does).
        public let connectionID: Int?
        /// The ids listed before the add; nil when no list had loaded before the flow began, so no id can be told
        /// from an old one.
        public let knownIDs: Set<Int>?
        public let startedAt: Date
    }

    public enum Outcome: Equatable, Sendable {
        /// Nothing pending, or still waiting.
        case none
        /// The bank is in the list: the row goes. Also returned, after an expiry, whenever the id of the expired add
        /// is listed, so a screen can take down its "not visible yet" notice (#126).
        ///
        case listed
        /// `lifetime` passed without the bank being listed.
        case expired
    }

    public private(set) var entry: Entry?
    /// The id of the last add that expired, when it had one; kept until the next `begin`.
    public private(set) var expiredConnectionID: Int?
    public let lifetime: TimeInterval
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = Date.init, lifetime: TimeInterval = 180) {
        self.now = now
        self.lifetime = lifetime
    }

    public func begin(connectionID: Int?, knownIDs: Set<Int>?) {
        expiredConnectionID = nil
        entry = Entry(connectionID: connectionID, knownIDs: knownIDs, startedAt: now())
    }

    /// Gives the add up (the polling bound): like an expiry, it remembers the id for `settle`.
    public func clear() {
        expiredConnectionID = entry?.connectionID
        entry = nil
    }

    /// Checks the pending add against the ids now listed; drops it when it is listed or too old.
    @discardableResult
    public func settle(listed ids: [Int]) -> Outcome {
        guard let entry else {
            return expiredConnectionID.map(ids.contains) == true ? .listed : .none
        }
        let isListed =
            entry.connectionID.map(ids.contains) ?? entry.knownIDs.map { known in ids.contains { !known.contains($0) } }
            ?? false
        if isListed {
            self.entry = nil
            return .listed
        }
        if now().timeIntervalSince(entry.startedAt) >= lifetime {
            self.entry = nil
            expiredConnectionID = entry.connectionID
            return .expired
        }
        return .none
    }
}
