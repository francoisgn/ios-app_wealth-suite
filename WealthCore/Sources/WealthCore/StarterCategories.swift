import Foundation

/// The starter categories, added by a button and never on their own (`docs/DECISIONS.md` › category.model). They are
/// ordinary categories once added: renamed, moved or deleted like the others.
///
/// The ids are fixed, so two devices that add them before either has synced write the same twelve items, not
/// twenty-four. They are stored by the backend: never change one. Some end with a number, chosen so that the colours
/// (`CategoryColor.slot`) are spread as evenly as seven colours allow.
public enum StarterCategories {
    public static let all: [UserCategory] = [
        spending("starter-housing", "Housing"),
        spending("starter-groceries", "Groceries"),
        spending("starter-restaurants-2", "Restaurants"),
        spending("starter-transport", "Transport"),
        spending("starter-health", "Health"),
        spending("starter-shopping-4", "Shopping"),
        spending("starter-leisure-5", "Leisure"),
        spending("starter-subscriptions", "Subscriptions"),
        spending("starter-taxes", "Taxes"),
        spending("starter-other-2", "Other"),
        UserCategory(id: "starter-salary", label: "Salary", kind: .income),
        UserCategory(id: "starter-other-income", label: "Other income", kind: .income),
    ]

    /// Those to add: not already there (renamed since, perhaps), nor under a name the user already has on that side,
    /// at either level.
    public static func missing(in book: CategoryBook) -> [UserCategory] {
        all.filter { starter in
            book.categories[starter.id] == nil
                && !book.categories.values.contains { $0.kind == starter.kind && $0.isNamed(starter.label) }
        }
    }

    private static func spending(_ id: String, _ label: String) -> UserCategory {
        UserCategory(id: id, label: label, kind: .spending)
    }
}

extension UserCategory {
    /// The same name for the user: case, accents and surrounding spaces do not count.
    func isNamed(_ name: String) -> Bool {
        label.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}
