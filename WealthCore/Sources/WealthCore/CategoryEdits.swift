import Foundation

/// The edits of the categories screens, built for the `EditQueue` (backend README › Categories and budgets:
/// kinds `transaction.category`, `category.data`, `budget.data`).
public enum CategoryEdits {
    /// Where the children of a deleted category go.
    public enum ChildrenMove: Equatable, Sendable {
        /// Each child becomes a top-level category.
        case topLevel
        /// Each child moves under this top-level category.
        case under(String)
    }

    /// Why a deletion cannot be prepared.
    public enum DeletionProblem: Error, Equatable, Sendable {
        /// The category to delete is not known.
        case unknownCategory
        /// Transactions are in the category and no category was given to move them to.
        case transactionsNeedTarget
        /// The category to move the transactions to is not known.
        case unknownTarget
        /// The category to move things to is the one being deleted.
        case targetIsDeleted
        /// The new parent of the children is not known.
        case unknownParent
        /// The new parent of the children is itself a child: two levels at most.
        case parentIsChild
    }

    /// The edits that delete a category, in the order to queue them.
    public struct Deletion: Equatable, Sendable {
        /// Children moved, transactions moved, budget removed, then the category deleted.
        public let edits: [Edit]
        /// Ids of the edits that move a transaction the phone does not hold. The backend refuses one with
        /// `unknown item` when the bank removed the transaction: that refusal changes nothing to the deletion.
        public let unlistedTransactionEdits: Set<String>
    }

    /// Puts transactions in a category by hand (`set`: no rule will change it), or with nil takes the hand-made
    /// choice away (`clear`). Nil when the category is not known: the backend would refuse it (`unknown category`).
    /// - Parameters:
    ///   - madeAt: when the user did it, ISO 8601 with its offset.
    ///   - newID: gives a new edit id at each call (1 to 64 of `A-Z a-z 0-9 _ -`, never reused).
    public static func recategorise(
        _ transactions: [Int], to category: String?, in book: CategoryBook, madeAt: String, newID: () -> String
    ) -> [Edit]? {
        if let category, book.categories[category] == nil { return nil }
        return transactions.map { transaction in
            Edit(
                id: newID(), kind: "transaction", item: .number(Decimal(transaction)), field: "category",
                op: category == nil ? .clear : .set, value: category.map(EditJSONValue.string), madeAt: madeAt)
        }
    }

    /// Creates a category, or writes it again whole (rename, move): the id stays.
    public static func write(_ category: UserCategory, madeAt: String, newID: () -> String) -> Edit {
        Edit(
            id: newID(), kind: "category", item: .string(category.id), field: "data", op: .set,
            value: category.editValue, madeAt: madeAt)
    }

    /// The edits that delete a category still in use (`docs/DECISIONS.md` › category.model): the backend refuses
    /// the deletion while a transaction, a child or a budget uses it, so its children are moved first, then its
    /// transactions, then its budget is removed, then it is deleted. `CategoryBook.usage` gives what to show first.
    /// - Parameters:
    ///   - moveTransactionsTo: the category that takes its transactions; may be nil when it has none.
    ///   - children: where its child categories go; not looked at when it has none. A moved child keeps its own
    ///     `kind`: it is not checked against the kind of its new parent, and the backend does not check it either
    ///     (the side of a budget or of a report is the top-level category's, `docs/DECISIONS.md` › budget.side).
    ///   - transactions: the transactions on the phone.
    public static func deletion(
        of id: String, moveTransactionsTo target: String?, children move: ChildrenMove, book: CategoryBook,
        transactions: [BankTransaction], madeAt: String, newID: () -> String
    ) throws(DeletionProblem) -> Deletion {
        guard book.categories[id] != nil else { throw .unknownCategory }
        let usage = book.usage(of: id, transactions: transactions)
        if let target {
            guard target != id else { throw .targetIsDeleted }
            guard book.categories[target] != nil else { throw .unknownTarget }
        }
        if !usage.children.isEmpty, case .under(let parent) = move {
            guard parent != id else { throw .targetIsDeleted }
            guard let category = book.categories[parent] else { throw .unknownParent }
            guard category.parent == nil else { throw .parentIsChild }
        }
        let unlisted = Set(usage.unlistedTransactions)
        let pinned = (usage.transactions.map(\.id) + usage.unlistedTransactions).sorted()
        guard pinned.isEmpty || target != nil else { throw .transactionsNeedTarget }

        var edits: [Edit] = []
        var unlistedEdits: Set<String> = []
        func add(kind: String, item: EditJSONValue, field: String, value: EditJSONValue?) -> String {
            let edit = Edit(
                id: newID(), kind: kind, item: item, field: field, op: value == nil ? .clear : .set, value: value,
                madeAt: madeAt)
            edits.append(edit)
            return edit.id
        }
        for child in usage.children {
            var parent: String?
            if case .under(let chosen) = move { parent = chosen }
            let moved = UserCategory(id: child.id, label: child.label, kind: child.kind, parent: parent)
            _ = add(kind: "category", item: .string(child.id), field: "data", value: moved.editValue)
        }
        if let target {
            for transaction in pinned {
                let edit = add(
                    kind: "transaction", item: .number(Decimal(transaction)), field: "category",
                    value: .string(target))
                if unlisted.contains(transaction) { unlistedEdits.insert(edit) }
            }
        }
        if usage.budget != nil { _ = add(kind: "budget", item: .string(id), field: "data", value: nil) }
        _ = add(kind: "category", item: .string(id), field: "data", value: nil)
        return Deletion(edits: edits, unlistedTransactionEdits: unlistedEdits)
    }
}
