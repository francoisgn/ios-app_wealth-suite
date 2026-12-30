import SwiftUI
import WealthCore

/// Shown whenever no backend is configured (#90): at first launch, and after the certificate is
/// wipe. All the routing is in `FirstScreenRouter`; this view only shows the choices. A demo choice comes with #89.
struct WelcomeView: View {
    let onAddBackend: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var linkFailed = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                CerneMark()
                    .frame(width: 120, height: 120)
                    .accessibilityHidden(true)
                Text("Wealth Manager SH")
                    .font(Theme.screenTitle)
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                Text("The app reads your accounts from a backend you host yourself. Do you already have one?")
                    .font(Theme.body)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                VStack(spacing: 12) {
                    Button(action: onAddBackend) {
                        Text("Add my backend")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        // Only a link nothing can open lands here; without a network Safari shows its own offline page (#90).
                        openURL(WelcomeLinks.backendRepository) { accepted in linkFailed = !accepted }
                    } label: {
                        Text("Set up a backend")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    if linkFailed {
                        Text("This link could not be opened.")
                            .font(Theme.secondary)
                            .foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .controlSize(.large)
                .tint(Theme.brass)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
    }
}

#Preview("Light") {
    WelcomeView(onAddBackend: {})
}

#Preview("Dark, large text") {
    WelcomeView(onAddBackend: {})
        .preferredColorScheme(.dark)
        .dynamicTypeSize(.accessibility3)
}
