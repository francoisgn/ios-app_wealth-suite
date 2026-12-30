import Foundation
import Testing

@testable import WealthCore

private let us = Locale(identifier: "en_US_POSIX")

/// Serves the synthetic household; `failure` turns every request into that error.
private final class HouseholdTransport: Transport, @unchecked Sendable {
    let backend = SyntheticBackend(today: LocalDay(iso: "2026-12-18")!)
    var failure: APIError?

    func client() -> APIClient {
        // swift-format-ignore: NeverUseForceTry
        APIClient(baseURL: try! BackendURL("https://fixtures.invalid"), transport: self, hasIdentity: { true })
    }

    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        if let failure { throw failure }
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
        let reply = backend.reply(path: request.url.path, query: query)
        return HTTPReply(status: reply.status, body: reply.body)
    }
}

@MainActor
private final class Flag {
    var isOn = true
}

/// Holds computations until told.
private actor Gate {
    private(set) var passed = 0
    private var isOpen = true
    private var held: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { held.count }

    func pass() async {
        if !isOpen { await withCheckedContinuation { held.append($0) } }
        passed += 1
    }

    func close() { isOpen = false }
    func letOne() { if !held.isEmpty { held.removeFirst().resume() } }
    func open() {
        isOpen = true
        while !held.isEmpty { letOne() }
    }
}

/// Waits for a condition another task makes true, at most a few seconds.
@MainActor
private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<5_000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return await condition()
}

@MainActor
private struct Setup {
    let transport = HouseholdTransport()
    let userData: InMemoryCategoryUserData
    let model: SpendingModel

    init(
        book: CategoryBook = sampleBook(), accountsKnown: Bool = true, isLoaded: Bool = true,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        compute: (@Sendable (SpendingModel.Inputs) async -> SpendingAnalysis)? = nil
    ) async throws {
        let client = transport.client()
        let accounts = accountsKnown ? try await client.accounts() : nil
        userData = InMemoryCategoryUserData(book: book, hasCategoryData: isLoaded)
        let clock: @Sendable () -> Date = { historyInstant("2026-12-18T12:00:00+00:00") }
        let ids = EditIDs()
        model = SpendingModel(
            transactions: TransactionsModel(
                client: client, store: InMemoryTransactionMirrorStore(), timeZone: timeZone("UTC"), now: clock),
            accounts: { accounts }, userData: userData, locale: us, timeZone: timeZone("Europe/Paris"), now: clock,
            isCurrent: isCurrent, newID: { ids.next() }, compute: compute ?? SpendingModel.analyse)
    }

    var periodText: String? {
        guard case .content(let p) = model.state else { return nil }
        return p.periodText
    }

    /// The current month's rows of the Spending side.
    var rows: [SpendingPresentation.Row] {
        guard case .content(let p) = model.state else { return [] }
        return p.rows
    }
}

