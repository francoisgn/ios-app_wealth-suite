# Cerne: art direction and names

Reference for any agent touching the app's look or wording. Standing decisions live in
[`docs/DECISIONS.md`](../DECISIONS.md) (`app.identity`, `app.display-name`, `app.bundle-id`); this page is the
working detail behind them. Source of truth for values: `App/Assets.xcassets` and `App/Theme.swift`.

## Names

| Where | Text | Set in |
|---|---|---|
| Home screen, under the icon | **Wealth SH** | `INFOPLIST_KEY_CFBundleDisplayName` (Debug and Release) in `WealthManager.xcodeproj` |
| In-app title | **Wealth Manager SH** | `App/SummaryView.swift` (navigation title), `App/SetupView.swift` |
| Xcode target, scheme, product | `WealthManager` | project |
| Bundle id | `com.francoisgn.wealthmanager` | project |

"Wealth Manager SH" is truncated under the icon ("WealthManager…", the "SH" is lost), hence the short home-screen
name. Keep the home-screen name at about 12 characters or fewer.

## Palette (asset catalog, light / dark)

| Asset | Light | Dark | Use |
|---|---|---|---|
| `AccentColor` | `#1E5B3F` forest green | `#8FD3A8` | accent, outer rings |
| `CerneBackground` | `#F1F3EC` sage paper | `#0F1712` | screen background |
| `CerneSurface` | `#FBFCF8` | `#18231C` | cards |
| `CerneText` | `#17231B` | `#EEF2E9` | primary text |
| `CerneTextSecondary` | `#536056` | `#A4B1A5` | secondary text |
| `CerneBrass` | `#9A7415` | `#E3BC5A` | brass in the interface (darkened in light for 3.8:1 contrast); not the mark |
| `CerneMarkBrass` | `#C9A13F` | `#E3BC5A` | heart of the in-app mark only, the README header's brass (`app.mark-brass`); decorative, no contrast duty (the icon keeps `#EBD38C`) |
| `CernePositive` | `#2E6B1F` | `#B5E08A` | gains |
| `CerneNegative` | `#7A1F2B` | `#E0705F` | losses |
| `CerneWarning` | `#7A5A0B` | `#E3BC5A` | warnings |
| `CerneSeries1` … `CerneSeries7` | `#257DE0` `#F47230` `#00B894` `#F2A600` `#EE7FAC` `#008A17` `#6A4CE2` | `#338CED` `#E76624` `#00A888` `#D28E05` `#E24D8B` `#0AAC23` `#9887EF` | chart series only (allocation and spending charts), through `InvestmentsPalette`: one hue per asset class, envelope or user category, fixed, never by rank (a user category's hue comes from its id, `CategoryColor`: beyond seven categories two share one); always with a text legend (four light steps are under 3:1 on the surface) |

Use the `Theme` constants, never literal colours.

## Typography

New York (`.serif` design, semibold) for titles and amounts, SF Pro for everything else, always through a role of
`Theme` (`screenTitle`, `amount`, `amountSecondary`, `cardTitle`, `body`, `secondary` and their variants), never a raw
font: `docs/DECISIONS.md` › `app.typography`.

## Icon and mark

The mark is four growth rings ("cerne") and a brass heart, **deliberately off-centre**: each ring drifts 2 points
up-left of the one below it, on the 120-point design grid.

| Ring (bark → heart) | Centre | Radius | Width | Opacity | Elevation |
|---|---|---|---|---|---|
| Bark (outermost) | 62, 63 | 43 | 4 | 0.16 | 0.5 |
| 2 | 60, 61 | 33 | 5 | 0.40 | 1 |
| 3 | 58, 59 | 22 | 6 | 0.75 | 2 |
| Heart + core (r 3 at 55, 56) | 56, 57 | 11 | 6 | 1 | 3 |

Rules (operator, 2026-12-07):

- **The further in, the higher and the more opaque.** Elevation is drawn as a drop shadow falling bottom-right
  (light from the top left), longer and softer as the ring rises, so each ring sits on the ones outside it, like
  the stacked pebbles of the "Galet" study on the design canvas.
- Each ring is shaded like a polished pebble: lit top-left, darker bottom-right, a thin highlight on its upper-left
  edge.
- The bark ring is the most transparent; the brass heart is fully opaque and the top of the stack.
- **One shading, everywhere** (operator, 2026-12-07, issue #21): icon, in-app mark, README headers and social
  previews all carry the same relief and the same reflection. Only the colours change with the background, and
  the strength of the reflection with the appearance (dark, below).

### Shared pebble shading

One definition: `Shading` in `docs/design/render-cerne.swift`, read by `drawMark`, which draws every PNG. `CerneMark` in
`App/CerneMark.swift` holds a private mirror of that enum, with the same names and values: change both together.
Lengths are in ring widths or design points, never in pixels, so the relief is the same at every size. The
definition carries two sets of reflection strengths, standard and dark; `Palette.dark` picks one in the script, the
colour scheme does in SwiftUI.

| Part | Value |
|---|---|
| Light | linear gradient along the top-left → bottom-right diagonal of the ring's bounding square: ring colour + 35 % white at the start, plain ring colour at 45 %, ring colour + 22 % black at the end |
| Reflection | white at 55 % (`highlightAlpha`), round caps, an 80° arc from just above 9 o'clock to just past noon (195° → 275°, clockwise from 3 o'clock, y pointing down), 0.22 ring width outside the ring's centre line, 0.2 ring width thick, never thinner than 1 px of the PNG in the script and 1 pt (3 px at @3x) in SwiftUI, clipped to the ring |
| Drop shadow | per unit of elevation: 0.6 pt right, 1.3 pt down; blur 1.5 pt + 2.2 pt per unit of elevation; colour and strength per background (below) |
| Grouping | gradient, reflection and shadow are composed first, then the ring's opacity applies to the whole: the reflection fades with the ring (bright on the heart, faint on the bark) |
| Reflection in dark | same arc, same thickness, but drawn **over** the finished ring (outside its opacity, clipped to it), white at `highlightAlphaDark` 95 % × min(1, `highlightGainDark` 1.15 × the ring's opacity): 17 % on the bark, 44 % on ring 2, 82 % on ring 3, 95 % on the heart |

Why dark differs (operator, 2026-12-07, `app.mark-dark-reflection`): in dark the rings are mint `#8FD3A8`, a light
colour, on near-black. White at 55 % inside the ring's opacity is then close to the ring itself, and on the two
outer rings it nearly vanishes. Rule, measurable: **for each ring, the luminance contrast between the reflection and
the ring body next to it (WCAG contrast ratio, sampled along the arc) is in each dark output at least that of the
matching light output**. Measured on PR #22: dark 1.73 to 2.66 on the three rings and 1.60 on the heart, against
1.13 to 2.09 and 1.54 in light. It stays a thin specular arc: no blur, no extra width, nothing outside the ring.

Which set each output takes:

| Output | Reflection | Why |
|---|---|---|
| Icon dark, header dark, backend header dark, in-app dark | dark | mint rings on near-black |
| Icon light, app social preview | standard | forest green background, white rings: not the dark appearance |
| Header light, backend header light, backend social preview, in-app light | standard | paper |
| Icon tinted | standard | grey levels for the system tint, validated on a device as it is; its heart was already darkened so that the reflection shows |

| Background | Shadow |
|---|---|
| Forest green (icon light, app social preview) | `#06140D` at 80 % |
| Dark (icon dark and tinted, header dark, backend header dark, in-app dark) | black at 80 to 85 % |
| Paper (header light, backend header light, backend social preview, in-app light) | ink `#17231B` at 35 % |

Known, accepted differences between outputs:

- **White rings** (icon light, app social preview): white + 35 % white is still white, and a white reflection
  cannot show on a white ring. The rings get their relief from the darker bottom right and the shadow; the reflection
  reads on the brass heart. On coloured rings (dark icon, headers, in-app) it reads on every ring.
- **Tinted icon**: grey levels only. The heart is `#D2D2D2` (the luminance of the light icon's brass), not white, so
  that the reflection is the brightest thing on the icon and survives the system tint.
- **SwiftUI vs CoreGraphics** (`CerneMark` vs the script): the light is an overlay gradient of white and black on the
  theme colour (the same pixels as mixing the colours, and it follows the asset catalog in light and dark); the
  shadow is SwiftUI's `.shadow` filter with a radius of half the CoreGraphics blur, a close match but not the same
  kernel. Geometry, gradient stops, reflection and opacities are the same numbers.
- **Backend header, light**: its gradients (paper background, light of each ring) are drawn without CoreGraphics'
  dithering (`bandedGradient` in the script: flat stripes of the interpolated colour). Dithered, the paper gradient
  under a 2560 × 960 canvas makes an 869 kB PNG, over the 500 kB the backend's pre-commit accepts; banded, 458 kB.
  Same `Shading` numbers; measured on the app's light header drawn both ways, no pixel of the mark differs by more
  than one 8-bit level per channel. The other outputs keep the dithered gradient, byte for byte.
- **Size**: nothing is scaled per output, so on a small rendering the reflection is thin: about 2 px on the 60 pt
  home-screen icon at @3x, under 1 px on the 29 pt Settings icon, where it blends into the lit corner (no noise).

Where it lives:

| Asset | Source |
|---|---|
| App icon, light / dark / tinted (1024 px, no alpha) | `App/Assets.xcassets/AppIcon.appiconset`, rendered |
| README header, light / dark (2560 × 960) | `docs/design/header-light.png`, `header-dark.png`, rendered |
| Backend README header, light / dark (2560 × 960): the app header's layout and mark, eyebrow "PERSONAL WEALTH SUITE · BACKEND", title "Wealth SH : Backend" (`app.backend-header-title`); light on the sage paper gradient of the backend social preview, dark on the app header's dark | `docs/design/header-backend-light.png`, `header-backend-dark.png`, rendered; copied by hand to the backend repository as `docs/design/header-light.png`, `header-dark.png` (its PR quotes the commit of this repository that rendered them) |
| GitHub social previews (1280 × 640): app on forest green, backend inverted on sage paper | `docs/design/social-preview-app.png`, `social-preview-backend.png`, rendered; uploaded by hand in each repo's Settings › Social preview (no API) |
| In-app mark | `CerneMark` in `App/CerneMark.swift` (accent rings, `CerneMarkBrass` heart, the shared pebble shading in SwiftUI) |

Rendered by `swift docs/design/render-cerne.swift` from the repository root (macOS, no dependency): change the
geometry, shading or colours there, rerun, commit the PNGs with it, keep `CerneMark` in step and retake the screenshots
below. Icon colours: light = white rings and brass `#EBD38C` on forest green `#2F7A55` → `#123524`; dark = `#8FD3A8`
rings and brass `#E3BC5A` on `#1A2B20` → `#070C09`; tinted = grey levels on near-black, rings `#D9D9D9`, heart
`#D2D2D2` (the system tints by luminance). Header: paper background, accent rings, brass `#C9A13F` (light) or
`#E3BC5A` (dark), title in New York, tagline "What grows slowly lasts long.". The header's mark fills the height
(9.2 px per design point, bark ring 828 px across in a 960 px tall canvas; `app.mark-header-size`): the README shows
the header at about a third of its size, and the reflection on the heart must still read there (about 4 px wide at
880 px). The social previews keep their mark (5 px per design point): the 1280 × 640 canvas is fixed by GitHub and the
title leaves room for about 12 % more only.

## Verified rendering (2026-12-07, iPhone 17 Pro simulator, iOS 27.2)

Light and dark both checked: the four-ring mark with its pebble shading and reflection (the stronger one in dark),
title "Wealth Manager SH", "No client certificate yet."; home screen shows the icon with "Wealth SH" in full.

| Light | Dark |
|---|---|
| ![Root screen, light](root-light.png) | ![Root screen, dark](root-dark.png) |

These show the setup screen (`SetupView`), the first screen until a backend address and a certificate are set.

The README copies in `docs/assets/` (`header.png`, `header-dark.png`, `social-preview.png`) are copies of the light
header, dark header and app social preview above: copy them again after each render.
