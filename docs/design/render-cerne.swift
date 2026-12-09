#!/usr/bin/env swift
// Renders the Cerne mark: the three app icons (light, dark, tinted), the README header (light, dark), the GitHub
// social previews and the backend repository's README header, all through one shading definition (`Shading`).
// Usage, from the repository root:  swift docs/design/render-cerne.swift
// macOS only (AppKit + CoreGraphics), no dependency. Geometry and rules: docs/design/IDENTITY.md › Mark.
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - The mark

/// One growth ring on the 120-point design grid. The further in, the higher it sits (`elevation`: longer, softer
/// shadow on the rings below, offset towards the bottom right) and the more opaque it is.
struct Ring {
    let cx: Double
    let cy: Double
    let r: Double
    let width: Double
    let opacity: Double
    let elevation: Double
}

/// Bark to heart. Each ring drifts 2 points up-left of the one below it (the off-centre growth of a real trunk).
let rings = [
    Ring(cx: 62, cy: 63, r: 43, width: 4, opacity: 0.16, elevation: 0.5),
    Ring(cx: 60, cy: 61, r: 33, width: 5, opacity: 0.40, elevation: 1),
    Ring(cx: 58, cy: 59, r: 22, width: 6, opacity: 0.75, elevation: 2),
]
let heart = Ring(cx: 56, cy: 57, r: 11, width: 6, opacity: 1, elevation: 3)
let core = (cx: 55.0, cy: 56.0, r: 3.0)

struct Palette {
    let ring: NSColor
    let brass: NSColor
    let shadow: NSColor
    let shadowAlpha: Double
    /// Dark appearance (mint rings on near-black): takes the dark reflection of `Shading`. Not the tinted icon, which
    /// is grey levels and keeps the standard one.
    var dark = false
}

func hex(_ value: UInt32, _ alpha: Double = 1) -> NSColor {
    NSColor(
        srgbRed: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
        blue: Double(value & 0xFF) / 255, alpha: alpha)
}

func mix(_ a: NSColor, _ b: NSColor, _ t: Double) -> NSColor {
    let a = a.usingColorSpace(.sRGB)!
    let b = b.usingColorSpace(.sRGB)!
    return NSColor(
        srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
        green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
        blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t, alpha: 1)
}

/// The one shading definition of the mark: every output of this script goes through `drawMark`, which reads only
/// these numbers, and `CerneMark` in `App/CerneMark.swift` has a mirror of this enum, with the same names
/// (docs/design/IDENTITY.md › Icon and mark): change both together.
/// A ring is a polished pebble lit from the top left. Lengths are in ring widths or design points, never in pixels,
/// so the relief is the same at every size.
enum Shading {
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
    /// Drop shadow per unit of elevation, in design points: offset right and down, and blur (base + per elevation).
    static let shadowRight = 0.6
    static let shadowDown = 1.3
    static let shadowBlurBase = 1.5
    static let shadowBlurPerElevation = 2.2
}

/// A linear gradient without CoreGraphics' dithering: `bands` flat stripes across the start → end axis, each of
/// the colour `drawLinearGradient` interpolates at its middle (straight line between stops, in sRGB). The colours
/// are the same to within the dither (one 8-bit level); what goes is the per-pixel noise, which a PNG cannot
/// compress: a 2560 × 960 header on a paper gradient weighs 869 kB dithered. Fills the whole clip: the
/// first and last colours run on past the ends of the axis, like `drawLinearGradient` with both extend options. The
/// dithered calls of this script pass `options: []` and paint nothing past the ends; the two agree only because
/// every clip drawn here lies within the axis (a ring covers about 0.15 to 0.85 of it).
func bandedGradient(
    _ ctx: CGContext, _ stops: [(location: Double, color: NSColor)], start: CGPoint, end: CGPoint, bands: Int = 768
) {
    let axis = CGVector(dx: end.x - start.x, dy: end.y - start.y)
    let length = (axis.dx * axis.dx + axis.dy * axis.dy).squareRoot()
    // Half-length of a stripe, across the axis: longer than any canvas of this script.
    let reach = 8192.0
    let across = CGVector(dx: -axis.dy / length * reach, dy: axis.dx / length * reach)
    func color(at t: Double) -> NSColor {
        guard let next = stops.firstIndex(where: { $0.location >= t }) else { return stops[stops.count - 1].color }
        guard next > 0 else { return stops[0].color }
        let (a, b) = (stops[next - 1], stops[next])
        return mix(a.color, b.color, (t - a.location) / (b.location - a.location))
    }
    func corner(_ t: Double, _ side: Double) -> CGPoint {
        CGPoint(x: start.x + axis.dx * t + across.dx * side, y: start.y + axis.dy * t + across.dy * side)
    }
    // Each stripe is painted from its own start to far past the end of the axis, over the previous ones: its
    // antialiased edge blends with the neighbouring stripe's colour, never with what is behind the gradient.
    // All of it in one transparency layer, so that the clip's antialiased edge applies once to the finished
    // gradient, not once per stripe (which would harden it).
    let far = 1 + reach / length
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    for band in 0..<bands {
        let from = band == 0 ? -reach / length : Double(band) / Double(bands)
        ctx.setFillColor(color(at: (Double(band) + 0.5) / Double(bands)).cgColor)
        ctx.beginPath()
        ctx.addLines(between: [corner(from, -1), corner(far, -1), corner(far, 1), corner(from, 1)])
        ctx.closePath()
        ctx.fillPath()
    }
    ctx.endTransparencyLayer()
}

