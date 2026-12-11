# Delivery: from GitHub to TestFlight and the App Store

**TL;DR**
- Work lands on `develop` (default branch) through squash-merged PRs; the operator also builds `develop` from Xcode
  for quick checks on the iPhone.
- Merging `develop` into `beta` ships a test build to TestFlight (Xcode Cloud workflow **TestFlight (beta)**).
- Merging `beta` into `master` will publish on the App Store; that step is not wired yet (section 4).

Branch model A: [CLAUDE.md › Branches and CI](../CLAUDE.md#branches-and-ci),
[.harness/docs/BRANCHING-RELEASE.md](../.harness/docs/BRANCHING-RELEASE.md) §Model A, decision `branch.model` in
[DECISIONS.md](DECISIONS.md).

```text
feat/*, fix/*, chore/*, docs/* ──PR (squash)──▶ develop ──PR (merge commit)──▶ beta ──PR (merge commit)──▶ master
                                               integration               TestFlight            App Store
hotfix/* (from master) ──PR──▶ master, then the same hotfix/* branch ──PR──▶ beta and ──PR──▶ develop
```

| | |
|---|---|
| App Store Connect record | « Personal Wealth Self Hosted » |
| Bundle id | `com.francoisgn.wealthmanager` |
| Team | the operator's paid team, the one in the git-ignored `Config/Signing.local.xcconfig` (never in `project.pbxproj`) |
| TestFlight | internal group, automatic distribution |

## 1. Who does what

| Step | Where | Automatic? |
|---|---|---|
| Feature PRs to `develop`, review, squash merge | GitHub | ✋ agents open, the operator merges |
| Quick build of `develop` on the iPhone | Xcode on the Mac (Run, or Archive → TestFlight by hand) | ✋ operator |
| Set `MARKETING_VERSION` for the release | PR "Version: develop moves to X.Y.Z" on `develop` | ✋ operator, at integration |
| PR `develop → beta`, merge commit | GitHub (`branch-flow.yml` checks the source) | ✋ operator |
| Build, sign, number and upload to TestFlight | Xcode Cloud, workflow **TestFlight (beta)**, start condition: branch `beta` | 🤖 on push to `beta` |
| Distribute to the internal group | TestFlight, automatic distribution | 🤖 |
| Install and test on the iPhone | TestFlight app | ✋ operator |
| PR `beta → master`, merge commit | GitHub | ✋ operator |
| Build and submit for the App Store | Xcode Cloud (workflow to create later, branch `master`) | ⬜ not wired yet |
| Tag `vX.Y.Z` on `master` after the merge | GitHub | ✋ operator |

Signing secrets stay with Apple: Xcode Cloud holds the distribution certificate and profiles; GitHub holds none.
GitHub CI (`ci.yml`, `app-build.yml`) only builds unsigned (`CODE_SIGNING_ALLOWED=NO`).

## 2. One-time setup (operator to-dos)

- ⬜ **App Store Connect**: finish the app record « Personal Wealth Self Hosted », bundle id
  `com.francoisgn.wealthmanager`, on the paid team.
- ⬜ **TestFlight**: create the internal testing group and turn on automatic distribution.
- ⬜ **Xcode Cloud**: in Xcode, ⌘9 → Cloud → create the workflow **TestFlight (beta)**: start condition
  "Branch changes" on `beta` only, action Archive (iOS, scheme `WealthManager`), post-action TestFlight internal
  testing → the internal group. Grant Xcode Cloud access to the GitHub repository when asked.
- ⬜ Remove any Xcode Cloud start condition on `master` or `develop` that would spend build hours on every merge.
- ⬜ Later (App Store): a workflow on `master` (Archive → App Store Connect), the store listing, then the release
  steps in section 4.

## 3. Release to TestFlight

1. Everything for the release is merged into `develop`, CI green; the version PR is merged.
2. Open a PR `develop → beta`, merge it with **Create a merge commit** (the ruleset allows nothing else).
3. Xcode Cloud builds `beta` and the build reaches the internal group; test it on the iPhone.

## 4. Release to the App Store (later)

1. PR `beta → master`, merge commit.
2. Until an Xcode Cloud workflow on `master` exists: archive `master` from Xcode and submit in App Store Connect.
3. Tag `vX.Y.Z` on `master` once it is published.

## 5. Hotfix

`hotfix/<subject>` from `master`, PR to `master` (merge commit). Then carry it with PRs from the **same**
`hotfix/<subject>` branch to `beta` (merge commit) and to `develop` (squash), so the fix is not lost on the next
promotion: `branch-flow.yml` accepts `hotfix/*` on `beta` and `master`, and refuses `master → beta`. Test it on
TestFlight first by opening the `beta` PR before the `master` one.
