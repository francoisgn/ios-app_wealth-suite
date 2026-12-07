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
| 2026-12-07 | app.ios-target | The app targets iOS 27 (deployment target 27.0, built with Xcode 27); WealthCore keeps iOS 18 as its package minimum. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.mark | Four off-centre rings plus a brass heart; the further in, the higher (longer shadow, pebble-like stacking) and the more opaque; the outermost ring is the most transparent. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.format | Swift code is formatted with swift-format (toolchain's `swift format`, `.swift-format`); no SwiftLint. | chat with the operator, #4 | in force |
| 2026-12-07 | app.identity | Visual identity "Cerne": forest green `#1E5B3F`, sage paper `#F1F3EC`, brass; New York + SF Pro; growth-rings icon. | chat with the operator, design canvas | in force |
| 2026-12-07 | app.bundle-id | Bundle id `com.francoisgn.wealthmanager`. | chat with the operator, #4 | in force |
| 2026-12-07 | app.display-name | Home-screen name (`CFBundleDisplayName`) "Wealth SH"; the in-app title stays "Wealth Manager SH". | chat with the operator, 2026-12-07 (name truncated under the icon) | in force |
| 2026-12-07 | app.display-name | Display name "Wealth Manager SH". | chat with the operator, #4 | replaced by 2026-12-07 |