/// Draws the whole mark. `ctx` is y-down; `unit` = pixels per design point; `origin` = where grid (0, 0) lands.
/// `dithered: false` draws each ring's light with `bandedGradient` (same colours, no dither noise).
func drawMark(_ ctx: CGContext, origin: CGPoint, unit: Double, palette: Palette, dithered: Bool = true) {
    func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: origin.x + x * unit, y: origin.y + y * unit) }

    func annulus(_ ring: Ring) -> CGPath {
        let path = CGMutablePath()
        let c = point(ring.cx, ring.cy)
        for radius in [ring.r + ring.width / 2, ring.r - ring.width / 2] {
            let rr = radius * unit
            path.addEllipse(in: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr))
        }
        return path
    }

    /// A ring as a polished pebble (`Shading`): lit from the top left, shaded bottom right, a thin highlight on its
    /// upper-left edge, and a drop shadow whose length grows with its elevation.
    func pebble(_ ring: Ring, color: NSColor, fill: CGPath? = nil) {
        let shape = fill ?? annulus(ring)
        let c = point(ring.cx, ring.cy)
        let outer = (ring.r + ring.width / 2) * unit
        ctx.saveGState()
        ctx.setAlpha(ring.opacity)
        // Shadow offsets live in device space (y up): negative height falls down the image.
        ctx.setShadow(
            offset: CGSize(
                width: ring.elevation * Shading.shadowRight * unit,
                height: -ring.elevation * Shading.shadowDown * unit),
            blur: (Shading.shadowBlurBase + ring.elevation * Shading.shadowBlurPerElevation) * unit,
            color: palette.shadow.withAlphaComponent(palette.shadowAlpha).cgColor)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(shape)
        ctx.clip(using: .evenOdd)
        let lit = mix(color, .white, Shading.lit)
        let shade = mix(color, .black, Shading.shade)
        let (start, end) = (CGPoint(x: c.x - outer, y: c.y - outer), CGPoint(x: c.x + outer, y: c.y + outer))
        if dithered {
            let gradient = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                colors: [lit.cgColor, color.cgColor, shade.cgColor] as CFArray, locations: [0, Shading.midStop, 1])!
            ctx.drawLinearGradient(gradient, start: start, end: end, options: [])
        } else {
            bandedGradient(ctx, [(0, lit), (Shading.midStop, color), (1, shade)], start: start, end: end)
        }
        // Highlight along the upper-left edge of the ring: inside the ring's opacity, or over the ring in dark.
        let highlight = CGMutablePath()
        let hr = (ring.r + ring.width * Shading.highlightOffset) * unit
        let steps = 48
        for step in 0...steps {
            let angle = (Shading.highlightStart + Shading.highlightSweep * Double(step) / Double(steps)) * .pi / 180
            let p = CGPoint(x: c.x + hr * cos(angle), y: c.y + hr * sin(angle))
            if step == 0 { highlight.move(to: p) } else { highlight.addLine(to: p) }
        }
        func reflect(_ alpha: Double) {
            ctx.addPath(highlight)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(max(1, ring.width * Shading.highlightWidth * unit))
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        if !palette.dark { reflect(Shading.highlightAlpha) }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
        if palette.dark {
            ctx.saveGState()
            ctx.addPath(shape)
            ctx.clip(using: .evenOdd)
            reflect(Shading.highlightAlphaDark * min(1, Shading.highlightGainDark * ring.opacity))
            ctx.restoreGState()
        }
    }

    for ring in rings { pebble(ring, color: palette.ring) }
    // Heart ring and core: one group, the highest and fully opaque.
    let heartGroup = CGMutablePath()
    heartGroup.addPath(annulus(heart))
    let c = point(core.cx, core.cy)
    let rr = core.r * unit
    heartGroup.addEllipse(in: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr))
    pebble(heart, color: palette.brass, fill: heartGroup)
}

// MARK: - Bitmaps

func render(width: Int, height: Int, to url: URL, draw: (CGContext) -> Void) {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.translateBy(x: 0, y: Double(height))
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, ctx.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination), "cannot write \(url.path)")
    print("wrote \(url.path)")
}