@MainActor
@Suite("Spending screen (#38, #9): the model")
struct SpendingModelTests {
    @Test("from the phone's copy of the transactions: all uncategorised at first, the household's month")
    func content() async throws {
        let s = try await Setup()
        #expect(s.model.state == .loading)
        await s.model.refresh()
        #expect(s.rows.map(\.id) == [.uncategorised])
        #expect(s.rows[0].count > 5)
        s.model.period = .year
        await s.model.settled()
        guard case .content(let year) = s.model.state else { return #expect(Bool(false), "no content") }
        #expect(year.bars.count == 12 && year.averageText != nil)
        s.model.side = .income
        guard case .content(let income) = s.model.state else { return #expect(Bool(false), "no content") }
        #expect(income.side == .income && income.totalText != year.totalText)
    }

    @Test("backend out of reach: an error without data, the kept data with a banner once there is some")
    func errors() async throws {
        let s = try await Setup()
        s.transport.failure = .unreachable
        await s.model.refresh()
        #expect(s.model.state == .unavailable("Pull down to try again."))
        #expect(s.model.banner == "Backend unreachable. No transaction on this iPhone yet.")
        s.transport.failure = nil
        await s.model.refresh()
        #expect(s.model.banner == nil)
        s.transport.failure = .unreachable
        await s.model.refresh()
        #expect(!s.rows.isEmpty)
        #expect(s.model.banner == "Backend unreachable. Showing the transactions kept on this iPhone.")
    }

    @Test("accounts not known: said, never an empty month")
    func noAccounts() async throws {
        let s = try await Setup(accountsKnown: false)
        await s.model.refresh()
        #expect(s.model.state == .unavailable("Your accounts are not loaded yet. Refresh the Summary first."))
    }

    @Test("a cancelled first load does not spin for ever")
    func cancelled() async throws {
        let s = try await Setup()
        s.transport.failure = .cancelled
        await s.model.refresh()
        #expect(s.model.state == .unavailable("Pull down to try again."))
    }

    @Test("the hint shows only once the user data is known to hold no category")
    func hint() async throws {
        let none = try await Setup(book: CategoryBook())
        await none.model.refresh()
        #expect(none.model.showsFirstCategoryHint)
        let unknown = try await Setup(book: CategoryBook(), isLoaded: false)
        await unknown.model.refresh()
        #expect(!unknown.model.showsFirstCategoryHint)
        let some = try await Setup()
        await some.model.refresh()
        #expect(!some.model.showsFirstCategoryHint)
    }

    @Test("recategorising queues one edit and the totals follow at once")
    func recategorise() async throws {
        let s = try await Setup()
        await s.model.refresh()
        let before = s.rows[0]
        let detail = s.model.detail(.uncategorised, side: .spending)!
        let id = detail.days[0].rows[0].id
        s.model.recategorise(id, to: "groceries")
        await s.model.settled()
        #expect(
            s.userData.pending == [
                Edit(
                    id: "e1", kind: "transaction", item: .number(Decimal(id)), field: "category", op: .set,
                    value: .string("groceries"), madeAt: "2026-12-18T13:00:00+01:00")
            ])
        #expect(s.rows.first { $0.id == .category("food") }?.count == 1)
        #expect(s.rows.first { $0.id == .uncategorised }?.count == before.count - 1)
        #expect(s.model.detail(.uncategorised, side: .spending)?.days.flatMap(\.rows).contains { $0.id == id } == false)
        // the same choice again, or a category that does not exist: nothing queued
        s.model.recategorise(id, to: "groceries")
        await s.model.settled()
        s.model.recategorise(id, to: "nope")
        #expect(s.userData.pending.count == 1)
        s.model.recategorise(id, to: nil)
        await s.model.settled()
        #expect(s.userData.pending.last?.op == .clear)
        #expect(s.rows == [before])
    }

    @Test("refused by the backend: the previous category is back, with the reason")
    func refused() async throws {
        let s = try await Setup()
        await s.model.refresh()
        let id = s.model.detail(.uncategorised, side: .spending)!.days[0].rows[0].id
        s.model.recategorise(id, to: "groceries")
        await s.model.settled()
        s.userData.settle()
        #expect(s.model.refusal == nil && s.userData.pending.isEmpty)
        s.model.recategorise(id, to: "home")
        await s.model.settled()
        s.userData.settle(refusing: ["e2": "unknown item"])
        #expect(s.userData.categoryBook.category(of: id)?.id == "groceries")
        #expect(
            s.model.refusal
                == "A category change was not saved: the backend does not have this transaction any more. "
                + "The previous category is back.")
        s.model.dismissRefusal()
        #expect(s.model.refusal == nil)
    }

