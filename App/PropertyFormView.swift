import SwiftUI
import WealthCore

/// Adds a property, or edits one (#144): name, purchase value, market value, surface, and the mortgages set against it.
/// The rules are `PropertyDraft`'s; a reason shows under each field that has one, once Save was tapped.
struct PropertyFormView: View {
    let model: RealEstateModel
    /// nil for a new property.
    let id: String?
    @State private var draft: PropertyDraft
    @State private var showsProblems = false
    @State private var isCreditTaken = false
    @State private var isConfirmingDelete = false
    @Environment(\.dismiss) private var dismiss

    init(model: RealEstateModel, id: String?) {
        self.model = model
        self.id = id
        _draft = State(initialValue: model.draft(id))
    }

    var body: some View {
        let credits = model.offeredCredits(for: draft)
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $draft.label)
                    problem(.label)
                    Picker("Currency", selection: $draft.currency) {
                        ForEach(currencies, id: \.self) { Text($0).tag($0) }
                    }
                    problem(.currency)
                }
                .listRowBackground(Theme.surface)
                Section {
                    number("Purchase value", text: $draft.purchaseText, prompt: "Required")
                    problem(.purchaseValue)
                    number("Market value", text: $draft.marketText, prompt: "Optional")
                    problem(.marketValue)
                    number("Surface (m²)", text: $draft.surfaceText, prompt: "Optional")
                    problem(.surface)
                    number("Your share (%)", text: $draft.shareText, prompt: "100")
                    problem(.share)
                } footer: {
                    Text(
                        "The purchase price without works, notary or agency fees. Without a market value, the purchase "
                            + "value counts in your worth. Give the values of the whole property: your share is applied to them."
                    )
                }
                .listRowBackground(Theme.surface)
                Section {
                    if credits.isEmpty {
                        Text("No mortgage to set against it.")
                            .font(Theme.body)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    ForEach(credits) { row in
                        Toggle(isOn: isSet(row.id)) { AccountRow(row: row) }
                    }
                    number("Your share of these credits (%)", text: $draft.creditsShareText, prompt: "Same")
                    problem(.creditsShare)
                } header: {
                    Text("Mortgages")
                } footer: {
                    Text(
                        "A credit is on one property at most. One that is missing here may be on another property, or "
                            + "need its type set to Mortgage on its account screen.")
                }
                .listRowBackground(Theme.surface)
                if isCreditTaken {
                    warning("One of these credits is now set against another property.")
                        .listRowBackground(Theme.surface)
                }
                if id != nil {
                    Section {
                        Button("Delete the property", role: .destructive) { isConfirmingDelete = true }
                    }
                    .listRowBackground(Theme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
            .navigationTitle(id == nil ? "New property" : "Edit property")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
            .confirmationDialog(
                "Delete this property?", isPresented: $isConfirmingDelete, titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    if let id { model.delete(id) }
                    dismiss()
                }
            } message: {
                Text("Its credits stay, and can be set against another property.")
            }
            .onChange(of: draft) { isCreditTaken = false }
        }
        .tint(.accentColor)
    }

    /// The property's own first when no account uses it any more.
    private var currencies: [String] {
        let known = model.currencies
        return known.contains(draft.currency) ? known : [draft.currency] + known
    }

    private func isSet(_ credit: Int) -> Binding<Bool> {
        Binding {
            draft.credits.contains(credit)
        } set: { isOn in
            if isOn { draft.credits.insert(credit) } else { draft.credits.remove(credit) }
        }
    }

    private func number(_ label: String, text: Binding<String>, prompt: String) -> some View {
        LabeledContent(label) {
            TextField(label, text: text, prompt: Text(prompt))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
        }
    }

    @ViewBuilder private func problem(_ field: PropertyDraft.Field) -> some View {
        if showsProblems, let text = draft.problems[field] { warning(text) }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(Theme.secondary)
            .foregroundStyle(Theme.warning)
    }

    private func save() {
        showsProblems = true
        let problems = draft.problems
        guard problems.isEmpty else {
            let order: [PropertyDraft.Field] = [
                .label, .currency, .purchaseValue, .marketValue, .surface, .share, .creditsShare,
            ]
            let text = order.compactMap { problems[$0] }.joined(separator: " ")
            AccessibilityNotification.Announcement(text).post()
            return
        }
        if model.save(draft) { dismiss() } else { isCreditTaken = true }
    }
}