func verticalGradient(_ ctx: CGContext, _ top: NSColor, _ bottom: NSColor, height: Double) {
    let gradient = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top.cgColor, bottom.cgColor] as CFArray,
        locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
}

let icons = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset")
let design = URL(fileURLWithPath: "docs/design")
let iconSize = 1024
let iconUnit = Double(iconSize) / 120

struct Icon {
    let file: String
    let top: NSColor
    let bottom: NSColor
    let palette: Palette
}

let iconVariants = [
    Icon(
        file: "AppIcon.png", top: hex(0x2F7A55), bottom: hex(0x123524),
        palette: Palette(ring: .white, brass: hex(0xEBD38C), shadow: hex(0x06140D), shadowAlpha: 0.8)),
    Icon(
        file: "AppIcon-Dark.png", top: hex(0x1A2B20), bottom: hex(0x070C09),
        palette: Palette(
            ring: hex(0x8FD3A8), brass: hex(0xE3BC5A), shadow: .black, shadowAlpha: 0.85, dark: true)),
    // Tinted: grey levels on black, the system applies the tint by luminance. The heart is the luminance of the light
    // icon's brass (#EBD38C, luma 0xD2), not pure white: a white highlight cannot show on a white heart.
    Icon(
        file: "AppIcon-Tinted.png", top: hex(0x1F1F22), bottom: hex(0x0A0A0C),
        palette: Palette(ring: hex(0xD9D9D9), brass: hex(0xD2D2D2), shadow: .black, shadowAlpha: 0.8)),
]

for icon in iconVariants {
    render(width: iconSize, height: iconSize, to: icons.appendingPathComponent(icon.file)) { ctx in
        verticalGradient(ctx, icon.top, icon.bottom, height: Double(iconSize))
        drawMark(ctx, origin: .zero, unit: iconUnit, palette: icon.palette)
    }
}

// MARK: - README header

struct Header {
    let file: String
    var kicker = "PERSONAL WEALTH SUITE  ·  iOS"
    var title = "Wealth Manager SH"
    let background: NSColor
    /// Bottom of a vertical gradient that starts at `background`; nil = flat background.
    var backgroundBottom: NSColor?
    /// false = every gradient of the header is drawn with `bandedGradient`.
    var dithered = true
    let text: NSColor
    let secondary: NSColor
    let accent: NSColor
    let palette: Palette
}

let headers = [
    Header(
        file: "header-light.png", background: hex(0xF1F3EC), text: hex(0x17231B), secondary: hex(0x536056),
        accent: hex(0x1E5B3F),
        palette: Palette(ring: hex(0x1E5B3F), brass: hex(0xC9A13F), shadow: hex(0x17231B), shadowAlpha: 0.35)),
    Header(
        file: "header-dark.png", background: hex(0x0F1712), text: hex(0xEEF2E9), secondary: hex(0xA4B1A5),
        accent: hex(0x8FD3A8),
        palette: Palette(ring: hex(0x8FD3A8), brass: hex(0xE3BC5A), shadow: .black, shadowAlpha: 0.8, dark: true)),
]

func serif(_ size: Double, _ weight: NSFont.Weight) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    return NSFont(descriptor: base.fontDescriptor.withDesign(.serif)!, size: size) ?? base
}

let headerWidth = 2560
let headerHeight = 960

func renderHeader(_ header: Header) {
    render(width: headerWidth, height: headerHeight, to: design.appendingPathComponent(header.file)) { ctx in
        if let bottom = header.backgroundBottom {
            if header.dithered {
                verticalGradient(ctx, header.background, bottom, height: Double(headerHeight))
            } else {
                bandedGradient(
                    ctx, [(0, header.background), (1, bottom)], start: .zero,
                    end: CGPoint(x: 0, y: Double(headerHeight)))
            }
        } else {
            ctx.setFillColor(header.background.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: headerWidth, height: headerHeight))
        }
        // The mark sits on the right and fills the height (docs/DECISIONS.md › app.mark-header-size): large enough
        // for the reflection to read when the README shows the header at a third of this size.
        let unit = 9.2
        drawMark(
            ctx, origin: CGPoint(x: 2080 - 62 * unit, y: 480 - 63 * unit), unit: unit, palette: header.palette,
            dithered: header.dithered)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let kicker = NSAttributedString(
            string: header.kicker,
            attributes: [
                .font: NSFont.systemFont(ofSize: 34, weight: .semibold), .foregroundColor: header.accent, .kern: 4,
            ])
        kicker.draw(at: CGPoint(x: 200, y: 330))
        let title = NSAttributedString(
            string: header.title,
            attributes: [.font: serif(132, .semibold), .foregroundColor: header.text, .kern: -2])
        title.draw(at: CGPoint(x: 192, y: 380))
        let tagline = NSAttributedString(
            string: "What grows slowly lasts long.",
            attributes: [.font: serif(54, .regular), .foregroundColor: header.secondary])
        tagline.draw(at: CGPoint(x: 200, y: 550))
        NSGraphicsContext.restoreGraphicsState()
    }
}