    @Test("a new category for a transaction: created first, then used, in one go")
    func createForTransaction() async throws {
        let s = try await Setup(book: CategoryBook())
        await s.model.refresh()
        let id = s.model.detail(.uncategorised, side: .spending)!.days[0].rows[0].id
        let draft = CategoryDraft(label: "  Groceries ", kind: .spending)
        #expect(s.model.createCategory(draft, for: id) == nil)
        await s.model.settled()
        #expect(s.userData.pending.map(\.kind) == ["category", "transaction"])
        let created = s.userData.categoryBook.categories.values.first!
        #expect(created.label == "Groceries" && created.parent == nil)
        #expect(s.userData.pending[0].item == .string(created.id))
        #expect(s.userData.pending[0].value == .object(["label": .string("Groceries"), "kind": .string("spending")]))
        #expect(s.rows.contains { $0.title == "Groceries" && $0.count == 1 })
        #expect(!s.model.showsFirstCategoryHint)
        // refused: neither the category nor the choice stays
        s.userData.settle(refusing: Dictionary(uniqueKeysWithValues: s.userData.pending.map { ($0.id, "bad value") }))
        await s.model.settled()
        #expect(s.rows.map(\.id) == [.uncategorised])
        #expect(
            s.model.refusal
                == "2 category changes were not saved: the backend refused them (bad value). The previous values are back."
        )
    }

    @Test(
        "a refusal is said in words, never as a bare code",
        arguments: [
            ("HTTP 413", "the backend could not take the request (HTTP 413)"),
            ("no clear answer", "the backend gave no clear answer"),
            ("unknown category", "the backend does not have this category any more"),
            ("bad made_at", "the date of this iPhone looks wrong"),
            ("rejected", "the backend refused it"),
            ("something new", "the backend refused it (something new)"),
        ])
    func refusalWords(reason: String, words: String) async throws {
        let s = try await Setup()
        s.model.recategorise(1, to: "groceries")
        s.userData.settle(refusing: [s.userData.pending[0].id: reason])
        #expect(s.model.refusal == "A category change was not saved: \(words). The previous category is back.")
    }

    @Test("a sub-category is created under its parent")
    func createChild() async throws {
        let s = try await Setup()
        #expect(
            s.model.createCategory(CategoryDraft(label: "Bakery", kind: .spending, parent: "food"), for: nil) == nil)
        let created = s.model.categoryBook.categories.values.first { $0.label == "Bakery" }
        #expect(created?.parent == "food")
        #expect(
            s.userData.pending.map(\.value) == [
                .object(["label": .string("Bakery"), "kind": .string("spending"), "parent": .string("food")])
            ])
    }

    @Test("a category refused alone: said as such, and it is gone")
    func categoryRefused() async throws {
        let s = try await Setup(book: CategoryBook())
        s.model.createCategory(CategoryDraft(label: "Groceries", kind: .spending), for: nil)
        s.userData.settle(refusing: [s.userData.pending[0].id: "bad value"])
        #expect(
            s.model.refusal == "The category was not saved: the backend refused it (bad value). It is as it was before."
        )
        #expect(s.model.categoryBook.categories.isEmpty)
    }

    @Test("each new category takes a colour the others do not have")
    func colours() async throws {
        let s = try await Setup(book: CategoryBook())
        // ids come as e1, e2…: taken as they come, two of the first seven would share a colour
        for n in 1...CategoryColor.count {
            s.model.createCategory(CategoryDraft(label: "Category \(n)", kind: .spending), for: nil)
        }
        let slots = s.model.categoryBook.categories.keys.map(CategoryColor.slot)
        #expect(Set(slots).count == CategoryColor.count)
    }

    @Test("a slow computation: the figures on screen stay until the new ones, and one that is out of date is dropped")
    func lateResult() async throws {
        let gate = Gate()
        let s = try await Setup(compute: { inputs in
            await gate.pass()
            return await SpendingModel.analyse(inputs)
        })
        await s.model.refresh()
        #expect(s.periodText == "December 2026")
        await gate.close()
        s.model.period = .year
        #expect(await eventually { await gate.waiting == 1 })
        #expect(s.periodText == "December 2026")
        s.model.period = .previousMonth
        await gate.letOne()
        // the year came back after the user had left it: never shown, and the month asked last is computed
        #expect(await eventually { await gate.waiting == 1 })
        #expect(s.periodText == "December 2026")
        await gate.open()
        await s.model.settled()
        #expect(s.periodText == "November 2026")
        #expect(await gate.passed == 3)
    }

    @Test("figures in flight when the setup changes are dropped: they are those of another backend")
    func lateForAnOldSession() async throws {
        let (gate, session) = (Gate(), Flag())
        let s = try await Setup(
            isCurrent: { session.isOn },
            compute: { inputs in
                await gate.pass()
                return await SpendingModel.analyse(inputs)
            })
        await s.model.refresh()
        await gate.close()
        s.model.period = .previousMonth
        #expect(await eventually { await gate.waiting == 1 })
        session.isOn = false
        await gate.open()
        await s.model.settled()
        #expect(await gate.passed == 2)
        #expect(s.periodText == "December 2026")
    }

    @Test("the first load of an empty phone: loading until its figures are ready, never an empty month in between")
    func firstFigures() async throws {
        let gate = Gate()
        await gate.close()
        let s = try await Setup(compute: { inputs in
            await gate.pass()
            return await SpendingModel.analyse(inputs)
        })
        let refresh = Task { await s.model.refresh() }
        #expect(await eventually { await gate.waiting == 1 })
        #expect(s.model.state == .loading)
        await gate.letOne()
        await gate.open()
        await refresh.value
        #expect(!s.rows.isEmpty)
        #expect(await gate.passed == 1)
    }

    @Test("a change made elsewhere reaches the figures without asking")
    func follows() async throws {
        let s = try await Setup()
        await s.model.refresh()
        let id = s.model.detail(.uncategorised, side: .spending)!.days[0].rows[0].id
        s.userData.enqueue(
            CategoryEdits.recategorise(
                [id], to: "home", in: s.userData.categoryBook, madeAt: "2026-12-18T10:00:00Z", newID: { "elsewhere" })!)
        #expect(await eventually { s.rows.contains { $0.id == .category("home") } })
    }

    @Test("a refused certificate is told apart: the fix is in the settings")
    func certificate() async throws {
        let s = try await Setup()
        s.transport.failure = .unreachable
        await s.model.refresh()
        #expect(!s.model.needsCertificate)
        s.transport.failure = .certificateRefused
        await s.model.refresh()
        #expect(s.model.needsCertificate && s.model.banner != nil)
        s.transport.failure = .certificateRequired
        await s.model.refresh()
        #expect(s.model.needsCertificate)
        s.transport.failure = nil
        await s.model.refresh()
        #expect(!s.model.needsCertificate)
    }

    @Test("a draft that is not valid queues nothing")
    func invalidDraft() async throws {
        let s = try await Setup()
        #expect(s.model.createCategory(CategoryDraft(label: " ", kind: .spending), for: nil) == .blankLabel)
        #expect(s.userData.pending.isEmpty)
    }
}

