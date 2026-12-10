import Foundation
import Testing

@testable import WealthCore

private let madeAt = "2026-12-10T09:00:00+01:00"

@Suite("Category edits for the offline queue (#9, category.model)")
struct CategoryEditsTests {
    @Test("recategorising builds one transaction.category edit per transaction; nil clears the pin")
    func recategorise() throws {
        let ids = EditIDs()
        let book = sampleBook()
        let edits = try #require(
            CategoryEdits.recategorise([501, 502], to: "groceries", in: book, madeAt: madeAt, newID: ids.next))
        #expect(
            edits == [
                Edit(
                    id: "e1", kind: "transaction", item: .number(501), field: "category", op: .set,
                    value: .string("groceries"), madeAt: madeAt),
                Edit(
                    id: "e2", kind: "transaction", item: .number(502), field: "category", op: .set,
                    value: .string("groceries"), madeAt: madeAt),
            ])
        let cleared = try #require(
            CategoryEdits.recategorise([501], to: nil, in: book, madeAt: madeAt, newID: ids.next))
        #expect(cleared.map(\.op) == [.clear])
        #expect(cleared[0].value == nil)
        #expect(CategoryEdits.recategorise([501], to: "gone", in: book, madeAt: madeAt, newID: ids.next) == nil)
        // the backend's JSON shape, and the queue takes them
        let json = String(decoding: try JSONEncoder().encode(edits[0]), as: UTF8.self)
        #expect(json.contains("\"item\":501") && json.contains("\"value\":\"groceries\""))
        var queue = EditQueue()
        for edit in edits { queue.enqueue(edit) }
        #expect(queue.pending.count == 2)
    }

    @Test("the local pin changes at once and the previous one comes back for a refused edit")
    func optimisticPin() {
        var book = sampleBook(pins: [501: "home"])
        let previous = book.pin(transaction: 501, to: "groceries")
        #expect(previous == "home")
        #expect(book.category(of: 501)?.id == "groceries")
        book.pin(transaction: 501, to: previous)
        #expect(book.category(of: 501)?.id == "home")
        #expect(book.pin(transaction: 502, to: nil) == nil)
        #expect(book.transactionCategories == [501: "home"])
    }

    @Test("deleting a category in use: children, transactions, budget, then the category")
    func deletion() throws {
        var book = sampleBook(pins: [1: "food", 2: "food", 3: "groceries", 9: "food"])
        book.apply(
            userDataRows(
                """
                [{"kind": "budget", "item": "food", "field": "data",
                  "value": {"amount": 400, "currency": "EUR", "rollover": false}}]
                """))
        let held = [bankTx(1, 1, "2026-11-02", -10), bankTx(2, 1, "2026-12-01", -20)]
        let ids = EditIDs()
        let plan = try CategoryEdits.deletion(
            of: "food", moveTransactionsTo: "home", children: .topLevel, book: book, transactions: held,
            madeAt: madeAt, newID: ids.next)
        #expect(
            plan.edits.map { "\($0.kind).\($0.field) \($0.op.rawValue)" } == [
                "category.data set", "category.data set", "transaction.category set", "transaction.category set",
                "transaction.category set", "budget.data clear", "category.data clear",
            ])
        #expect(plan.edits[0].item == .string("groceries"))
        #expect(plan.edits[0].value == .object(["label": .string("Groceries"), "kind": .string("spending")]))
        #expect(plan.edits[2...4].map(\.item) == [.number(1), .number(2), .number(9)])
        #expect(plan.edits[2...4].allSatisfy { $0.value == .string("home") })
        #expect(plan.edits[5].item == .string("food") && plan.edits[5].value == nil)
        #expect(plan.edits[6].item == .string("food") && plan.edits[6].value == nil)
        #expect(Set(plan.edits.map(\.id)).count == 7)
        // 9 is pinned but not on the phone (older than the cache window, or removed by the bank)
        #expect(plan.unlistedTransactionEdits == [plan.edits[4].id])

        let moved = try CategoryEdits.deletion(
            of: "food", moveTransactionsTo: "groceries", children: .under("home"), book: book, transactions: held,
            madeAt: madeAt, newID: ids.next)
        #expect(
            moved.edits[1].value
                == .object(["label": .string("Restaurants"), "kind": .string("spending"), "parent": .string("home")]))
        #expect(moved.edits[2].value == .string("groceries"))
    }

    @Test("a category nothing uses is deleted alone; an impossible move is refused with its reason")
    func deletionProblems() throws {
        let book = sampleBook(pins: [1: "food", 3: "groceries"])
        let ids = EditIDs()
        func delete(
            _ id: String, to target: String?, _ children: CategoryEdits.ChildrenMove = .topLevel
        ) throws -> CategoryEdits.Deletion {
            try CategoryEdits.deletion(
                of: id, moveTransactionsTo: target, children: children, book: book, transactions: [], madeAt: madeAt,
                newID: ids.next)
        }
        let alone = try delete("salary", to: nil)
        #expect(alone.edits.map(\.kind) == ["category"])
        #expect(alone.edits[0].op == .clear)
        #expect(throws: CategoryEdits.DeletionProblem.unknownCategory) { try delete("gone", to: nil) }
        #expect(throws: CategoryEdits.DeletionProblem.transactionsNeedTarget) { try delete("food", to: nil) }
        #expect(throws: CategoryEdits.DeletionProblem.unknownTarget) { try delete("food", to: "gone") }
        #expect(throws: CategoryEdits.DeletionProblem.targetIsDeleted) { try delete("food", to: "food") }
        #expect(throws: CategoryEdits.DeletionProblem.unknownParent) { try delete("food", to: "home", .under("gone")) }
        #expect(throws: CategoryEdits.DeletionProblem.targetIsDeleted) {
            try delete("food", to: "home", .under("food"))
        }
        // two levels at most: a child cannot go under another child
        #expect(throws: CategoryEdits.DeletionProblem.parentIsChild) {
            try delete("food", to: "home", .under("groceries"))
        }
        // a child has no children: no parent is needed, whatever is asked
        #expect(try delete("groceries", to: "home", .under("gone")).edits.count == 2)
    }
}
