# Cerne: art direction and names

Reference for any agent touching the app's look or wording. Standing decisions live in
[`docs/DECISIONS.md`](../DECISIONS.md) (`app.identity`, `app.display-name`, `app.bundle-id`); this page is the
working detail behind them. Source of truth for values: `App/Assets.xcassets` and `App/Theme.swift`.

## Names

| Where | Text | Set in |
|---|---|---|
| Home screen, under the icon | **Wealth SH** | `INFOPLIST_KEY_CFBundleDisplayName` (Debug and Release) in `WealthManager.xcodeproj` |
| In-app title | **Wealth Manager SH** | `App/RootView.swift` |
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

- Growth rings ("cerne"), **deliberately off-centre**: three rings drifting up-left towards a brass core, on a
  120-point design-canvas grid (`Rings` in `App/RootView.swift` reproduces it in the theme colours).
- App icon: `AppIcon.appiconset` has light, dark and tinted 1024 px variants (cream and brass rings on forest
  green).

## Verified rendering (2026-12-07, iPhone 17 simulator, iOS 27.2)

Light and dark both checked: rings, title "Wealth Manager SH", "No client certificate yet."; home screen shows
the icon with "Wealth SH" in full.

| Light | Dark |
|---|---|
| ![Root screen, light](root-light.png) | ![Root screen, dark](root-dark.png) |