@Suite("Starter categories (#9)")
struct StarterCategoriesTests {
    @Test("the operator's twelve, no children, the same ids on every device, colours as distinct as they can be")
    func list() {
        let all = StarterCategories.all
        #expect(
            all.filter { $0.kind == .spending }.map(\.label) == [
                "Housing", "Groceries", "Restaurants", "Transport", "Health", "Shopping", "Leisure", "Subscriptions",
                "Taxes", "Other",
            ])
        #expect(all.filter { $0.kind == .income }.map(\.label) == ["Salary", "Other income"])
        #expect(all.allSatisfy { $0.parent == nil } && Set(all.map(\.id)).count == 12)
        let slots = all.filter { $0.kind == .spending }.map { CategoryColor.slot(of: $0.id) }
        // seven colours for ten categories: all used, none more than twice
        #expect(Set(slots).count == 7 && Dictionary(grouping: slots) { $0 }.values.allSatisfy { $0.count <= 2 })
        #expect(Set(all.suffix(2).map { CategoryColor.slot(of: $0.id) }).count == 2)
        // an id is stored by the backend: never change one
        #expect(all.map(\.id).first == "starter-housing" && all.map(\.id).last == "starter-other-income")
    }

    @Test(
        "a name already there, whatever its case, accents or level, and a starter category renamed are not added again")
    func missing() {
        var book = sampleBook()  // Food > Groceries, Restaurants; Home; Salary
        let names = StarterCategories.missing(in: book).map(\.label)
        #expect(names.count == 9 && !names.contains("Groceries") && !names.contains("Salary"))
        book = CategoryBook(categories: [
            UserCategory(id: "starter-housing", label: "Maison", kind: .spending),
            UserCategory(id: "x", label: " HEALTH", kind: .spending),
            UserCategory(id: "y", label: "Taxes", kind: .income),
        ])
        let left = StarterCategories.missing(in: book).map(\.label)
        #expect(!left.contains("Housing") && !left.contains("Health") && left.contains("Taxes"))
    }
}

