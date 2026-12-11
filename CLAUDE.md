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
([ios-app_wealth-suite_backend](https://github.com/francoisgn/ios-app_wealth-suite_backend)). It reads `/api/*` over
mTLS with a client certificate it imports itself (`.p12`), and opens the Powens webview the backend prepares. It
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
- Linux CI = `pre-commit run --all-files` (actionlint, zizmor, gitleaks, markdownlint) + `swift format lint --strict`
  + `swift test` in WealthCore. macOS CI (`app` job) = unsigned `xcodebuild build`, on ready-for-review PRs or the `ci: full` label.
- Formatting: swift-format only (`.swift-format`, 4 spaces, 120 columns), no SwiftLint (`docs/DECISIONS.md`).

## Project conventions
- **Every operator request becomes an issue** (immutable, `docs/DECISIONS.md` › `operator.requests-to-issues`): one issue per request or piece of feedback, in the repository it concerns, before any work, quoting the request and its date; nothing is handled in chat alone.
- **API contract**: the backend README is the source of truth for `/api/*`. A field the app needs and the backend
  does not send → an issue in the backend repository, not a guess. Decoding is tolerant (unknown fields ignored,
  new fields optional).
- **Secrets**: the `.p12` and its password go to the iOS Keychain only (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`);
  never in `UserDefaults`, files, logs or screenshots. No bank data in logs or analytics (there are no analytics).
- **On-device data**: bounded cache only (`docs/DECISIONS.md` › app.cache: totals, accounts, 13 months of transactions),
  complete Data Protection, excluded from backups, wiped with the certificate; offline edits queue (#18).
- **Public repository**: no backend hostname, IP or certificate in git; the backend URL is entered at first launch or
  in a git-ignored `*.local.xcconfig`
  (`Config/Signing.local.xcconfig` holds the signing team; a `DEVELOPMENT_TEAM` in `project.pbxproj` is refused by
  pre-commit).
- Signing: `xcodebuild` in scripts and CI never signs (`CODE_SIGNING_ALLOWED=NO`); release signing is done by the
  operator on the Mac (`.harness/scripts/xcodebuild-signing.py`).
- Redirect URI of the Powens webview: `patrimoine://powens-callback` (registered in the Powens console).

## Branches and CI
Model B: single integration branch `main` (protected, PR only, the operator merges; still named `master` until the
operator renames it, CI triggers on both). CI: `.github/workflows/ci.yml`
(pre-commit, gitleaks full history, `wealthcore` = swift-format + `swift test` in the Swift image, `app` = macOS build
via `app-build.yml`, after the Linux jobs, on "Ready for review" or the `ci: full` label on a draft, skipped when
neither the app nor WealthCore changed, CI-BUDGET.md §2).

## Project-specific labels
`area: api-client` (networking, mTLS, backend contract), `area: ui` (SwiftUI screens).
