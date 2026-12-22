import Foundation
import Testing

@testable import WealthCore

/// The Spending screen on the session's own models: the feed and the user data of one synthetic backend.
@MainActor
private struct Household {
    let transport: UserDataTransport
    let session: WealthSession
    let setup: Setup
    var model: SpendingModel { session.spending }

    /// - Parameter knowsAccounts: the summary was refreshed once, so its accounts are known.
    init(
        transport: UserDataTransport = UserDataTransport(), userData: any UserDataStore = InMemoryUserDataStore(),
        cache: (any SummaryCache)? = nil, withCategories: Bool = true, knowsAccounts: Bool = true
    ) async throws {
        self.transport = transport
        let setup = Setup()
        self.setup = setup
        session = WealthSession(
            client: transport.client(), orderStore: NoOrderStore(), cache: cache, userDataStore: userData,
            editQueueStore: InMemoryEditQueueStore(), classificationStore: InMemoryClassificationStore(),
            historyStore: InMemoryBalanceHistoryStore(), locale: Locale(identifier: "en_US_POSIX"),
            now: { historyInstant("2026-12-09T12:00:00+00:00") }, isCurrent: { setup.isCurrent })
        if withCategories {
            for (id, label) in [("groceries", "Groceries"), ("home", "Home")] {
                try await transport.otherDevice([write(id, label)])
            }
        }
        if knowsAccounts {
            await session.summary.refresh()
            await session.userData.finishSync()
        }
    }

    func write(_ id: String, _ label: String) -> Edit {
        CategoryEdits.write(
            UserCategory(id: id, label: label, kind: .spending), madeAt: "2026-12-09T10:00:00Z",
            newID: UserDataModel.newEditID)
    }

    var rows: [SpendingPresentation.Row] {
        guard case .content(let p) = model.state else { return [] }
        return p.rows
    }

    var firstUncategorised: Int? {
        model.detail(.uncategorised, side: .spending)?.days.first?.rows.first?.id
    }
}

/// Whether the address and the certificate are still those of the session.
@MainActor
private final class Setup {
    var isCurrent = true
}

private struct NoOrderStore: AccountOrderStore {
    func load() -> AccountOrderLoad { .absent }
    func save(_ order: AccountOrder) -> Bool { true }
}

@MainActor
@Suite("Spending screen on the user data (#38, #111)")
struct SpendingUserDataTests {
    @Test("the hint waits for the user data; the categories of the backend are there after a refresh")
    func pull() async throws {
        let h = try await Household(knowsAccounts: false)
        #expect(!h.session.userData.hasCategoryData && !h.model.showsFirstCategoryHint)
        await h.model.refresh()
        #expect(h.session.userData.hasCategoryData && !h.model.showsFirstCategoryHint)
        #expect(Set(h.model.categoryBook.categories.keys) == ["groceries", "home"])
    }

    @Test("recategorising shows at once, is sent, and survives the next pull; taking it away too")
    func recategorise() async throws {
        let h = try await Household()
        await h.model.refresh()
        let id = try #require(h.firstUncategorised)
        h.model.recategorise(id, to: "groceries")
        await h.model.settled()
        #expect(h.rows.first { $0.id == .category("groceries") }?.count == 1)
        await h.session.userData.finishSync()
        await h.model.settled()
        #expect(h.session.userData.pendingCount == 0 && h.model.refusal == nil)
        await h.model.refresh()
        #expect(h.model.categoryBook.transactionCategories == [id: "groceries"])
        h.model.recategorise(id, to: nil)
        await h.model.settled()
        #expect(h.model.categoryBook.transactionCategories.isEmpty)
        await h.session.userData.finishSync()
        await h.model.settled()
        await h.model.refresh()
        #expect(h.rows.map(\.id) == [.uncategorised])
    }

    @Test("offline: kept and shown, with a line that says so, then sent")
    func offline() async throws {
        let h = try await Household()
        await h.model.refresh()
        let id = try #require(h.firstUncategorised)
        h.transport.editsStatus = 503
        h.model.recategorise(id, to: "home")
        await h.model.settled()
        await h.session.userData.finishSync()
        await h.model.settled()
        #expect(h.rows.contains { $0.id == .category("home") })
        #expect(h.model.banner?.contains("Your changes are kept and sent again at the next refresh.") == true)
        h.transport.editsStatus = nil
        await h.model.refresh()
        #expect(h.session.userData.pendingCount == 0 && h.model.banner == nil)
    }