@MainActor
@Suite("Starter categories (#9): the button")
struct StarterCategoriesButtonTests {
    @Test("offered while none of them exists and the user data is known, never added on its own")
    func offered() async throws {
        let unknown = try await Setup(book: CategoryBook(), isLoaded: false)
        #expect(!unknown.model.offersStarterCategories)
        let own = CategoryBook(categories: [UserCategory(id: "x", label: "Bakery", kind: .spending)])
        let some = try await Setup(book: own)
        await some.model.refresh()
        #expect(some.model.offersStarterCategories && some.userData.pending.isEmpty)
        some.model.addStarterCategories()
        #expect(some.userData.pending.count == 12 && Set(some.userData.pending.map(\.id)).count == 12)
        #expect(!some.model.offersStarterCategories)
        #expect(try await !Setup().model.offersStarterCategories)  // Groceries is there
    }

    @Test("some refused: said, with how many, and the others stay")
    func partialRefusal() async throws {
        let s = try await Setup(book: CategoryBook())
        s.model.addStarterCategories()
        let refused = s.userData.pending.prefix(2).map { ($0.id, "bad value") }
        s.userData.settle(refusing: Dictionary(uniqueKeysWithValues: refused))
        #expect(s.model.categoryBook.categories.count == 10)
        #expect(
            s.model.refusal
                == "2 category changes were not saved: the backend refused them (bad value). The previous values are back."
        )
    }
}

@Suite("New category (#9): what the form refuses")
struct CategoryDraftTests {
    private let book = sampleBook()

    @Test("the backend's rules on the label")
    func label() {
        for blank in ["", "   ", "\u{200B}", "\n\t"] {
            #expect(CategoryDraft(label: blank, kind: .spending).problem(in: book) == .blankLabel)
        }
        let hundred = String(repeating: "é", count: 100)
        #expect(CategoryDraft(label: hundred, kind: .spending).problem(in: book) == nil)
        #expect(CategoryDraft(label: hundred + "x", kind: .spending).problem(in: book) == .labelTooLong)
        // the backend counts code points, not what looks like one character
        #expect(
            CategoryDraft(label: String(repeating: "👨‍👩‍👧", count: 30), kind: .spending).problem(in: book) == .labelTooLong)
    }

    @Test("two levels, same kind as the parent, no twin beside it")
    func place() {
        func problem(_ label: String, _ kind: UserCategory.Kind, _ parent: String?) -> CategoryDraft.Problem? {
            CategoryDraft(label: label, kind: kind, parent: parent).problem(in: book)
        }
        #expect(problem("Bakery", .spending, "food") == nil)
        #expect(problem("Bakery", .spending, "groceries") == .badParent)
        #expect(problem("Bakery", .spending, "gone") == .badParent)
        #expect(problem("Bonus", .income, "food") == .badParent)
        #expect(problem(" food", .spending, nil) == .duplicate)
        #expect(problem("GROCERIES", .spending, "food") == .duplicate)
        #expect(problem("Groceries", .spending, "home") == nil)
        #expect(problem("Food", .income, nil) == nil)
    }
}

@Suite("Category picker (#9)")
struct CategoryChoicesTests {
    @Test("by kind, the transaction's side first; children under their parent, by name")
    func sections() {
        let choices = CategoryChoices(book: sampleBook(), first: .income)
        #expect(choices.sections.map(\.kind) == [.income, .spending])
        #expect(choices.sections[1].options.map(\.title) == ["Food", "Groceries", "Restaurants", "Home"])
        #expect(choices.sections[1].options.map(\.isChild) == [false, true, true, false])
        #expect(CategoryChoices(book: CategoryBook(), first: .spending).sections.isEmpty)
    }

    @Test("a child whose parent is not known is listed, as a top-level one")
    func orphan() {
        let book = CategoryBook(categories: [UserCategory(id: "x", label: "X", kind: .spending, parent: "gone")])
        #expect(CategoryChoices(book: book, first: .spending).sections.flatMap(\.options).map(\.isChild) == [false])
    }
}
