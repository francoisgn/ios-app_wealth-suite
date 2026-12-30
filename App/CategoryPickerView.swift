import SwiftUI
import WealthCore

/// Chooses the category of one transaction (#9): a tap on a category applies it and closes. "New category" creates
/// one and puts the transaction in it.
struct CategoryPickerView: View {
    let model: SpendingModel
    let transaction: SpendingDetail.TransactionRow
    @Environment(\.dismiss) private var dismiss

    /// A debit is usually spending, a credit income; the other kind stays available (a refund).
    private var usualKind: UserCategory.Kind { transaction.isNegative ? .spending : .income }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(transaction.wording).font(Theme.bodyEmphasis).foregroundStyle(Theme.text)
                        Text(transaction.amountText)
                            .font(Theme.body)
                            .monospacedDigit()
                            .foregroundStyle(transaction.isNegative ? Theme.negative : Theme.text)
                    }
                    .accessibilityElement(children: .combine)
                    NavigationLink {
                        NewCategoryView(model: model, transaction: transaction.id, kind: usualKind) { dismiss() }
                    } label: {
                        Label("New category", systemImage: "plus")
                    }
                    if model.offersStarterCategories { StarterCategoriesButton(model: model) }
                }
                .listRowBackground(Theme.surface)
                ForEach(CategoryChoices(book: model.categoryBook, first: usualKind).sections) { section in
                    Section(section.kind.title) {
                        ForEach(section.options) { option in
                            row(option.title, slot: option.colorSlot, isChild: option.isChild, id: option.id)
                        }
                    }
                    .listRowBackground(Theme.surface)
                }
                Section {
                    row("Uncategorised", slot: nil, isChild: false, id: nil)
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .tint(.accentColor)
    }

    private func row(_ title: String, slot: Int?, isChild: Bool, id: String?) -> some View {
        let isCurrent = transaction.categoryID == id
        return Button {
            model.recategorise(transaction.id, to: id)
            AccessibilityNotification.Announcement("Category: \(title)").post()
            dismiss()
        } label: {
            HStack(spacing: 10) {
                CategoryDot(slot: slot)
                Text(title).foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
            .padding(.leading, isChild ? 20 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// The "New category" form (#9): a name, spending or income, and an optional parent. The caller owns the
/// `NavigationStack`.
struct NewCategoryView: View {
    let model: SpendingModel
    /// Put in the new category when it is created; nil to create it only.
    let transaction: Int?
    let onCreated: () -> Void
    @State private var draft: CategoryDraft
    @State private var problem: CategoryDraft.Problem?
    @FocusState private var isNaming: Bool

    init(model: SpendingModel, transaction: Int?, kind: UserCategory.Kind, onCreated: @escaping () -> Void) {
        self.model = model
        self.transaction = transaction
        self.onCreated = onCreated
        _draft = State(initialValue: CategoryDraft(kind: kind))
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $draft.label)
                    .focused($isNaming)
                    .submitLabel(.done)
                    .onSubmit(create)
                if let problem {
                    Label(problem.message, systemImage: "exclamationmark.triangle")
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.warning)
                }
            }
            .listRowBackground(Theme.surface)
            Section {
                Picker("Kind", selection: $draft.kind) {
                    ForEach([UserCategory.Kind.spending, .income], id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Inside", selection: $draft.parent) {
                    Text("No parent").tag(String?.none)
                    ForEach(draft.parents(in: model.categoryBook)) { Text($0.label).tag(String?.some($0.id)) }
                }
            } footer: {
                Text("A category inside another one is counted with it.")
            }
            .listRowBackground(Theme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("New category")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Create", action: create) }
        }
        .onAppear { isNaming = true }
        // A parent is of the same kind as its children.
        .onChange(of: draft.kind) { draft.parent = nil }
        .onChange(of: draft) { problem = nil }
    }

    private func create() {
        problem = model.createCategory(draft, for: transaction)
        if let problem {
            AccessibilityNotification.Announcement(problem.message).post()
        } else {
            onCreated()
        }
    }
}

extension UserCategory.Kind {
    var title: String {
        switch self {
        case .spending: "Spending"
        case .income: "Income"
        }
    }
}
