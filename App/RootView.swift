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
/// a polished pebble, as `drawMark` does in `docs/design/render-cerne.swift`.
private struct Rings: View {
    @Environment(\.colorScheme) private var colorScheme

    /// Grid x, y, radius, line width, opacity, elevation (design grid, the same as `docs/design/render-cerne.swift`).
    private static let rings: [(Double, Double, Double, Double, Double, Double)] = [
        (62, 63, 43, 4, 0.16, 0.5),
        (60, 61, 33, 5, 0.40, 1),
        (58, 59, 22, 6, 0.75, 2),
    ]

    /// Mirror of `Shading` in `docs/design/render-cerne.swift`: the same names and the same values, change both
    /// together. Lengths are in ring widths or design points.
    private enum Shading {
        /// Share of white mixed into the ring colour at its top-left corner.
        static let lit = 0.35
        /// Share of black mixed in at its bottom-right corner.
        static let shade = 0.22
        /// Where the plain ring colour sits along the top-left to bottom-right diagonal.
        static let midStop = 0.45
        /// The reflection: a white round-capped arc on the upper-left edge, inside the ring's own opacity.
        static let highlightAlpha = 0.55
        /// The reflection in dark appearance (docs/DECISIONS.md › app.mark-dark-reflection): the rings are light
        /// there, so white at `highlightAlpha` inside a ring's opacity hardly shows. It is drawn over the finished
        /// ring instead, white at `highlightAlphaDark` × min(1, `highlightGainDark` × the ring's opacity): it still
        /// fades with the ring, a little less than the ring does. Same arc, same thickness.
        static let highlightAlphaDark = 0.95
        static let highlightGainDark = 1.15
        /// Its distance outwards from the ring's centre line, and its thickness, in ring widths.
        static let highlightOffset = 0.22
        static let highlightWidth = 0.2
        /// Its start and sweep, in degrees, clockwise from 3 o'clock (y points down: 195° is just above 9 o'clock,
        /// 275° just past noon).
        static let highlightStart = 195.0
        static let highlightSweep = 80.0
        /// Drop shadow per unit of elevation, in design points: offset right and down, and blur (base + per
        /// elevation).
        static let shadowRight = 0.6
        static let shadowDown = 1.3
        static let shadowBlurBase = 1.5
        static let shadowBlurPerElevation = 2.2
    }

    /// Shadow strength per background, the `shadowAlpha` of the README header palettes in the script: ink on paper,
    /// black on the dark background.
    private static let paperShadowAlpha = 0.35
    private static let darkShadowAlpha = 0.8

    /// Pebble light: white mixed in at the top left, the plain colour at `midStop` of the diagonal, black mixed in at
    /// the bottom right. Drawn as an overlay on the ring colour, which gives the same pixels as mixing the colours.
    nonisolated private static let pebbleLight = Gradient(stops: [
        .init(color: .white.opacity(Shading.lit), location: 0),
        .init(color: .white.opacity(0), location: Shading.midStop),
        .init(color: .black.opacity(0), location: Shading.midStop),
        .init(color: .black.opacity(Shading.shade), location: 1),
    ])

    var body: some View {
        let dark = colorScheme == .dark
        let shadowColor = dark ? Color.black.opacity(Self.darkShadowAlpha) : Theme.text.opacity(Self.paperShadowAlpha)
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
                // The reflection: an arc from just above 9 o'clock to just past noon, towards the outer edge;
                // inside the ring's opacity, or over the finished ring in dark.
                var highlight = Path()
                let radius = (r + width * Shading.highlightOffset) * unit
                let steps = 48
                for step in 0...steps {
                    let turn = Shading.highlightStart + Shading.highlightSweep * Double(step) / Double(steps)
                    let angle = turn * Double.pi / 180
                    let point = CGPoint(x: box.midX + radius * cos(angle), y: box.midY + radius * sin(angle))
                    if step == 0 { highlight.move(to: point) } else { highlight.addLine(to: point) }
                }
                let stroke = StrokeStyle(lineWidth: max(1, width * Shading.highlightWidth * unit), lineCap: .round)
                var raised = context
                raised.opacity = opacity
                // SwiftUI's shadow radius is half the CoreGraphics blur of the script.
                let blur = (Shading.shadowBlurBase + elevation * Shading.shadowBlurPerElevation) * unit
                raised.addFilter(
                    .shadow(
                        color: shadowColor, radius: blur / 2, x: elevation * Shading.shadowRight * unit,
                        y: elevation * Shading.shadowDown * unit))
                // A layer of its own: the shadow and the opacity apply once, to the finished pebble.
                raised.drawLayer { layer in
                    layer.clip(to: shape, style: FillStyle(eoFill: true))
                    layer.fill(Path(box), with: .color(color))
                    layer.fill(
                        Path(box),
                        with: .linearGradient(
                            Self.pebbleLight, startPoint: box.origin, endPoint: CGPoint(x: box.maxX, y: box.maxY)))
                    if !dark {
                        layer.stroke(highlight, with: .color(.white.opacity(Shading.highlightAlpha)), style: stroke)
                    }
                }
                if dark {
                    var over = context
                    over.clip(to: shape, style: FillStyle(eoFill: true))
                    let alpha = Shading.highlightAlphaDark * min(1, Shading.highlightGainDark * opacity)
                    over.stroke(highlight, with: .color(.white.opacity(alpha)), style: stroke)
                }
            }
            for (x, y, r, width, opacity, elevation) in Self.rings {
                pebble(annulus(x, y, r, width), .accentColor, x, y, r, width, opacity, elevation)
            }
            // Heart ring and core: one pebble, the highest and fully opaque.
            var heart = annulus(56, 57, 11, 6)
            heart.addPath(circle(55, 56, 3))
            pebble(heart, Theme.markBrass, 56, 57, 11, 6, 1, 3)
        }
        .accessibilityHidden(true)
    }
}

#Preview {
    RootView()
}
