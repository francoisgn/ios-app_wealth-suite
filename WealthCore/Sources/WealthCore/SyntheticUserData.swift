import Foundation

/// The user's own data of a `SyntheticBackend`: the edits it was sent, applied in order, and their current values
/// (ios-app_wealth-suite_backend at 00feca0, `store.py` › `apply_edits`, `user_data`).
///
/// Refuses what the backend refuses for the envelope, the kind and field, the item, `account.loan_type`, the category a
/// `transaction.category` or a `budget.data` names, the parent of a category, and the credits of a `property.data`. Not reproduced: the checks of the
/// other values (an incoherent assignment, a malformed budget…), `category in use`, the rules, and `made_at`.
final class SyntheticUserData: @unchecked Sendable {
    private struct Row: Encodable {
        let seq: Int
        let kind: String
        let item: EditJSONValue
        let field: String
        /// `.null` once cleared: the backend writes null, not an absent key.
        let value: EditJSONValue
        let source: EditJSONValue
    }

    /// One change of the trace (`store.py` › `user_data_history`).
    private struct Change: Encodable {
        let seq: Int
        let kind: String
        let item: EditJSONValue
        let field: String
        let value: EditJSONValue
        let actor = "iphone"
        let madeAt: EditJSONValue

        enum CodingKeys: String, CodingKey {
            case seq, kind, item, field, value, actor
            case madeAt = "made_at"
        }
    }

    private struct Page<Item: Encodable>: Encodable {
        let rows: [Item]
        let next: Int
        let more: Bool
        let latest: Int
    }

    private static let editable: [String: Set<String>] = [
        "account": ["assignment", "loan_type"], "manual": ["data"], "rule": ["data"], "category": ["data"],
        "transaction": ["category"], "budget": ["data"], "category_rule": ["data"],
        "property": ["data"],
    ]

    private let accountTypes: [Int: String]
    private let transactions: Set<Int>
    private let lock = NSLock()
    private var current: [UserDataKey: Row] = [:]
    private var changes: [Change] = []
    private var applied: [String: EditJSONValue] = [:]
    private var seq = 0

    init(accountTypes: [Int: String], transactions: Set<Int>) {
        self.accountTypes = accountTypes
        self.transactions = transactions
    }

    /// `GET /api/user-data`.
    func page(after: Int, limit: Int) -> SyntheticBackend.Reply {
        lock.withLock {
            let got = current.values.filter { $0.seq > after }.sorted { $0.seq < $1.seq }.prefix(limit + 1)
            let rows = Array(got.prefix(limit))
            return SyntheticBackend.ok(
                Page(rows: rows, next: rows.last?.seq ?? after, more: got.count > limit, latest: seq))
        }
    }

    /// `GET /api/user-data/history`: every change, oldest first.
    func historyPage(after: Int, limit: Int) -> SyntheticBackend.Reply {
        lock.withLock {
            let got = changes.filter { $0.seq > after }.prefix(limit + 1)
            let rows = Array(got.prefix(limit))
            return SyntheticBackend.ok(
                Page(rows: rows, next: rows.last?.seq ?? after, more: got.count > limit, latest: changes.count))
        }
    }

