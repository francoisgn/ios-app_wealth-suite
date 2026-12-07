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

/// The Cerne mark (docs/design/IDENTITY.md › Icon and mark), in the theme colours: four off-centre growth rings, each
/// one further in sits higher (longer shadow) and is more opaque; the brass heart is the top. Every ring is shaded as
/// a polished pebble, with the numbers of `Shading` in `docs/design/render-cerne.swift`: keep the two in step.
private struct Rings: View {
    @Environment(\.colorScheme) private var colorScheme

    /// Grid x, y, radius, line width, opacity, elevation (design grid, the same as `docs/design/render-cerne.swift`).
    private static let rings: [(Double, Double, Double, Double, Double, Double)] = [
        (62, 63, 43, 4, 0.16, 0.5),
        (60, 61, 33, 5, 0.40, 1),
        (58, 59, 22, 6, 0.75, 2),
    ]

    /// Pebble light: white mixed in at the top left, the plain colour at 45 % of the diagonal, black mixed in at the
    /// bottom right. Drawn as an overlay on the ring colour, which gives the same pixels as mixing the colours.
    private static let pebbleLight = Gradient(stops: [
        .init(color: .white.opacity(0.35), location: 0),
        .init(color: .white.opacity(0), location: 0.45),
        .init(color: .black.opacity(0), location: 0.45),
        .init(color: .black.opacity(0.22), location: 1),
    ])

    var body: some View {
        // Shadow colours of the README headers: ink at 35 % on paper, black at 80 % on the dark background.
        let shadowColor = colorScheme == .dark ? Color.black.opacity(0.8) : Theme.text.opacity(0.35)
        Canvas { context, size in
            // The mark spans grid 17…109 on both axes.
            let unit = min(size.width, size.height) / 92
            func circle(_ x: Double, _ y: Double, _ r: Double) -> Path {
                Path(
                    ellipseIn: CGRect(
                        x: (x - 17 - r) * unit, y: (y - 17 - r) * unit, width: 2 * r * unit, height: 2 * r * unit))
            }
            func annulus(_ x: Double, _ y: Double, _ r: Double, _ width: Double) -> Path {
                var path = circle(x, y, r + width / 2)
                path.addPath(circle(x, y, r - width / 2))
                return path
            }
            /// One pebble: `shape` (even-odd) in `color`, lit top left and shaded bottom right, a thin white
            /// reflection on its upper-left edge, and one drop shadow for the whole, longer as it rises.
            func pebble(
                _ shape: Path, _ color: Color, _ x: Double, _ y: Double, _ r: Double, _ width: Double,
                _ opacity: Double, _ elevation: Double
            ) {
                let box = circle(x, y, r + width / 2).boundingRect
                // The reflection: 80° of arc from just below 9 o'clock to just past noon, towards the outer edge.
                var highlight = Path()
                let radius = (r + width * 0.22) * unit
                for step in 0...48 {
                    let angle = (195 + 80 * Double(step) / 48) * Double.pi / 180
                    let point = CGPoint(x: box.midX + radius * cos(angle), y: box.midY + radius * sin(angle))
                    if step == 0 { highlight.move(to: point) } else { highlight.addLine(to: point) }
                }
                var raised = context
                raised.opacity = opacity
                raised.addFilter(
                    .shadow(
                        color: shadowColor, radius: (1.5 + elevation * 2.2) * unit / 2, x: elevation * 0.6 * unit,
                        y: elevation * 1.3 * unit))
                // A layer of its own: the shadow and the opacity apply once, to the finished pebble.
                raised.drawLayer { layer in
                    layer.clip(to: shape, style: FillStyle(eoFill: true))
                    layer.fill(Path(box), with: .color(color))
                    layer.fill(
                        Path(box),
                        with: .linearGradient(
                            Self.pebbleLight, startPoint: box.origin, endPoint: CGPoint(x: box.maxX, y: box.maxY)))
                    layer.stroke(
                        highlight, with: .color(.white.opacity(0.55)),
                        style: StrokeStyle(lineWidth: max(1, width * 0.2 * unit), lineCap: .round))
                }
            }
            for (x, y, r, width, opacity, elevation) in Self.rings {
                pebble(annulus(x, y, r, width), .accentColor, x, y, r, width, opacity, elevation)
            }
            // Heart ring and core: one pebble, the highest and fully opaque.
            var heart = annulus(56, 57, 11, 6)
            heart.addPath(circle(55, 56, 3))
            pebble(heart, Theme.brass, 56, 57, 11, 6, 1, 3)
        }
        .accessibilityHidden(true)
    }
}

#Preview {
    RootView()
}
