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
| `CerneBrass` | `#9A7415` | `#E3BC5A` | ring core (darkened in light for 3.8:1 contrast; the icon keeps `#EBD38C`) |
| `CernePositive` | `#2E6B1F` | `#B5E08A` | gains |
| `CerneNegative` | `#7A1F2B` | `#E0705F` | losses |
| `CerneWarning` | `#7A5A0B` | `#E3BC5A` | warnings |

Use the `Theme` constants, never literal colours.

## Typography

New York (`.serif` design, semibold) for titles and amounts via `Theme.title()`; SF Pro for everything else.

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

Where it lives:

| Asset | Source |
|---|---|
| App icon, light / dark / tinted (1024 px, no alpha) | `App/Assets.xcassets/AppIcon.appiconset`, rendered |
| README header, light / dark (2560 × 800) | `docs/design/header-light.png`, `header-dark.png`, rendered |
| GitHub social previews (1280 × 640): app on forest green, backend inverted on sage paper | `docs/design/social-preview-app.png`, `social-preview-backend.png`, rendered; uploaded by hand in each repo's Settings › Social preview (no API) |
| In-app mark | `CerneMark` in `App/CerneMark.swift` (theme colours, shadows, no pebble shading) |

Rendered by `swift docs/design/render-cerne.swift` from the repository root (macOS, no dependency): change the
geometry or colours there, rerun, commit the PNGs with it, and keep `CerneMark` in step. Icon colours: light = white
rings and brass `#EBD38C` on forest green `#2F7A55` → `#123524`; dark = `#8FD3A8` rings and brass `#E3BC5A` on
`#1A2B20` → `#070C09`; tinted = grey levels on near-black (the system tints by luminance). Header: paper
background, accent rings, brass `#C9A13F` (light) or `#E3BC5A` (dark), title in New York, tagline "What grows
slowly lasts long.".

## Verified rendering (2026-12-07, iPhone 17 simulator, iOS 27.2)

Light and dark both checked: the four-ring mark, title "Wealth Manager SH", "No client certificate yet."; home screen shows
the icon with "Wealth SH" in full.

| Light | Dark |
|---|---|
| ![Root screen, light](root-light.png) | ![Root screen, dark](root-dark.png) |

These show the setup screen (`SetupView`), the first screen until a backend address and a certificate are set.