for header in headers { renderHeader(header) }

// MARK: - GitHub social previews (1280 × 640, Settings › Social preview)

/// Colours of a social preview. The app keeps the icon's forest green; the backend inverts it on sage paper so the
/// two repositories are told apart at a glance.
struct PreviewStyle {
    let top: NSColor
    let bottom: NSColor
    let kicker: NSColor
    let title: NSColor
    let body: NSColor
    let palette: Palette
}

let forest = PreviewStyle(
    top: hex(0x2F7A55), bottom: hex(0x123524), kicker: hex(0xEBD38C), title: .white, body: .white,
    palette: iconVariants[0].palette)
let paper = PreviewStyle(
    top: hex(0xF6F7F1), bottom: hex(0xE6EADF), kicker: hex(0x9A7415), title: hex(0x17231B), body: hex(0x17231B),
    palette: Palette(ring: hex(0x1E5B3F), brass: hex(0xC9A13F), shadow: hex(0x17231B), shadowAlpha: 0.35))

struct SocialPreview {
    let file: String
    let kicker: String
    let subtitle: String
    let repository: String
    let style: PreviewStyle
}

let previews = [
    SocialPreview(
        file: "social-preview-app.png", kicker: "IPHONE APP", subtitle: "iOS 27 · iPhone Duo optimized · SwiftUI",
        repository: "francoisgn/ios-app_wealth-suite", style: forest),
    SocialPreview(
        file: "social-preview-backend.png", kicker: "BACKEND", subtitle: "Powens webhooks · mTLS API · self-hosted",
        repository: "francoisgn/ios-app_wealth-suite_backend", style: paper),
]

for preview in previews {
    let style = preview.style
    render(width: 1280, height: 640, to: design.appendingPathComponent(preview.file)) { ctx in
        verticalGradient(ctx, style.top, style.bottom, height: 640)
        let unit = 5.0
        drawMark(ctx, origin: CGPoint(x: 1010 - 62 * unit, y: 320 - 63 * unit), unit: unit, palette: style.palette)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        func draw(_ text: String, _ font: NSFont, _ color: NSColor, _ point: CGPoint, kern: Double = 0) {
            NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .kern: kern])
                .draw(at: point)
        }
        draw(
            preview.kicker, NSFont.systemFont(ofSize: 24, weight: .semibold), style.kicker, CGPoint(x: 84, y: 176),
            kern: 3)
        draw("Wealth Manager SH", serif(72, .semibold), style.title, CGPoint(x: 80, y: 210), kern: -1)
        draw(
            preview.subtitle, NSFont.systemFont(ofSize: 27, weight: .regular), style.body.withAlphaComponent(0.82),
            CGPoint(x: 84, y: 316))
        draw(
            "What grows slowly lasts long.", serif(30, .regular), style.body.withAlphaComponent(0.62),
            CGPoint(x: 84, y: 366))
        draw(
            preview.repository, NSFont.monospacedSystemFont(ofSize: 20, weight: .regular),
            style.body.withAlphaComponent(0.55), CGPoint(x: 84, y: 540))
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Backend README header

// The header of the backend repository's README (francoisgn/ios-app_wealth-suite_backend, copied there as
// docs/design/header-light.png and header-dark.png): the layout, mark and text colours of the app header. Light sits
// on the sage paper of the backend social preview, dark is the app's dark header. The paper gradient makes the
// light one too heavy for a README image when dithered (869 kB; the backend's pre-commit refuses a file over
// 500 kB), so its gradients are banded: 458 kB. Dark has no background gradient and keeps the app header's pixels.
let backendKicker = "PERSONAL WEALTH SUITE  ·  BACKEND"
// The operator's wording, space before the colon included (docs/DECISIONS.md › app.backend-header-title).
let backendTitle = "Wealth SH : Backend"
let backendHeaders = [
    Header(
        file: "header-backend-light.png", kicker: backendKicker, title: backendTitle, background: paper.top,
        backgroundBottom: paper.bottom, dithered: false, text: headers[0].text, secondary: headers[0].secondary,
        accent: headers[0].accent, palette: paper.palette),
    Header(
        file: "header-backend-dark.png", kicker: backendKicker, title: backendTitle,
        background: headers[1].background, text: headers[1].text, secondary: headers[1].secondary,
        accent: headers[1].accent, palette: headers[1].palette),
]

for header in backendHeaders { renderHeader(header) }
