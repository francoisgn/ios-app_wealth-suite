import SwiftUI
import WealthCore

/// Placeholder until the summary screen (#7): proves the app launches, links WealthCore and reads the Keychain.
struct RootView: View {
    @State private var certificate: CertificateInfo?

    var body: some View {
        VStack(spacing: 24) {
            Rings()
                .frame(width: 168, height: 168)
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

/// The Cerne mark (docs/design/IDENTITY.md › Mark), in the theme colours: four off-centre growth rings, each one
/// further in sits higher (longer shadow) and is more opaque; the brass heart is the top.
private struct Rings: View {
    /// Grid x, y, radius, line width, opacity, elevation (design grid, the same as `docs/design/render-cerne.swift`).
    private static let rings: [(Double, Double, Double, Double, Double, Double)] = [
        (62, 63, 43, 4, 0.16, 0.5),
        (60, 61, 33, 5, 0.40, 1),
        (58, 59, 22, 6, 0.75, 2),
    ]

    var body: some View {
        Canvas { context, size in
            // The mark spans grid 17…109 on both axes.
            let unit = min(size.width, size.height) / 92
            func circle(_ x: Double, _ y: Double, _ r: Double) -> Path {
                Path(
                    ellipseIn: CGRect(
                        x: (x - 17 - r) * unit, y: (y - 17 - r) * unit, width: 2 * r * unit, height: 2 * r * unit))
            }
            func shadow(_ elevation: Double) -> GraphicsContext.Filter {
                .shadow(
                    color: .black.opacity(0.3), radius: (1.5 + elevation * 2.2) * unit / 2, x: elevation * 0.6 * unit,
                    y: elevation * 1.3 * unit)
            }
            for (x, y, r, width, opacity, elevation) in Self.rings {
                context.drawLayer { layer in
                    layer.opacity = opacity
                    layer.addFilter(shadow(elevation))
                    layer.stroke(circle(x, y, r), with: .color(.accentColor), lineWidth: width * unit)
                }
            }
            context.drawLayer { layer in
                layer.addFilter(shadow(3))
                layer.stroke(circle(56, 57, 11), with: .color(Theme.brass), lineWidth: 6 * unit)
                layer.fill(circle(55, 56, 3), with: .color(Theme.brass))
            }
        }
        .accessibilityHidden(true)
    }
}

#Preview {
    RootView()
}
