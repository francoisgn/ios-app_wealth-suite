# CLAUDE.md

Instructions for coding agents (Claude Code reads this file; other agents read `AGENTS.md`). Product details: [README.md](README.md).

<!-- harness:begin harness -->
## Shared harness: Belayline 0.9.0

This block is managed by `scripts/harness-sync.sh`, which lives in the [Belayline](https://github.com/francoisgn/belayline-agentic-harness) harness repository, not in this repository: do not edit it here (propose changes in the harness). To update: skill `/harness-update`, or, from the root of this repository, clone the harness at the wanted tag next to it (`git clone --depth 1 --branch vX.Y.Z https://github.com/francoisgn/belayline-agentic-harness.git ../belayline`) then run `../belayline/scripts/harness-sync.sh --target .` (`.harness/docs/ADOPTION.md` §Updates).

**Precedence**: the project rules win over the harness. The project records each deviation from the harness, with its reason, in the "Harness overrides" section of its `AGENTS.md`; its settings go in `.harness/config.json`; everything outside this block belongs to the project. Order on a conflict: "Harness overrides" section, then the rest of the project rules (`AGENTS.md`, `CLAUDE.md`), then `.harness/config.json`, then `.harness/docs/`. Report an unresolved conflict in an issue of the project.

@.harness/docs/ESSENTIALS.md

Read as the task requires (not loaded by default): method `.harness/docs/METHODOLOGY.md`, conventions `.harness/docs/CONVENTIONS.md`, lessons `.harness/docs/LESSONS.md` (self-review before every PR), reviews `.harness/docs/REVIEW-ROUNDS.md`, orchestration and model choice `.harness/docs/ORCHESTRATION.md`, branches and releases `.harness/docs/BRANCHING-RELEASE.md`, CI budget and security `.harness/docs/CI-BUDGET.md`, project README `.harness/docs/README-STANDARD.md`, Mac handoff `.harness/docs/MAC-HANDOFF.md`.
Skills: `/intent`, `/lot-start`, `/lot-finish`, `/local-check`, `/review-round`, `/feedback-triage`, `/lessons-check`, `/readme-update`, `/status-report`, `/compliance-review`, `/lesson-propose`, `/harness-update`.
<!-- harness:end harness -->

## The project
iPhone app of the Personal wealth suite: a thin SwiftUI client of the self-hosted backend
([ios-app_wealth-suite_backend](https://github.com/francoisgn/ios-app_wealth-suite_backend)). It calls `/api/*` (reads,
plus the sync and bank-connection actions) over mTLS with a client certificate it imports itself (`.p12`), and opens the Powens webview the backend prepares. It
never holds a bank credential, the Powens `client_secret` or the Powens user token. Details: README.md.

## Build and tests
- `WealthCore/` Swift package (backend contract, client certificate, API client), tested with
  `cd WealthCore && swift test`; `App/` SwiftUI target (`WealthManager.xcodeproj`, Xcode 16 buildable folder: a new
  file in `App/` needs no project edit), built with Xcode on the Mac.
- Cloud session (Linux, no Xcode): only the package logic is checkable, and only where a Swift toolchain exists.
  Never say "compiles" without having seen it: the Mac build or the macOS CI decides (`.harness/docs/MAC-HANDOFF.md`).
- iOS-only code (`#if os(iOS)`, `KeychainIdentity.swift`, `URLSessionTransport.swift`) is compiled by neither `swift test` on Linux nor on
  macOS. On the Mac: `cd WealthCore && xcodebuild build -scheme WealthCore -destination 'generic/platform=iOS Simulator'
  CODE_SIGNING_ALLOWED=NO`.
- Linux CI = `pre-commit run --all-files` (actionlint, zizmor, markdownlint; gitleaks runs in the `secrets` job) +
  `swift format lint --strict` + `swift test` in WealthCore. macOS CI (`app` job) = unsigned `xcodebuild build`, on
  ready-for-review PRs or the `ci: full` label. Nothing runs on a draft (Branches and CI below).
- Formatting: swift-format only (`.swift-format`, 4 spaces, 120 columns), no SwiftLint (`docs/DECISIONS.md`).

## Project conventions
- **Every operator request becomes an issue** (immutable, `docs/DECISIONS.md` › `operator.requests-to-issues`): one issue per request or piece of feedback, in the repository it concerns, before any work, quoting the request and its date; nothing is handled in chat alone.
- **API contract**: the backend README is the source of truth for `/api/*`. A field the app needs and the backend
  does not send → an issue in the backend repository, not a guess. Decoding is tolerant (unknown fields ignored,
  new fields optional).
- **Secrets**: the `.p12` and its password go to the iOS Keychain only (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`);
  never in `UserDefaults`, files, logs or screenshots. No bank data in logs or analytics (there are no analytics).
- **On-device data**: bounded cache only (`docs/DECISIONS.md` › app.cache: totals, accounts, 13 months of transactions),
  complete Data Protection, excluded from backups, wiped with the certificate (the user's investment classifications stay, #32); offline edits
  queue (#18); the accounts counted in the spending (`spending-scope.json`, account ids only, #37): same protection,
  wiped with the certificate, kept on a new backend address.
  The user's own data (#111): a mirror of `/api/user-data`, wiped with the certificate and on a new backend address,
  and the queue of unsent edits, wiped with the certificate only: after an address change they are held, never sent
  until the user says so. An unsent edit leaves the queue without being saved only when the backend refuses it, or
  refuses its request while it accepts other edits; a backend that refuses everything empties no queue.
- **Public repository**: no backend hostname, IP or certificate in git; the backend URL is entered at first launch or
  in a git-ignored `*.local.xcconfig`
  (the published app's team `6CG7VUW5Q9` is in `Config/Signing.xcconfig` for Xcode Cloud, overridable in the git-ignored
  `Config/Signing.local.xcconfig`; a `DEVELOPMENT_TEAM` in `project.pbxproj` is refused by pre-commit).
- Signing: `xcodebuild` in scripts and CI never signs (`CODE_SIGNING_ALLOWED=NO`); release signing is done by the
  operator on the Mac (`.harness/scripts/xcodebuild-signing.py`).
- Redirect URI of the Powens webview: `patrimoine://powens-callback` (registered in the Powens console).

## Branches and CI
Model A (`.harness/docs/BRANCHING-RELEASE.md` §Model A, `docs/DECISIONS.md` › `branch.model`, since 2026-12-11):

```text
feat/*, fix/*, chore/*, docs/*, lot/*, dependabot/* ──PR (squash)──▶ develop ──PR (merge commit)──▶ beta ──PR (merge commit)──▶ master
                                                    integration, default        TestFlight            App Store
hotfix/* (from master) ──PR──▶ master, then the same hotfix/* branch ──PR──▶ beta and ──PR──▶ develop
```

- Work branches start from an up-to-date `origin/develop` and open their PR to **`develop`** (default branch).
  `develop` is also where the operator makes quick builds sent from Xcode.
- **Never work on `beta` or `master`**: `beta` only receives `develop`, `master` only receives `beta`, both by a
  **merge commit** (never a squash) opened and merged by the operator; the only exception is `hotfix/*` from
  `master` ([docs/DELIVERY.md](docs/DELIVERY.md) §5). `branch-flow.yml` refuses any other PR to `beta` or
  `master`; towards `develop`, nothing is enforced automatically.
- No direct push, force-push or deletion on `develop`, `beta`, `master`: rulesets versioned in
  `.github/repo-settings.json` (`develop`: squash only, linear history, checks `scope`, `pre-commit`, `secrets`,
  `wealthcore`, `dependency-review`, `codeql-actions`, `app / build` required; `beta`, `master`: merge
  commit only, check `Allowed source branch` required; tags `v*`: no deletion, no update; admin bypass only through a
  PR), applied by the operator with `.harness/scripts/repo-settings.py --apply`. Security settings the script does not
  manage (private vulnerability reporting, Dependabot alerts and security updates, secret scanning, immutable releases)
  are listed under `$security` in the same file and applied with `gh api`.
- A merge into `beta` ships to TestFlight (Xcode Cloud workflow "TestFlight (beta)"); a merge into `master` will go
  to the App Store once that step is wired: [docs/DELIVERY.md](docs/DELIVERY.md).

CI (`.github/workflows/`, #114): checks run **once**, on the PR to `develop` when it is ready for review; a
promotion is never re-tested.

| Event | What runs |
|---|---|
| push to a work branch, draft PR | nothing (`scope` only, seconds); `ci: full` label on a draft = treated as ready |
| PR to `develop` ready, or `hotfix/*` to `beta`/`master` | `ci.yml`: `scope` (live draft state, changed paths), `pre-commit`, `secrets` (gitleaks, full history), `wealthcore`, `dependency-review` (SCA, moderate+), `codeql-actions`; then on macOS, only if the app or WealthCore changed (otherwise reported as skipped): `app / build`, `codeql-swift` (off until the variable `CODEQL_SWIFT` is `true`, #116). `coderabbit-trigger.yml` asks CodeRabbit for a review (on becoming ready only) |
| `converted_to_draft` | cancels the run in progress |
| PR `develop` → `beta`, `beta` → `master` | `branch-flow.yml` only ("Allowed source branch") |
| push to `develop` | CodeQL only (baseline of code scanning; Swift only if Swift code changed) |
| push to `beta`, `master` | nothing on GitHub (Xcode Cloud) |
| weekly | CodeQL + `secrets` (`ci.yml`), `scorecard.yml`, `pre-commit-autoupdate.yml`, Dependabot (`github-actions`, grouped) |

A skipped job counts as green for a required check: a docs-only PR stays mergeable (`app` is called anyway and skips
`build` inside, otherwise `app / build` would never report, #131); `scope` failing blocks the merge.
CodeRabbit (`.coderabbit.yaml`): no drafts, base `develop`; its free tier skips automatic reviews below 10 stars, so
`coderabbit-trigger.yml` posts `@coderabbitai review` once, when the PR becomes ready (opened ready, ready for review,
reopened; not on pushes), with the owner's secret `CODERABBIT_TRIGGER_TOKEN` (CodeRabbit ignores github-actions[bot];
no secret = skipped with a notice): one fine-grained token shared by the owner's public repositories that use the
trigger, "Pull requests: read and write" only, kept in the owner's keychain (service `github-coderabbit-trigger`) and
KeePass. After a fix push, ask again by hand if needed. The free tier allows about 1 review per hour (CodeRabbit's
review footer): the allowance, like the chat-message limit, is shared by all the owner's repositories, and a request
over it is dropped, not queued; ask again with `@coderabbitai review` after the time CodeRabbit gives.

## Project-specific labels
`area: api-client` (networking, mTLS, backend contract), `area: ui` (SwiftUI screens).
