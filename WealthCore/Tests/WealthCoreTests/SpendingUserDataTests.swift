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
        cache: (any SummaryCache)? = nil, withCategories: Bool = true, knowsAccounts: Bool = true,
        line: Line? = nil, transactions: any TransactionMirrorStore = InMemoryTransactionMirrorStore(),
        queue: any EditQueueStore = InMemoryEditQueueStore(),
        classification: any ClassificationStore = InMemoryClassificationStore(),
        scope: any AnalysisScopeStore = InMemoryAnalysisScopeStore(), client: APIClient? = nil
    ) async throws {
        self.transport = transport
        let setup = Setup()
        self.setup = setup
        session = WealthSession(
            client: client ?? line?.client() ?? transport.client(), orderStore: NoOrderStore(), cache: cache,
            transactionStore: transactions, userDataStore: userData, editQueueStore: queue,
            classificationStore: classification,
            historyStore: InMemoryBalanceHistoryStore(), spendingScopeStore: scope,
            locale: Locale(identifier: "en_US_POSIX"),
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

/// What is between the phone and the backend, for every route at once.
private final class Line: Transport, @unchecked Sendable {
    enum State { case open, down, silent }
    private let backend: UserDataTransport
    @Guarded var state = State.open
    @Guarded private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Requests sent and not answered.
    var waitingCount: Int { waiting.count }

    init(_ backend: UserDataTransport, _ state: State = .open) {
        self.backend = backend
        self.state = state
    }

    func client() -> APIClient {
        // swift-format-ignore: NeverUseForceTry
        APIClient(baseURL: try! BackendURL("https://wealth.example.com"), transport: self, hasIdentity: { true })
    }

    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        if state == .silent { await withCheckedContinuation { waiting.append($0) } }
        if state == .down { throw .unreachable }
        return try await backend.send(request)
    }

    func set(_ next: State) {
        state = next
        let released = waiting
        waiting = []
        for one in released { one.resume() }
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

    // MARK: Before the network answers, and without it

    @Test("what the phone holds shows while every request still waits for an answer")
    func contentBeforeTheNetwork() async throws {
        let (cache, transactions) = (SpendingCache(), InMemoryTransactionMirrorStore())
        let earlier = try await Household(cache: cache, transactions: transactions)
        await earlier.model.refresh()
        let line = Line(earlier.transport, .silent)
        let h = try await Household(
            transport: earlier.transport, cache: cache, withCategories: false, knowsAccounts: false, line: line,
            transactions: transactions)
        let refresh = Task { await h.model.refresh() }
        #expect(await eventually { line.waitingCount == 2 })
        #expect(await eventually { !h.rows.isEmpty })
        #expect(line.waitingCount == 2)
        line.set(.down)
        await refresh.value

        // nothing on the phone: loading, until the answer
        let nothing = Line(earlier.transport, .silent)
        let empty = try await Household(
            transport: earlier.transport, cache: cache, withCategories: false, knowsAccounts: false, line: nothing)
        let first = Task { await empty.model.refresh() }
        #expect(await eventually { nothing.waitingCount == 2 })
        #expect(empty.model.state == .loading)
        nothing.set(.open)
        await first.value
        #expect(!empty.rows.isEmpty)
    }

    @Test(
        "no network at all: the change shows, the banner says the data is old and the change is kept, then it is sent")
    func everythingOffline() async throws {
        let transport = UserDataTransport()
        let line = Line(transport)
        let h = try await Household(transport: transport, line: line)
        await h.model.refresh()
        #expect(h.model.banner == nil)
        let id = try #require(h.firstUncategorised)
        line.set(.down)
        await h.model.refresh()
        let old = "Backend unreachable. Showing the transactions kept on this iPhone."
        #expect(h.model.banner == old)
        h.model.recategorise(id, to: "home")
        await h.session.userData.finishSync()
        await h.model.refresh()
        #expect(h.rows.contains { $0.id == .category("home") })
        #expect(h.model.banner == old + " Your changes are kept and sent again at the next refresh.")
        #expect(h.model.unsavedNotice == nil)
        line.set(.open)
        await h.model.refresh()
        #expect(h.session.userData.pendingCount == 0 && h.model.banner == nil)
        #expect(h.model.categoryBook.category(of: id)?.id == "home")
    }

    @Test("a change that could not be written on the phone is said, and not called kept")
    func queueNotSaved() async throws {
        let transport = UserDataTransport()
        let line = Line(transport)
        let queue = ScriptedEditQueueStore()
        let h = try await Household(transport: transport, line: line, queue: queue)
        await h.model.refresh()
        let id = try #require(h.firstUncategorised)
        line.set(.down)
        queue.isWritable = false
        // a change of another kind is its own screen's to say
        h.session.userData.enqueue([loanTypeEdit("l1", "mortgage")])
        await h.session.userData.finishSync()
        #expect(!h.session.userData.queueIsSaved && h.model.unsavedNotice == nil)
        h.model.recategorise(id, to: "home")
        await h.session.userData.finishSync()
        await h.model.refresh()
        #expect(
            h.model.unsavedNotice
                == "Your changes could not be kept on this iPhone: they are lost if the app closes before they sync.")
        #expect(h.model.banner == "Backend unreachable. Showing the transactions kept on this iPhone.")
        queue.isWritable = true
        await h.model.refresh()
        #expect(h.model.unsavedNotice == nil)
    }

    @Test("the certificate refused for the user data alone still offers the settings")
    func certificateOfTheUserData() async throws {
        let h = try await Household()
        await h.model.refresh()
        #expect(!h.model.needsCertificate)
        h.transport.readError = .certificateRefused
        await h.model.refresh()
        #expect(h.session.transactions.error == nil)
        #expect(h.model.needsCertificate && h.model.banner != nil)
    }

    // MARK: A category refused with what was put in it

    @Test("a sub-category whose parent was deleted elsewhere: refused with its transactions, and all goes back")
    func refusedWithItsTransactions() async throws {
        let transport = UserDataTransport()
        let line = Line(transport)
        let h = try await Household(transport: transport, line: line)
        await h.model.refresh()
        let day = try #require(h.model.detail(.uncategorised, side: .spending)).days.flatMap(\.rows)
        let (first, second) = (day[0].id, day[1].id)
        h.model.recategorise(first, to: "groceries")
        await h.session.userData.finishSync()
        // offline: a child of Home, with two transactions
        line.set(.down)
        #expect(
            h.model.createCategory(CategoryDraft(label: "Garden", kind: .spending, parent: "home"), for: first) == nil)
        let garden = try #require(h.model.categoryBook.categories.values.first { $0.label == "Garden" }).id
        h.model.recategorise(second, to: garden)
        await h.model.settled()
        #expect(h.rows.first { $0.id == .category("home") }?.count == 2)
        // meanwhile Home is deleted on another device
        try await transport.otherDevice([
            Edit(
                id: "gone", kind: "category", item: .string("home"), field: "data", op: .clear, value: nil,
                madeAt: "2026-12-09T11:00:00Z")
        ])
        line.set(.open)
        await h.session.userData.finishSync()
        await h.model.refresh()
        #expect(h.model.categoryBook.categories.keys.sorted() == ["groceries"])
        #expect(h.model.categoryBook.transactionCategories == [first: "groceries"])
        #expect(h.rows.first { $0.id == .category("groceries") }?.count == 1)
        // the cause once, not what follows from it
        #expect(
            h.model.refusal
                == "3 category changes were not saved: the backend does not have the parent category any more. "
                + "The previous values are back.")
    }

    @Test(
        "the synthetic backend places a category as the backend does (store.py, _category_error)",
        arguments: [
            ("new", "groceries", nil as String?), ("new", "nope", "unknown parent"), ("new", "gone", "unknown parent"),
            ("new", "bakery", "parent is itself a child"), ("groceries", "home", "more than two levels"),
            ("home", "home", "parent is the category itself"),
        ])
    func placement(id: String, parent: String, reason: String?) async throws {
        let client = UserDataTransport().client()
        func write(_ edit: String, _ id: String, _ parent: String?) -> Edit {
            CategoryEdits.write(
                UserCategory(id: id, label: id, kind: .spending, parent: parent), madeAt: "2026-12-09T10:00:00Z",
                newID: { edit })
        }
        let delete = Edit(
            id: "e5", kind: "category", item: .string("gone"), field: "data", op: .clear, value: nil,
            madeAt: "2026-12-09T10:00:00Z")
        let setUp = try await client.sendEdits([
            write("e1", "groceries", nil), write("e2", "home", nil), write("e3", "bakery", "groceries"),
            write("e4", "gone", nil), delete,
        ])
        #expect(setUp.allSatisfy { $0.status == "applied" })
        let result = try await client.sendEdits([write("e6", id, parent)])
        #expect(result.first?.reason == reason)
    }

    // MARK: Accounts counted (#37)

    @Test("investment accounts are left out from the start; a switch applies at once and is there at the next launch")
    func accountChoice() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scope-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = UserDataTransport()
        let h = try await Household(transport: transport, scope: FileAnalysisScopeStore(directory: directory))
        await h.model.refresh()
        // the synthetic household: PEA 105, life insurance 106, employee savings 107
        let choice = try #require(h.model.accountChoice)
        #expect(choice.text == "5 of 8 accounts counted, 3 left out" && !choice.isChanged)
        let rows = choice.banks.flatMap(\.rows)
        #expect(Set(rows.filter { !$0.isCounted }.map(\.id)) == [105, 106, 107])
        #expect(rows.first { $0.id == 105 }?.detail == "PEA")
        #expect(choice.banks.map(\.title) == ["Banque Exemple", "Courtier Test", "Epargne Salariale Test"])
        h.model.period = .previousMonth
        await h.model.settled()
        guard case .content(let before) = h.model.state else { return #expect(Bool(false), "no content") }
        #expect(before.movedNote?.contains("200") == true)

        #expect(h.model.setAccount(105, counted: true))
        await h.model.settled()
        guard case .content(let after) = h.model.state else { return #expect(Bool(false), "no content") }
        #expect(after.movedNote == nil && after.totalText != before.totalText)
        #expect(h.model.accountChoice?.text == "6 of 8 accounts counted, 2 left out")

        let relaunched = try await Household(
            transport: transport, withCategories: false, scope: FileAnalysisScopeStore(directory: directory))
        #expect(relaunched.model.accountChoice?.isChanged == true)
        #expect(relaunched.model.accountChoice?.text == "6 of 8 accounts counted, 2 left out")
        relaunched.model.resetAccounts()
        #expect(
            relaunched.model.accountChoice?.text == choice.text && relaunched.model.accountChoice?.isChanged == false)
        let again = try await Household(
            transport: transport, withCategories: false, scope: FileAnalysisScopeStore(directory: directory))
        #expect(again.model.accountChoice?.isChanged == false)
    }

    @Test("the last account counted cannot be switched off")
    func lastAccount() async throws {
        let h = try await Household()
        await h.model.refresh()
        for id in [102, 103, 104, 108] { #expect(h.model.setAccount(id, counted: false)) }
        #expect(!h.model.setAccount(101, counted: false))
        #expect(h.model.accountChoice?.text == "1 of 8 accounts counted, 7 left out")
        #expect(h.model.accountChoice?.banks.flatMap(\.rows).first { $0.id == 101 }?.isLocked == true)
    }

    @Test("the envelope the user set in Investments decides, and a change there follows at once")
    func ownClassification() async throws {
        var overrides = ClassificationOverrides()
        overrides.setEnvelope(.current, forAccount: 105)
        let h = try await Household(classification: InMemoryClassificationStore(overrides))
        await h.model.refresh()
        #expect(h.model.accountChoice?.text == "6 of 8 accounts counted, 2 left out")
        await h.session.investments.refresh()
        let portfolio = try #require(h.session.investments.portfolio)
        let inEnvelopes: [AccountHoldings] = portfolio.envelopes.flatMap(\.accounts)
        let holdings: [AccountHoldings] = inEnvelopes + portfolio.accounts
        let account = try #require(holdings.first { $0.accountID == 105 })
        h.session.investments.setEnvelope(nil, for: account)
        #expect(h.model.accountChoice?.text == "5 of 8 accounts counted, 3 left out")
    }

    @Test("a choice file that cannot be read yet is never written over; what is chosen meanwhile is added to it")
    func lockedChoice() async throws {
        let store = LockedScopeStore(AnalysisScope(accounts: .withoutInvestments(included: [106])))
        let h = try await Household(scope: store)
        #expect(h.model.setAccount(105, counted: true))
        #expect(store.saves == 0 && h.model.accountsNotice != nil)
        store.isReadable = true
        await h.model.refresh()
        #expect(store.stored?.accounts == .withoutInvestments(included: [105, 106]))
        #expect(h.model.accountsNotice == nil)
        store.isWritable = false
        #expect(h.model.setAccount(107, counted: true))
        #expect(
            h.model.accountsNotice
                == "Your choice of accounts could not be kept on this iPhone: it is lost when the app closes.")
    }

    @Test("choices replayed on a file that was locked never leave zero account")
    func lockedChoiceKeepsOne() async throws {
        let only = AnalysisScope(accounts: .accounts([101]))
        let store = LockedScopeStore(only)
        let h = try await Household(scope: store)
        // allowed on the default shown meanwhile, where four others are counted
        #expect(h.model.setAccount(101, counted: false))
        store.isReadable = true
        await h.model.refresh()
        #expect(h.model.accountChoice?.text == "1 of 8 accounts counted, 7 left out")
        #expect(store.stored == only)

        // with another one switched on, the removal is the user's and stands
        let second = LockedScopeStore(only)
        let other = try await Household(scope: second)
        #expect(other.model.setAccount(101, counted: false))
        #expect(other.model.setAccount(102, counted: false) && other.model.setAccount(102, counted: true))
        second.isReadable = true
        await other.model.refresh()
        #expect(second.stored?.accounts == .accounts([102]))
    }

    @Test("a classification file locked at launch is read again by a refresh of this screen, without the positions")
    func lockedClassification() async throws {
        var overrides = ClassificationOverrides()
        overrides.setEnvelope(.current, forAccount: 105)
        let store = LockedClassificationStore(overrides)
        let h = try await Household(classification: store)
        await h.model.refresh()
        #expect(h.model.accountChoice?.text == "5 of 8 accounts counted, 3 left out")
        store.isReadable = true
        await h.model.refresh()
        #expect(h.model.accountChoice?.text == "6 of 8 accounts counted, 2 left out")
        #expect(!h.transport.log.contains { $0.contains("/api/investments") })
    }

    @Test("the certificate refused for the user data is not hidden by another error of the transactions")
    func certificateBehindAnotherError() async throws {
        let transport = UserDataTransport()
        let line = FeedDown(transport)
        let h = try await Household(transport: transport, client: line.client())
        await h.model.refresh()
        #expect(!h.model.needsCertificate && h.model.banner != nil)
        transport.readError = .certificateRefused
        await h.model.refresh()
        #expect(h.session.transactions.error == .unreachable)
        #expect(h.model.needsCertificate)
        // the button comes with the words that explain it
        let words = try #require(h.session.userData.banner)
        #expect(h.model.banner?.hasSuffix(words) == true)
    }

    @Test("a category opened while nothing can be computed says why, not that it is empty")
    func detailWithoutAccounts() async throws {
        let h = try await Household(knowsAccounts: false)
        #expect(h.model.detailState(.uncategorised, side: .spending) == .loading)
        await h.model.refresh()
        #expect(
            h.model.detailState(.uncategorised, side: .spending)
                == .unavailable("Your accounts are not loaded yet. Refresh the Summary first."))
        await h.session.summary.refresh()
        await h.model.refresh()
        guard case .content(let detail) = h.model.detailState(.uncategorised, side: .spending) else {
            return #expect(Bool(false), "no content")
        }
        #expect(detail.title == "Uncategorised")
        #expect(h.model.detailState(.category("home"), side: .spending) == .gone)
    }

    @Test("a file that cannot be reached is not a missing one: nothing is written over it")
    func scopeFileOutOfReach() throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("scope-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: place) }
        #expect(FileAnalysisScopeStore(directory: place).load() == .absent)
        // a file where the folder should be: the path fails for another reason than "no such file"
        try Data("x".utf8).write(to: place)
        let store = FileAnalysisScopeStore(directory: place)
        #expect(store.load() == .unavailable)
        #expect(!store.save(AnalysisScope()))
    }

    @Test("a choice made after the setup changed is not written: the wipe stays a wipe")
    func choiceOfAnOldSession() async throws {
        let store = LockedScopeStore(nil)
        store.isReadable = true
        let h = try await Household(scope: store)
        h.setup.isCurrent = false
        #expect(!h.model.setAccount(105, counted: true))
        h.model.resetAccounts()
        #expect(store.saves == 0)
    }

    @Test("the file: damaged, it gives the default; the certificate takes it away, a new address does not")
    func scopeFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scope-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileAnalysisScopeStore(directory: directory)
        #expect(store.load() == .absent)
        let scope = AnalysisScope(accounts: .withoutInvestments(included: [3]))
        #expect(store.save(scope) && store.load() == .stored(scope))
        OnDeviceBankData.wipeBackendData(in: directory)
        #expect(store.load() == .stored(scope))
        try Data("x".utf8).write(to: store.fileURL)
        #expect(store.load() == .absent)
        #expect(store.save(scope))
        OnDeviceBankData.wipe(in: directory)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    // MARK: Starter categories (#9)

    @Test("the starter list: added on demand only, once, whatever the taps and the devices")
    func starter() async throws {
        let transport = UserDataTransport()
        let h = try await Household(transport: transport, withCategories: false)
        await h.model.refresh()
        #expect(h.model.categoryBook.categories.isEmpty && h.model.offersStarterCategories)
        // another device of the user, that has not synced since
        let other = try await Household(transport: transport, withCategories: false)
        await other.model.refresh()
        h.model.addStarterCategories()
        h.model.addStarterCategories()
        #expect(h.model.categoryBook.categories.count == 12 && !h.model.offersStarterCategories)
        await h.session.userData.finishSync()
        #expect(h.model.refusal == nil)
        other.model.addStarterCategories()
        await other.session.userData.finishSync()
        await other.model.refresh()
        #expect(other.model.categoryBook.categories.count == 12 && other.model.refusal == nil)
    }
}

