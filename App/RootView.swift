import SwiftUI
import WealthCore

/// Placeholder until the summary screen (#7): proves the app launches, links WealthCore and reads the Keychain.
struct RootView: View {
    @State private var certificate: CertificateInfo?

    var body: some View {
        VStack(spacing: 24) {
            Rings()
                .frame(width: 140, height: 140)
            Text("Wealth Manager SH")
                .font(Theme.title())
                .foregroundStyle(Theme.text)
            Text(certificateLine)
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .task { certificate = KeychainIdentityStore().load()?.info }
    }

    private var certificateLine: String {
        guard let certificate else { return "No client certificate yet." }
        let name = certificate.commonName ?? "client certificate"
        return "\(name), valid until \(certificate.notAfter.formatted(date: .abbreviated, time: .omitted))."
    }
}

/// The off-centre growth rings of the Cerne icon (design canvas, 120-point grid), in the theme colours.
private struct Rings: View {
    var body: some View {
        Canvas { context, size in
            let unit = min(size.width, size.height) / 72
            func ring(_ x: Double, _ y: Double, _ r: Double, _ width: Double, _ color: Color) {
                let rect = CGRect(
                    x: (x - 24 - r) * unit, y: (y - 25 - r) * unit, width: 2 * r * unit, height: 2 * r * unit)
                context.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: width * unit)
            }
            ring(60, 61, 33, 5, Color.accentColor.opacity(0.5))
            ring(58, 59, 22, 6, Color.accentColor.opacity(0.85))
            ring(56, 57, 11, 6, Theme.brass)
            let core = CGRect(x: (55 - 24 - 3) * unit, y: (56 - 25 - 3) * unit, width: 6 * unit, height: 6 * unit)
            context.fill(Path(ellipseIn: core), with: .color(Theme.brass))
        }
        .accessibilityHidden(true)
    }
}

#Preview {
    RootView()
}
