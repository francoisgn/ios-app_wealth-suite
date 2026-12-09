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
| 2026-12-09 | collab.bookkeeping | Agents collaborate: any agent fixes another agent's bookkeeping when it is plainly out of step (status label against the claim, a stale cross-link), and leaves a one-line comment saying what it changed; the other agent's code, branch and PR text stay its own. | chat with the operator, 2026-12-09 | in force |
| 2026-12-09 | merge.policy | Until the alpha, the agent merges its own PR without asking once CI is green, the cross-model review is posted on the PR and its findings are handled; it asks only for what ESSENTIALS lists as consequential outside the repository (deploy, network, Powens console, secrets). | chat with the operator, 2026-12-09 | in force |
| 2026-12-09 | backend.rules | A rule (owner assignment, later categories) that is incoherent is never accepted: refused with its reason (bad value, share not matching owner, matches every account, same criteria with another outcome, overlap with another rule on a current account, unknown connector); no priority order between rules, an overlap is refused rather than resolved. | chat with the operator, 2026-12-09, backend issue #4 | in force |
| 2026-12-07 | app.cache-window | The transaction cache window is a user setting chosen as a duration (3, 6, 13, 24 months or all; default 13 months), each choice shown with its projected disk size computed from the data on the phone; shortening it prunes at once. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.cache | The iPhone keeps an on-device cache: totals, accounts, the full balance history and the transactions within the window set in Settings (`app.cache-window`), in files protected by iOS Data Protection and excluded from backups. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.cache | The iPhone keeps an on-device cache: totals, accounts, the full balance history (all of it, a few hundred KB a year, for the "all" range) and the last 13 months of transactions, in files protected by iOS Data Protection and excluded from backups; no transaction older than 13 months. | chat with the operator, 2026-12-07 (local-first, `suite.architecture`) | replaced by 2026-12-07 |
| 2026-12-07 | suite.architecture | Local-first: the iPhone computes and renders everything (totals, splits, history, changes) from raw data it caches; the backend is slow and may be offline, so it only ingests, stores raw data (balance observations, transactions) and serves it incrementally, with no derived figures the app depends on. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.offline-conflict | An edit made on the iPhone while offline wins over a backend change to the same item (rule or import) made meanwhile; the backend keeps a trace of what it overwrote. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.offline | The app works offline: everything is readable and categories, owner assignment, rules and budgets are editable; edits are queued and sent to the backend when the network is back. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.cache | The iPhone keeps a bounded on-device cache: totals, accounts and the last 13 months of transactions, in files protected by iOS Data Protection and excluded from backups; nothing older, so the disk footprint stays small. | chat with the operator, 2026-12-07 | replaced by 2026-12-07 |
| 2026-12-07 | app.ios-target | The app targets iOS 27 (deployment target 27.0, built with Xcode 27); WealthCore keeps iOS 18 as its package minimum. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.mark | Four off-centre rings plus a brass heart; the further in, the higher (longer shadow, pebble-like stacking) and the more opaque; the outermost ring is the most transparent. | chat with the operator, 2026-12-07 | in force |
| 2026-12-07 | app.format | Swift code is formatted with swift-format (toolchain's `swift format`, `.swift-format`); no SwiftLint. | chat with the operator, #4 | in force |
| 2026-12-07 | app.identity | Visual identity "Cerne": forest green `#1E5B3F`, sage paper `#F1F3EC`, brass; New York + SF Pro; growth-rings icon. | chat with the operator, design canvas | in force |
| 2026-12-07 | app.bundle-id | Bundle id `com.francoisgn.wealthmanager`. | chat with the operator, #4 | in force |
| 2026-12-07 | app.display-name | Home-screen name (`CFBundleDisplayName`) "Wealth SH"; the in-app title stays "Wealth Manager SH". | chat with the operator, 2026-12-07 (name truncated under the icon) | in force |
| 2026-12-07 | app.display-name | Display name "Wealth Manager SH". | chat with the operator, #4 | replaced by 2026-12-07 |
