import Foundation

/// The "New category" form (#9): a name, spending or income, and a parent if it is a sub-category.
public struct CategoryDraft: Equatable, Sendable {
    /// Why the form cannot be saved. The first three are the backend's own refusals (backend README › Categories and
    /// budgets), said before the edit is queued.
    public enum Problem: Error, Equatable, Sendable {
        case blankLabel
        case labelTooLong
        /// The parent is not known, is itself a child, or is of the other kind.
        case badParent
        /// A category of that name already sits at the same place. The backend allows it; two rows with one name
        /// could not be told apart.
        case duplicate

        public var message: String {
            switch self {
            case .blankLabel: "Give the category a name."
            case .labelTooLong: "The name is too long: 100 characters at most."
            case .badParent: "This parent category cannot be used."
            case .duplicate: "There is already a category with this name here."
            }
        }
    }

    static let maxLabelLength = 100

    public var label: String
    public var kind: UserCategory.Kind
    /// The id of a top-level category of the same kind; nil for a top-level category.
    public var parent: String?

    public init(label: String = "", kind: UserCategory.Kind, parent: String? = nil) {
        self.label = label
        self.kind = kind
        self.parent = parent
    }

    /// The name as it is sent.
    var trimmedLabel: String { label.trimmingCharacters(in: .whitespacesAndNewlines) }

    public func problem(in book: CategoryBook) -> Problem? {
        let name = trimmedLabel
        guard name.unicodeScalars.contains(where: Self.isVisible) else { return .blankLabel }
        // the backend counts code points
        guard name.unicodeScalars.count <= Self.maxLabelLength else { return .labelTooLong }
        if let parent {
            guard let category = book.categories[parent], category.parent == nil, category.kind == kind else {
                return .badParent
            }
        }
        let twin = book.categories.values.contains {
            $0.kind == kind && $0.parent == parent
                && $0.label.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        return twin ? .duplicate : nil
    }

    /// The top-level categories this one can go under, by name.
    public func parents(in book: CategoryBook) -> [UserCategory] {
        CategoryChoices.byName(book.categories.values.filter { $0.parent == nil && $0.kind == kind })
    }

    /// Not a separator, a control, a format or an unassigned character (`store.py` › `_label_ok`).
    private static func isVisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format, .surrogate, .privateUse,
            .unassigned:
            false
        default: true
        }
    }
}

/// The categories a transaction can be put in (#9), as the picker lists them.
public struct CategoryChoices: Equatable, Sendable {
    public struct Option: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        /// Listed under its parent.
        public let isChild: Bool
        /// `CategoryColor.slot` of its top-level category.
        public let colorSlot: Int
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public var id: UserCategory.Kind { kind }
        public let kind: UserCategory.Kind
        public let options: [Option]
    }

    /// Never an empty section.
    public let sections: [Section]

    /// - Parameter first: the kind listed first: spending for a debit, income for a credit.
    public init(book: CategoryBook, first: UserCategory.Kind) {
        let kinds: [UserCategory.Kind] = first == .spending ? [.spending, .income] : [.income, .spending]
        sections = kinds.compactMap { kind in
            // top level as `CategoryBook.topLevel` reads it: a child whose parent is not known stands alone
            let tops = book.categories.values.filter { book.topLevel(of: $0.id)?.id == $0.id && $0.kind == kind }
            let options = Self.byName(tops).flatMap { top in
                let slot = CategoryColor.slot(of: top.id)
                return [Option(id: top.id, title: top.label, isChild: false, colorSlot: slot)]
                    + Self.byName(book.children(of: top.id)).map {
                        Option(id: $0.id, title: $0.label, isChild: true, colorSlot: slot)
                    }
            }
            return options.isEmpty ? nil : Section(kind: kind, options: options)
        }
    }

    static func byName(_ categories: [UserCategory]) -> [UserCategory] {
        categories.sorted {
            let order = $0.label.localizedStandardCompare($1.label)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}
