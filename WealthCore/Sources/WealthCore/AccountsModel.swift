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
    /// Whether the last attempt to fetch the accounts failed (not the connections call): only then is the list stale.
    private var accountsFailed = false
    /// Counts the reloads started (and the lists handed over by the summary): an answer older than the latest one is
    /// dropped, so a slow reload never overwrites a newer list. `inFlight` keeps `isLoading` true until all are done.
    private var generation = 0
    private var inFlight = 0
    private var accounts: [Account] = []
    /// The types the user set on credits (#143).
    private var creditTypes: [Int: CreditType] = [:]
    /// The user's properties (#144, #168).
    private var properties = PropertyBook.empty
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

    /// The accounts of one bank connection, from the list held now; nil while nothing was loaded (#123).
    func presentation(forConnection id: Int) -> AccountsPresentation? {
        presentation == nil
            ? nil
            : AccountsPresentation(
                accounts: accounts, order: order, locale: locale, connection: id, creditTypes: creditTypes)
    }

    /// A line when the last reload failed and the list on screen is older: says how old it is. nil when the list is
    /// current or there is none.
    public func staleNotice(at date: Date) -> String? {
        guard accountsFailed, presentation != nil, let fetchedAt else { return nil }
        return "Accounts could not be refreshed: last updated \(DataAge(from: fetchedAt, to: date).phrase)."
    }

    /// Takes the accounts the summary refresh fetched (or its error), so this screen shows the set the totals use.
    public func apply(_ fetched: Result<[Account], APIError>, summary: Summary) {
        switch fetched {
        case .success(let rows):
            generation += 1
            accounts = rows
            fetchedAt = now()
            accountsFailed = false
            error = nil
            rebuild()
        case .failure(let failure):
            // Not a newer list: a reload in flight keeps its right to answer, and flags the list itself if it fails.
            if inFlight == 0 { accountsFailed = true }
            error = failure
        }
        connectionsNeedingAttention = summary.connections.filter(\.needsAttention)
    }

    /// Takes the types the user set on credits: the worth tile follows at once (#143).
    func apply(creditTypes types: [Int: CreditType]) {
        guard types != creditTypes else { return }
        creditTypes = types
        if presentation != nil { rebuild() }
    }

    /// Takes the user's properties: the worth tile follows at once (#168).
    func apply(properties book: PropertyBook) {
        guard book != properties else { return }
        properties = book
        if presentation != nil { rebuild() }
    }

    /// The banner for the last error, worded for what is stale: the list (with its age) or only the connections.
    public func bannerText(at date: Date) -> String? {
        guard let error else { return nil }
        guard presentation != nil else { return error.userMessage }
        if let stale = staleNotice(at: date) { return "\(error.userMessage) Showing the last values. \(stale)" }
        // The list is fresh: only the connections to repair could not be checked.
        return "\(error.userMessage) Bank connection status could not be refreshed."
    }

    public func refresh() async {
        generation += 1
        let mine = generation
        inFlight += 1
        isLoading = true
        defer {
            inFlight -= 1
            isLoading = inFlight > 0
        }
        if readOrderIfNeeded() {
            if !unsaved.isEmpty { orderIsSaved = store.save(order) }
            unsaved = []
            if !accounts.isEmpty { rebuild() }
        }
        do {
            let rows = try await client.accounts()
            guard mine == generation else { return }
            accounts = rows
            fetchedAt = now()
            accountsFailed = false
            rebuild()
            do {
                let summary = try await client.summary()
                guard mine == generation else { return }
                connectionsNeedingAttention = summary.connections.filter(\.needsAttention)
                error = nil
            } catch .cancelled {
                return
            } catch {
                guard mine == generation else { return }
                self.error = error
            }
        } catch .cancelled {
            return
        } catch {
            guard mine == generation else { return }
            accountsFailed = true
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
        presentation = AccountsPresentation(
            accounts: accounts, order: order, locale: locale, creditTypes: creditTypes, properties: properties)
    }
}
