import SwiftUI
import WealthCore

/// First launch, or after the certificate was deleted: the backend address and the `.p12` (#5, #6). The summary opens
/// by itself once both are set (`RootView` watches `SetupModel.revision`). Opened from the welcome screen (#90): Back
/// returns to it.
struct SetupView: View {
    let model: SetupModel
    let onBack: () -> Void

    var body: some View {
        NavigationStack {
            content
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Back", action: onBack)
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 20) {
                CerneMark()
                    .frame(width: 120, height: 120)
                    .accessibilityHidden(true)
                Text("Wealth Manager SH")
                    .font(Theme.screenTitle)
                    .foregroundStyle(Theme.text)
                Text("Enter your backend address and import the client certificate issued for this phone.")
                    .font(Theme.body)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                SetupForm(model: model)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
    }
}

/// The same form from the summary screen: change the address, replace or delete the certificate.
struct SettingsView: View {
    let model: SetupModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                SetupForm(model: model)
                    .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
            // The picked file bytes do not outlive the sheet.
            .onDisappear { model.clearSelection() }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