    /// `POST /api/edits`.
    func apply(_ body: Data) -> SyntheticBackend.Reply {
        guard body.count <= EditQueue.maxBytes else { return SyntheticBackend.error("body too large", status: 413) }
        guard let json = try? JSONDecoder().decode(EditJSONValue.self, from: body) else {
            return SyntheticBackend.error("body must be JSON")
        }
        guard case .object(let fields) = json, case .array(let edits) = fields["edits"] else {
            return SyntheticBackend.error(#"body must be {"edits": [...]}"#)
        }
        guard edits.count <= EditQueue.maxEdits else {
            return SyntheticBackend.error("at most \(EditQueue.maxEdits) edits per batch", status: 413)
        }
        var batch: [(id: String, edit: EditJSONValue, fields: [String: EditJSONValue])] = []
        for edit in edits {
            guard case .object(let fields) = edit, case .string(let id) = fields["id"], Self.isClientID(id) else {
                return SyntheticBackend.error("each edit needs an id: 1 to 64 of A-Z a-z 0-9 _ -")
            }
            batch.append((id, edit, fields))
        }
        let results = lock.withLock { batch.map { apply($0.id, $0.edit, $0.fields) } }
        return SyntheticBackend.ok(["results": results])
    }

    private func apply(_ id: String, _ edit: EditJSONValue, _ fields: [String: EditJSONValue]) -> EditResult {
        if let seen = applied[id] {
            return seen == edit
                ? EditResult(id: id, status: "duplicate")
                : EditResult(id: id, status: "rejected", reason: "id already used for another edit")
        }
        guard case .string(let op) = fields["op"], op == "set" || op == "clear" else {
            return EditResult(id: id, status: "rejected", reason: "bad op")
        }
        guard case .string(let kind) = fields["kind"], case .string(let field) = fields["field"],
            Self.editable[kind]?.contains(field) == true
        else { return EditResult(id: id, status: "rejected", reason: "unknown kind or field") }
        guard let item = fields["item"], exists(kind, item) else {
            return EditResult(id: id, status: "rejected", reason: "unknown item")
        }
        let value = op == "set" ? fields["value"] ?? .null : .null
        if op == "set", let reason = refusal(kind, field, item, value) {
            return EditResult(id: id, status: "rejected", reason: reason)
        }
        applied[id] = edit
        let key = UserDataKey(kind: kind, item: item, field: field)
        // store.py › _write: nothing when it is already so
        if (current[key]?.value ?? .null) != value {
            seq += 1
            current[key] = Row(
                seq: seq, kind: kind, item: item, field: field, value: value,
                source: op == "set" ? .string("iphone") : .null)
            changes.append(
                Change(
                    seq: changes.count + 1, kind: kind, item: item, field: field, value: value,
                    madeAt: fields["made_at"] ?? .null))
        }
        return EditResult(id: id, status: "applied")
    }

    private func exists(_ kind: String, _ item: EditJSONValue) -> Bool {
        switch kind {
        case "account": return item.integer.map { accountTypes[$0] != nil } ?? false
        case "transaction": return item.integer.map(transactions.contains) ?? false
        default:
            guard case .string(let id) = item else { return false }
            return Self.isClientID(id)
        }
    }

    private func refusal(_ kind: String, _ field: String, _ item: EditJSONValue, _ value: EditJSONValue) -> String? {
        switch (kind, field) {
        case ("account", "loan_type"):
            guard case .string(let type) = value,
                ["mortgage", "consumercredit", "revolvingcredit", "other"].contains(type)
            else { return "bad value" }
            let account = item.integer.flatMap { accountTypes[$0] } ?? ""
            return AccountKind.liabilityTypes.contains(account) ? nil : "not a credit"
        case ("transaction", "category"):
            return isCategory(value) ? nil : "unknown category"
        case ("budget", "data"):
            return isCategory(item) ? nil : "unknown category"
        case ("category", "data"):
            return value == .null ? "bad value" : misplaced(item, value)
        case ("property", "data"):
            return misassigned(item, value)
        default:
            return value == .null ? "bad value" : nil
        }
    }

    /// `store.py` › `_property_error`: each credit is a credit account, on no other property.
    private func misassigned(_ item: EditJSONValue, _ value: EditJSONValue) -> String? {
        guard let credits = credits(of: value) else { return "bad value" }
        for credit in credits {
            guard let type = credit.integer.flatMap({ accountTypes[$0] }) else { return "unknown account" }
            guard AccountKind.liabilityTypes.contains(type) else { return "not a credit" }
            let isTaken = current.values.contains {
                $0.kind == "property" && $0.item != item && self.credits(of: $0.value)?.contains(credit) == true
            }
            if isTaken { return "credit already on another property" }
        }
        return nil
    }

    private func credits(of property: EditJSONValue) -> [EditJSONValue]? {
        guard case .object(let fields) = property, case .array(let credits) = fields["credits"] else { return nil }
        return credits
    }

    /// `store.py` › `_category_error`: the parent exists and is a top-level category, two levels at most.
    private func misplaced(_ item: EditJSONValue, _ value: EditJSONValue) -> String? {
        guard let parent = parent(of: value) else { return nil }
        if parent == item { return "parent is the category itself" }
        guard isCategory(parent), let row = current[UserDataKey(kind: "category", item: parent, field: "data")] else {
            return "unknown parent"
        }
        if self.parent(of: row.value) != nil { return "parent is itself a child" }
        let hasChildren = current.values.contains { $0.kind == "category" && self.parent(of: $0.value) == item }
        return hasChildren ? "more than two levels" : nil
    }

    private func parent(of category: EditJSONValue) -> EditJSONValue? {
        guard case .object(let fields) = category else { return nil }
        return fields["parent"]
    }

    private func isCategory(_ id: EditJSONValue) -> Bool {
        let row = current[UserDataKey(kind: "category", item: id, field: "data")]
        return row.map { $0.value != .null } ?? false
    }

    private static func isClientID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count)
            && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
            }
    }
}