    @Test("refused (the category was deleted on another device): the previous category is back, with the reason")
    func refused() async throws {
        let h = try await Household()
        await h.model.refresh()
        let id = try #require(h.firstUncategorised)
        h.model.recategorise(id, to: "groceries")
        await h.model.settled()
        await h.session.userData.finishSync()
        await h.model.settled()
        try await h.transport.otherDevice([
            Edit(
                id: "gone", kind: "category", item: .string("home"), field: "data", op: .clear, value: nil,
                madeAt: "2026-12-09T11:00:00Z")
        ])
        h.model.recategorise(id, to: "home")
        await h.model.settled()
        await h.session.userData.finishSync()
        await h.model.settled()
        #expect(h.model.categoryBook.category(of: id)?.id == "groceries")
        #expect(
            h.model.refusal
                == "A category change was not saved: the backend does not have this category any more. "
                + "The previous category is back.")
        h.model.dismissRefusal()
        #expect(h.model.refusal == nil && h.session.userData.rejections.isEmpty)
    }

    @Test("the refusal of another kind of data is not this screen's to show or dismiss")
    func otherKinds() async throws {
        let h = try await Household()
        h.session.userData.enqueue([loanTypeEdit("l1", "mortgage", account: 101)])  // a current account
        await h.session.userData.finishSync()
        await h.model.settled()
        #expect(h.session.userData.rejections.count == 1)
        #expect(h.model.refusal == nil)
        h.model.dismissRefusal()
        #expect(h.session.userData.rejections.count == 1)
    }

    @Test("a new category and its first transaction are accepted in one batch")
    func create() async throws {
        let h = try await Household()
        await h.model.refresh()
        let id = try #require(h.firstUncategorised)
        let sent = h.transport.sentBatches.count
        #expect(h.model.createCategory(CategoryDraft(label: "Leisure", kind: .spending), for: id) == nil)
        await h.session.userData.finishSync()
        await h.model.settled()
        #expect(h.transport.sentBatches.count == sent + 1 && h.model.refusal == nil)
        await h.model.refresh()
        #expect(h.model.categoryBook.category(of: id)?.label == "Leisure")
    }

    // MARK: The session's own model (#38)

    @Test("the session's screen reads the summary's accounts, also from the cache of an earlier launch")
    func accountsOfTheSummary() async throws {
        let cache = SpendingCache()
        let first = try await Household(cache: cache)
        await first.model.refresh()
        #expect(!first.rows.isEmpty)
        #expect(first.session.summary.knownAccounts?.count == cache.stored?.accounts?.count)
        // relaunched without a network: the summary has them, nothing was fetched
        let offline = try await Household(cache: cache, knowsAccounts: false)
        #expect(offline.session.summary.knownAccounts?.isEmpty == false)
        let none = try await Household(knowsAccounts: false)
        #expect(none.session.summary.knownAccounts == nil)
    }

    @Test("the entry: not before something is known, there once the user data answered")
    func entry() async throws {
        let h = try await Household(knowsAccounts: false)
        #expect(!h.model.isOffered)
        await h.session.summary.refresh()
        #expect(await eventually { h.model.isOffered })
    }

    @Test("a backend without /api/user-data has no entry, even with user data on the phone, until it has the route")
    func entryWithoutTheRoute() async throws {
        let transport = UserDataTransport()
        transport.readStatus = 404
        let h = try await Household(transport: transport)
        #expect(!h.model.isOffered)
        let kept = UserDataMirror(syncedAt: historyInstant("2026-12-08T12:00:00+00:00"))
        let known = try await Household(
            transport: transport, userData: InMemoryUserDataStore(kept), knowsAccounts: false)
        #expect(known.model.isOffered)
        await known.session.summary.refresh()
        #expect(await eventually { !known.model.isOffered })
        transport.readStatus = nil
        await known.session.summary.refresh()
        #expect(await eventually { known.model.isOffered })
    }

    @Test("any other error says nothing about the route: the entry shows and the screen explains")
    func entryOnAnError() async throws {
        let transport = UserDataTransport()
        transport.readStatus = 500
        let h = try await Household(transport: transport)
        #expect(h.model.isOffered && h.model.banner != nil)
        // the edits refused with a 404 while the reading works: the categories are served
        transport.readStatus = nil
        transport.editsStatus = 404
        await h.model.refresh()
        h.model.recategorise(try #require(h.firstUncategorised), to: "home")
        await h.session.userData.finishSync()
        #expect(h.model.isOffered)
    }

    @Test("figures that land after the setup changed are dropped, and no edit is taken any more")
    func oldSession() async throws {
        let h = try await Household()
        await h.model.refresh()
        let id = try #require(h.firstUncategorised)
        let before = h.rows
        h.setup.isCurrent = false
        h.model.period = .year
        h.model.recategorise(id, to: "home")
        await h.model.settled()
        #expect(h.rows == before && h.session.userData.pendingCount == 0)
    }
}

private final class SpendingCache: SummaryCache, @unchecked Sendable {
    @Guarded private(set) var stored: CachedSummary?
    func load() -> CachedSummary? { stored }
    func save(_ value: CachedSummary) { stored = value }
}