private final class SpendingCache: SummaryCache, @unchecked Sendable {
    @Guarded private(set) var stored: CachedSummary?
    func load() -> CachedSummary? { stored }
    func save(_ value: CachedSummary) { stored = value }
}

private final class LockedScopeStore: AnalysisScopeStore, @unchecked Sendable {
    @Guarded var stored: AnalysisScope?
    @Guarded var isReadable = false
    @Guarded var isWritable = true
    @Guarded private(set) var saves = 0
    init(_ stored: AnalysisScope?) { self.stored = stored }
    func load() -> AnalysisScopeLoad {
        guard isReadable else { return .unavailable }
        return stored.map { .stored($0) } ?? .absent
    }
    func save(_ scope: AnalysisScope) -> Bool {
        guard isWritable else { return false }
        saves += 1
        stored = scope
        return true
    }
}

private final class LockedClassificationStore: ClassificationStore, @unchecked Sendable {
    @Guarded var stored: ClassificationOverrides
    @Guarded var isReadable = false
    init(_ stored: ClassificationOverrides) { self.stored = stored }
    func load() -> ClassificationOverrides? { isReadable ? stored : nil }
    func save(_ overrides: ClassificationOverrides) -> Bool {
        stored = overrides
        return true
    }
}

/// The transactions feed cannot be reached, the rest can.
private struct FeedDown: Transport {
    let backend: UserDataTransport
    init(_ backend: UserDataTransport) { self.backend = backend }

    func client() -> APIClient {
        // swift-format-ignore: NeverUseForceTry
        APIClient(baseURL: try! BackendURL("https://wealth.example.com"), transport: self, hasIdentity: { true })
    }

    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        if request.url.path == "/api/transactions/feed" { throw .unreachable }
        return try await backend.send(request)
    }
}
