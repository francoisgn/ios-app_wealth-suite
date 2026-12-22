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
private struct Setup {
    let transport = HouseholdTransport()
    let userData: InMemoryCategoryUserData
    let model: SpendingModel

    init(book: CategoryBook = sampleBook(), accountsKnown: Bool = true, isLoaded: Bool = true) async throws {
        let client = transport.client()
        let accounts = accountsKnown ? try await client.accounts() : nil
        userData = InMemoryCategoryUserData(book: book, hasCategoryData: isLoaded)
        let clock: @Sendable () -> Date = { historyInstant("2026-12-18T12:00:00+00:00") }
        let ids = EditIDs()
        model = SpendingModel(
            transactions: TransactionsModel(
                client: client, store: InMemoryTransactionMirrorStore(), timeZone: timeZone("UTC"), now: clock),
            accounts: { accounts }, userData: userData, locale: us, timeZone: timeZone("Europe/Paris"), now: clock,
            newID: { ids.next() })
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
        s.model.recategorise(id, to: "nope")
        #expect(s.userData.pending.count == 1)
        s.model.recategorise(id, to: nil)
        #expect(s.userData.pending.last?.op == .clear)
        #expect(s.rows == [before])
    }

    @Test("refused by the backend: the previous category is back, with the reason")
    func refused() async throws {
        let s = try await Setup()
        await s.model.refresh()
        let id = s.model.detail(.uncategorised, side: .spending)!.days[0].rows[0].id
        s.model.recategorise(id, to: "groceries")
        s.userData.settle()
        #expect(s.model.refusal == nil && s.userData.pending.isEmpty)
        s.model.recategorise(id, to: "home")
        s.userData.settle(refusing: ["e2": "unknown item"])
        #expect(s.userData.categoryBook.category(of: id)?.id == "groceries")
        #expect(
            s.model.refusal == "The backend refused a category change (unknown item). The previous category is back.")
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
        #expect(s.userData.pending.map(\.kind) == ["category", "transaction"])
        let created = s.userData.categoryBook.categories.values.first!
        #expect(created.label == "Groceries" && created.parent == nil)
        #expect(s.userData.pending[0].item == .string(created.id))
        #expect(s.userData.pending[0].value == .object(["label": .string("Groceries"), "kind": .string("spending")]))
        #expect(s.rows.contains { $0.title == "Groceries" && $0.count == 1 })
        #expect(!s.model.showsFirstCategoryHint)
        // refused: neither the category nor the choice stays
        s.userData.settle(refusing: Dictionary(uniqueKeysWithValues: s.userData.pending.map { ($0.id, "bad value") }))
        #expect(s.rows.map(\.id) == [.uncategorised])
        #expect(s.model.refusal == "The backend refused 2 category changes (bad value). The previous values are back.")
    }

    @Test("a draft that is not valid queues nothing")
    func invalidDraft() async throws {
        let s = try await Setup()
        #expect(s.model.createCategory(CategoryDraft(label: " ", kind: .spending), for: nil) == .blankLabel)
        #expect(s.userData.pending.isEmpty)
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
