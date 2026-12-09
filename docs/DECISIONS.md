# Operator decisions

The operator's **standing** decisions, read by every agent before it acts. Only rows `in force` bind. A decision
given in a comment or in chat is not one until it is recorded here: the agent that receives it adds the row in its
next commit, quotes the source (link, date), and until then says "recorded: not yet". A new decision that contradicts
one in force names it: the old row becomes `replaced by <date>` (a freeze that ends: `lifted <date>`), so a scope key
has at most one row `in force` (`.harness/scripts/decisions-check.py`, run by the docs job; delete this file to
switch the rule off).

Newest first. Scope key: short and stable (`children.max`, `merge.policy`). One sentence per decision. Status:
`in force`, `replaced by <date>` or `lifted <date>`. Not here: architecture decisions (`docs/adr/`) and one-off
answers that are not standing rules.

| Date | Scope key | Decision | Source | Status |
|---|---|---|---|---|
| 2026-12-08 | perf.twr-missing-flows | An account without any transaction counts in the time-weighted return with its changes of value as performance, and the figure is marked approximate. | chat with the operator, 2026-12-08, relayed by the orchestrator: https://github.com/francoisgn/ios-app_wealth-suite/pull/29#issuecomment-7530286015 | in force |
| 2026-12-08 | perf.twr-unsplittable-change | A change of a position's valuation that cannot be split into flow and gain (no quantity, or a new quantity without a unit value) counts as a flow, never as a gain, and the figure is marked approximate. | chat with the operator, 2026-12-08, relayed by the orchestrator: https://github.com/francoisgn/ios-app_wealth-suite/pull/29#issuecomment-7530286015 | in force |
| 2026-12-08 | perf.twr-skipped-days | A day is skipped and reported only when there is a gain or a loss on a zero or negative starting value; a day without gain or loss is a return of zero and is not reported. | chat with the operator, 2026-12-08, relayed by the orchestrator: https://github.com/francoisgn/ios-app_wealth-suite/pull/29#issuecomment-7530286015 | in force |
| 2026-12-08 | perf.twr-flow-timing | For the time-weighted return an external cash flow is taken at the end of its day: the day's return is the closing value minus the day's flows, over the closing value of the day before. | chat with the operator, 2026-12-08, relayed by the orchestrator: https://github.com/francoisgn/ios-app_wealth-suite/pull/29#issuecomment-7530286015 | in force |
| 2026-12-08 | perf.twr-periods | Time-weighted returns are shown over 1M, 3M, year to date, 1Y rolling and since origin. | chat with the operator, 2026-12-08 (#26) | in force |
| 2026-12-08 | perf.twr-levels | Time-weighted returns are computed at three levels: global over every account outside the Current and Debts envelopes (savings and investments), per asset class, per line. | chat with the operator, 2026-12-08 (#26) | in force |
| 2026-12-08 | readme.image | The README header banner is the README's image item: `.harness/config.json` › `readme.image` is `true`, in this repository and in the backend's. | chat with the operator, 2026-12-08 (PR #24) | in force |
| 2026-12-08 | app.backend-header-title | The title of the backend repository's README header is exactly "Wealth SH : Backend" (space before the colon); eyebrow "PERSONAL WEALTH SUITE · BACKEND" and the tagline stay. | chat with the operator, 2026-12-08 (PR #24) | in force |
| 2026-12-07 | app.mark-dark-reflection | In dark appearance (dark icon, dark README header, in-app mark in dark) the reflection of the mark is more marked: for each ring, its luminance contrast against the ring body is at least that of the matching light output; it stays a thin specular arc, never a glow, and the light outputs and the tinted icon do not change. | chat with the operator, 2026-12-07 (PR #22) | in force |
| 2026-12-07 | app.mark-brass | The in-app mark has its own brass, asset `CerneMarkBrass` (`#C9A13F` light, `#E3BC5A` dark), used by the mark only; `CerneBrass` (`#9A7415` in light) stays for interface elements, where it carries meaning and needs contrast. | chat with the operator, 2026-12-07 (PR #22) | in force |
| 2026-12-07 | app.mark-header-size | In the README headers the mark is enlarged so that its reflection reads at README size; the shading and the app icon (the reference) stay as they are. | chat with the operator, 2026-12-07 (PR #22) | in force |
| 2026-12-07 | app.ios-target | The app targets iOS 27 (deployment target 27.0, built with Xcode 27); WealthCore keeps iOS 18 as its package minimum. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.mark | Four off-centre rings plus a brass heart; the further in, the higher (longer shadow, pebble-like stacking) and the more opaque; the outermost ring is the most transparent. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.format | Swift code is formatted with swift-format (toolchain's `swift format`, `.swift-format`); no SwiftLint. | chat with the operator, #4 | in force |
| 2026-12-07 | app.identity | Visual identity "Cerne": forest green `#1E5B3F`, sage paper `#F1F3EC`, brass; New York + SF Pro; growth-rings icon. | chat with the operator, design canvas | in force |
| 2026-12-07 | app.bundle-id | Bundle id `com.francoisgn.wealthmanager`. | chat with the operator, #4 | in force |
| 2026-12-07 | app.display-name | Home-screen name (`CFBundleDisplayName`) "Wealth SH"; the in-app title stays "Wealth Manager SH". | chat with the operator, 2026-12-07 (name truncated under the icon) | in force |
| 2026-12-07 | app.display-name | Display name "Wealth Manager SH". | chat with the operator, #4 | replaced by 2026-12-07 |
