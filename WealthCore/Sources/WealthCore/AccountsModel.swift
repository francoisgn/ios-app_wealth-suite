import Foundation
import Observation

/// State of the accounts screen (#36): the accounts by group with the user's order, and the connections in error
/// for the banner. A reorder shows at once and is written to the phone; it does not wait for the network.
///
/// Not here yet: sending the order to the backend (the write API `POST /api/edits` has no editable kind for it at the
/// backend commit this was written against) and the offline queue of #18. The order lives on this phone only.
@MainActor
@Observable
public final class AccountsModel {
    public private(set) var presentation: AccountsPresentation?
    /// Connections the user has to repair (`Connection.needsAttention`).
    public private(set) var connectionsNeedingAttention: [Connection] = []
    public private(set) var error: APIError?
    public private(set) var isLoading = false
    /// False when the last change of order could not be written (the stored order could not be read, or the disk
    /// refused): the screen keeps the new order for now, and says it will not survive a relaunch.
    public private(set) var orderIsSaved = true

    private let client: APIClient
    private let store: any AccountOrderStore
    private let locale: Locale
    private let now: @Sendable () -> Date
    private var fetchedAt: Date?
    private var accounts: [Account] = []
    private var order = AccountOrder()
    /// Whether `order` starts from what the store holds (or the store holds nothing). False after a failed read: the
    /// store is read again before any write, and never written over while it stays unreadable.
    private var orderWasRead = false
    /// The reorders made while the order could not be read: replayed, in order, on top of the stored order once it can
    /// be (as `InvestmentsModel` does), then saved.
    private var unsaved: [(inout AccountOrder) -> Void] = []

    public init(
        client: APIClient, store: any AccountOrderStore, locale: Locale = .current,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.now = now
        self.client = client
        self.store = store
        self.locale = locale
        readOrderIfNeeded()
    }

    /// Reads the stored order while it has not been read yet: the model is built at launch, when the file may be
    /// locked (complete Data Protection), so a later refresh or write reads it again.
    /// - Returns: true when this call read it after an earlier failure; `order` then holds the stored order with
    ///   this session's reorders replayed on top, and the caller saves it.
    @discardableResult
    private func readOrderIfNeeded() -> Bool {
        guard !orderWasRead else { return false }
        switch store.load() {
        case .stored(var saved):
            for earlier in unsaved { earlier(&saved) }
            order = saved
        case .absent, .corrupt:
            for earlier in unsaved { earlier(&order) }
        case .unavailable: return false
        }
        orderWasRead = true
        return true
    }

    /// A line when the last reload failed and the list on screen is older: says how old it is. nil when the list is
    /// current or there is none.
    public func staleNotice(at date: Date) -> String? {
        guard error != nil, presentation != nil, let fetchedAt else { return nil }
        return "Accounts could not be refreshed: last updated \(DataAge(from: fetchedAt, to: date).phrase)."
    }

    public func refresh() async {
        isLoading = true
        defer { isLoading = false }
        if readOrderIfNeeded() {
            if !unsaved.isEmpty { orderIsSaved = store.save(order) }
            unsaved = []
            if !accounts.isEmpty { rebuild() }
        }
        do {
            accounts = try await client.accounts()
            fetchedAt = now()
            rebuild()
            let summary = try await client.summary()
            connectionsNeedingAttention = summary.connections.filter(\.needsAttention)
            error = nil
        } catch .cancelled {
            return
        } catch {
            self.error = error
        }
    }

    /// Moves groups among the ones on screen (`move(fromOffsets:toOffset:)` of a `List`); empty groups keep their slots.
    public func moveGroups(fromOffsets offsets: IndexSet, toOffset: Int) {
        guard let presentation else { return }
        let visible = presentation.groups.map(\.group)
        let moved = AccountOrder.moved(visible, fromOffsets: offsets, toOffset: toOffset)
        commit { order in
            var full = AccountsPresentation.ordered(AccountGroup.allCases, by: order.groups) { $0.rawValue }
            var next = moved.makeIterator()
            for index in full.indices where visible.contains(full[index]) { full[index] = next.next() ?? full[index] }
            let known = Set(full.map(\.rawValue))
            order.groups = full.map(\.rawValue) + order.groups.filter { !known.contains($0) }
        }
    }

    /// Moves accounts inside one group, in the order shown.
    public func moveAccounts(in group: AccountGroup, fromOffsets offsets: IndexSet, toOffset: Int) {
        guard let rows = presentation?.groups.first(where: { $0.group == group })?.rows else { return }
        let ids = AccountOrder.moved(rows.map(\.id), fromOffsets: offsets, toOffset: toOffset)
        commit { $0.accounts[group.rawValue] = ids }
    }

    private func commit(_ change: @escaping (inout AccountOrder) -> Void) {
        if readOrderIfNeeded() { unsaved = [] }
        change(&order)
        if !orderWasRead { unsaved.append(change) }
        rebuild()
        orderIsSaved = orderWasRead && store.save(order)
    }

    private func rebuild() {
        presentation = AccountsPresentation(accounts: accounts, order: order, locale: locale)
    }
}
