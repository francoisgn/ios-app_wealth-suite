import SwiftUI
import WealthCore

/// Shown whenever no backend is configured (#90): at first launch, and after "Forget this backend" or a certificate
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
                    .font(Theme.title())
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                Text("The app reads your accounts from a backend you host yourself. Do you already have one?")
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                VStack(spacing: 12) {
                    Button(action: onAddBackend) {
                        Text("Add my backend")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        // The system refuses to open the link (no browser available): say so and stay here (#90).
                        openURL(WelcomeLinks.backendRepository) { accepted in linkFailed = !accepted }
                    } label: {
                        Text("Set up a backend")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    if linkFailed {
                        Text("The link could not be opened. Check your connection and try again.")
                            .font(.footnote)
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
