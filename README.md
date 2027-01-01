<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/banner-dark.png">
  <img src="docs/assets/banner.png" width="100%" alt="Wealth Manager SH banner: what grows slowly lasts long, the Cerne mark of the Personal wealth suite iPhone app">
</picture>
<!-- readme:profile app -->

<h1 align="center">Personal wealth suite: iPhone app</h1>

<p align="center">
  <strong>The iPhone app of the Personal wealth suite: your net worth, accounts, transactions and investments, read from your own self-hosted backend. No cloud account, no bank password on the phone.</strong><br>
  <sub>net worth · accounts · transactions · investments · mTLS client certificate · self-hosted</sub>
</p>

<p align="center">
  <a href="https://buymeacoffee.com/francoisgn"><img alt="Buy me a coffee" src="https://img.shields.io/badge/Buy%20me%20a%20coffee-%E2%98%95-FFDD00?logo=buymeacoffee&amp;logoColor=black"></a>
</p>

<p align="center"><sub>English &nbsp;|&nbsp; license <a href="LICENSE.md">PolyForm Noncommercial 1.0.0</a></sub></p>

<table align="center">
  <tr>
    <td align="right"><sub><b>BUILD &amp; SECURITY</b></sub></td>
    <td>
      <a href="https://github.com/francoisgn/ios-app_wealth-suite/actions/workflows/ci.yml"><img src="https://github.com/francoisgn/ios-app_wealth-suite/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
      <a href="https://github.com/francoisgn/belayline-agentic-harness"><img src="https://img.shields.io/badge/harness-Belayline-111111" alt="Belayline harness"></a>
    </td>
  </tr>
  <tr>
    <td align="right"><sub><b>STACK</b></sub></td>
    <td>
      <a href="WealthCore/Package.swift"><img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&amp;logoColor=white" alt="Swift 6.2"></a>
      <a href="App"><img src="https://img.shields.io/badge/SwiftUI-iOS_27-0D96F6?logo=swift&amp;logoColor=white" alt="SwiftUI, iOS 27"></a>
      <a href="#how-it-works"><img src="https://img.shields.io/badge/auth-mTLS_client_cert-555555" alt="mTLS client certificate"></a>
    </td>
  </tr>
  <tr>
    <td align="right"><sub><b>PROJECT</b></sub></td>
    <td>
      <a href="LICENSE.md"><img src="https://img.shields.io/badge/license-PolyForm_Noncommercial_1.0.0-blue" alt="license PolyForm Noncommercial 1.0.0"></a>
    </td>
  </tr>
</table>

**TL;DR**: a thin SwiftUI client of [ios-app_wealth-suite_backend](https://github.com/francoisgn/ios-app_wealth-suite_backend).
The backend aggregates your banks through [Powens](https://docs.powens.com/) and keeps every secret at home; the app
authenticates with a client certificate (`.p12`, imported into the Keychain) and calls `/api/*` (reads, plus the
sync and bank-connection actions). Status: early;
the `WealthCore` package (backend contract, client certificate, API client, time-weighted return engine) and the
app's main screens are in place.

- 🔐 **Nothing to steal on the phone**: no bank credential, no Powens secret or token; a client certificate you can
  revoke by rotating your CA.
- 🏠 **Self-hosted end to end** (the "SH" of Wealth Manager SH): the app's only API calls go to your backend;
  the bank sign-in opens on the Powens page.
- 🧾 **Free Powens sandbox**: the backend runs on a free Powens sandbox domain (testing, single user), and your real
  banks connect through it; Powens offers Production through its sales team only ([decision](docs/DECISIONS.md)).
- 🧪 **Logic tested on Linux**: everything that is not a view lives in `WealthCore`, tested with `swift test`.
- 🤖 **Agent-ready**: issue-first workflow, TDD, adversarial review, via the
  [Belayline](https://github.com/francoisgn/belayline-agentic-harness) harness.

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/functional-dark.svg">
  <img src="docs/diagrams/functional.svg" width="100%" alt="Functional diagram: on the iPhone, set up the backend address and client certificate, add or repair a bank on the Powens page, refresh and keep a copy, see net worth, accounts, transactions, spending, investments and history, correct categories and credit types; your own backend stores the bank data and your corrections">
</picture>

What you do, and what happens outside the app:

| Step | On your iPhone | Outside the app |
|---|---|---|
| 1 | Set up: enter the backend address and import the client certificate (`.p12`) | — |
| 2 | Add or repair a bank | The bank sign-in is on the Powens page the app opens; Powens then sends the bank data to your backend |
| 3 | Refresh, and keep a copy on the phone | Your backend answers with the bank data it stores |
| 4 | See net worth, accounts, transactions, spending, investments and net worth history | — |
| 5 | Correct categories and credit types, enter your properties; what you do offline waits on the phone | Your backend stores your corrections and your properties |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/architecture-dark.svg">
  <img src="docs/diagrams/architecture.svg" width="100%" alt="Architecture diagram: the SwiftUI screens use WealthCore, which reads the client certificate from the Keychain, keeps a cache and unsent edits in files, and calls the backend over HTTPS; Caddy checks the certificate and forwards to the backend app, which stores its state in SQLite and talks to Powens; the app opens the Powens sign-in page">
</picture>

What it is made of, and what each part talks to (how the backend is deployed:
[its own diagram](https://github.com/francoisgn/ios-app_wealth-suite_backend/blob/master/docs/diagrams/architecture.svg)):

| Part | Where | Talks to |
|---|---|---|
| `App/`: SwiftUI screens | iPhone | `WealthCore/`; opens the Powens sign-in page in a web authentication session |
| `WealthCore/`: API client, calculations | iPhone | the backend, over HTTPS with the client certificate (mTLS): `/api/*`, reads, plus the sync, bank-connection and edit actions |
| Keychain: client certificate | iPhone | read by `WealthCore/` for each connection |
| Files: cache, unsent edits | iPhone | read and written by `WealthCore/`; protected by iOS, excluded from backups |
| Caddy | your backend | checks the client certificate on `/api/*` and forwards to the backend app; the Powens webhooks also come in here |
| Backend app | your backend | Powens (refresh, sign-in link, investments after a sync) and SQLite, where it stores its state; checks the signature of the webhooks |
| Powens: bank connection service | cloud | sends the bank data to your backend by signed webhook |

<!-- Source: docs/diagrams/gen.py → .excalidraw scenes (open them on excalidraw.com) → docs/diagrams/render.py → .svg,
     then `python3 .harness/scripts/diagrams-render.py --stamp NAME` for each. Edit gen.py, never the generated files. -->

Modules:

| Path | Role |
|---|---|
| `WealthCore/` | Swift package: backend contract (`Summary`, …), client certificate (`CertificateInfo`, `ClientCertificateManager`, iOS `SecPKCS12Import` + Keychain), API client (`APIClient`, typed `APIError`, iOS `URLSessionTransport` over mTLS), time-weighted return engine (`TimeWeightedReturn`, `ReturnReport`: 1M, 3M, year to date, 1Y, since origin; global, per asset class, per line), monthly balance (`MonthlyBalance`: income, spending, savings capacity, internal transfers and the monthly debit of a deferred card left out), net worth per currency computed from the accounts (`AccountTotals`, checkable against `/api/summary`), retirement projection (`RetirementProjection`: today's euros, monthly steps, expected, weaker and stronger paths, age the savings last to), transaction cache window (`CacheWindow`: 3, 6, 13, 24 months or all, with the projected disk size of each choice), manual assets and liabilities (`ManualItem`: the backend's `manual.data` contract, its validation, the mortgage amortisation estimate), synthetic household for screens and tests (`SyntheticBackend`), accounts by group with the user's order (`AccountsPresentation`, `AccountOrder`, `AccountsModel`), transaction mirror pulled from the backend feed (`TransactionMirror`), kept on disk between launches (`FileTransactionMirrorStore`), offline edit queue (`EditQueue`, `FileEditQueueStore`), the user's own data with the queued edits on top, for every kind of `/api/user-data` (`UserDataModel`, `UserDataMirror`, `FileUserDataStore`), credit type set by hand (`CreditType`), categories and budgets (`CategoryBook`: the user's categories, hand-made transaction categories and budgets from `/api/user-data`; `CategorySpending`: spending and income per category and month; `BudgetPlan`, `BudgetMonth`: budget per month with rollover; `CategoryEdits`: recategorise and delete-a-category edits for the queue) |
| `App/` | SwiftUI app target "Wealth Manager SH", "Wealth SH" on the home screen (`WealthManager.xcodeproj`, iOS 27, Cerne identity: [`docs/design/IDENTITY.md`](docs/design/IDENTITY.md)), built on the Mac |
| `Config/` | `Signing.xcconfig` (the published app's team, for Xcode Cloud); another developer's team goes in the git-ignored `Signing.local.xcconfig` |
| `docs/diagrams/` | functional and architecture diagrams: layout as code (`gen.py`), Excalidraw scenes, SVG exports |

## Features

| Feature | Backend route | State |
|---|---|---|
| Net worth per currency, summed on the phone from the accounts (the backend's totals, flagged as not checked, when they are unavailable); the worth tile shows gross and net, and once a property is entered the same two including real estate (gross + the properties, net minus every credit); all visible, a tap makes the next one large, the choice kept (#132, #168; mortgage = `loan.type` `mortgage`; a credit of unknown, generic or unlisted loan type is deducted with a line saying so); the type of a credit set by hand on its account screen (Mortgage, Consumer credit, Revolving credit, Other, or the bank's again), over the bank's; the line opens the list of the credits concerned; a choice made offline applies at once and says it waits to sync, a refused one goes back with a message (#143); connections needing attention | `GET /api/accounts`, `GET /api/summary`, `GET /api/user-data` and `POST /api/edits` (`account.loan_type`) | 🔵 summary screen written (view model Linux-tested, one column in every posture; list + detail on the iPhone Duo open comes with #35), Mac check pending; credit type built and driven on the simulator with fixtures (Debug launch arguments `-fixtures -fixtureScenario credits`, `creditsOffline` or `creditsRefused`), device check pending |
| Accounts by group, reorderable | `GET /api/accounts` | 🔵 "Accounts" entry on the summary opens the screen with the real client and an order file in Application Support (removed with the certificate); reloads with every summary refresh and each time it opens; the "All" tab shows the summary's worth tile, same figure large on both screens (#140, #168); a failed reload keeps the list and says its age (#117); built on the Mac, device check pending |
| Transactions (since a date, per account) | `GET /api/transactions` | ⚪ to do |
| Transactions kept on the phone, pulled by cursor (changes and deletions only); an account's transactions | `GET /api/transactions/feed` | 🔵 mirror and on-disk store tested (`TransactionMirror`, `FileTransactionMirrorStore`, `TransactionsModel`: 13-month window, kept when the backend is unreachable); a tap on an account (Accounts or a bank's accounts) opens its transactions by day, latest first, pending ones marked, pulled on open, on pull to refresh and with the summary (#134), built on the Mac, device check pending |
| Investments: positions per tax envelope, allocation by asset class and by envelope, defaults from the bank data that you can correct | `GET /api/accounts`, `GET /api/investments` | 🔵 "Investments" entry on the summary opens the screen with the real client; your corrections are kept in a file in Application Support, still there after a relaunch and after the certificate is deleted (they are your input, not bank data; Settings says so) (#32); reloads each time it opens; built on the Mac, checked on the simulator with synthetic data (Debug launch argument `-investmentsFixtures` for screenshots), device check pending |
| Real estate: your properties (name, purchase value, market value, surface), price per m², unrealised gain (excluding works, notary and agency fees), the mortgages set against each (one property at most per credit), equity, capital repaid, your share of a property and of its credits (a switch shows your share or 100 %; the worth tile counts your share only, #174), real-estate gross and net worth, curves of the equity and of the market values entered | `POST /api/edits` and `GET /api/user-data` (`property.data`), `GET /api/user-data/history`, `GET /api/accounts` (`loan.total_amount`), `GET /api/balances/history` | 🔵 engine and form rules Linux-tested (`Property`, `PropertyFigures`, `PropertyDraft`, `PropertyHistory`, `RealEstateModel`); "Real estate" entry on the summary, screens written, not compiled here: Mac build and device check pending (Debug launch arguments `-fixtures -fixtureScenario realEstate` or `realEstateUnsupported`); needs a backend with `property.data` (backend #72): with an older one the screen says properties cannot be saved yet (#144) |
| Add or repair a bank connection | `POST /api/webview/{connect,reconnect,manage}` + `patrimoine://powens-callback` | 🔵 flow and callback parsing Linux-tested (`BankConnectionsModel`, `PowensCallback`), "Banks" screen built on the Mac and captured with fixtures (Debug launch argument `-bankConnectionsFixtures`); "Banks" entry on the summary (and "Open Banks to repair" on a connection that needs attention, which leads to the Banks screen where its Repair button is, not to the Repair itself) opens it with the real API client; a connection the backend reports as `syncing` (optional field, backend #53) shows a loading animation with "First sync running…" or "Syncing…" on Banks and the summary, and Banks and the summary poll while one syncs; an add not listed yet shows "Adding your bank…"; a completed repair asks the backend to sync (#109; Debug launch argument `-bankConnectionsSyncing` for screenshots); an add that ends without finishing shows "The bank was not added." with a Retry (#109); a tap on a bank opens that bank's accounts (#123: the Accounts screen's groups, order and rows filtered by `id_connection`, disabled and hidden accounts greyed, "First sync running: accounts appear when it ends." for a bank with none yet, a failed reload keeps the last list; the Repair button on a row does not navigate; Debug launch arguments `-fixtures -fixtureScenario twoBanks` for screenshots), built on the Mac, device check pending; the webview flow is not yet checked on the device |
| Refresh now | `POST /api/sync` | 🔵 "Refresh banks" on the summary screen; also after each bank flow |
| Client certificate import (`.p12` → Keychain), certificate shown (CN, expiry, 30-day warning), re-import, delete | — | 🔵 first-launch and settings screens written, checked on the simulator with a synthetic `.p12` (`SetupModel` Linux-tested); the real `.p12` on the iPhone to check |
| Backend address (https only), changed from the settings sheet without relaunch; edits not sent yet are held for the address they were made for, and the summary offers to send them to the new one (but those whose field was edited there since) or discard them (#111) | — | 🔵 same screens, same check |
| Welcome screen when no backend is configured (first launch, after the certificate is deleted): "Add my backend" opens the first-launch setup, "Set up a backend" opens the backend repository until the bundled guide (#88); the demo choice comes with #89; Back always returns to it | — | 🔵 routing Linux-tested (`FirstScreenRouter`), `WelcomeView` written, not compiled here: Mac build and device check pending (#90) |
| API client (all routes above, typed errors, mTLS) | `/api/*` | 🔵 client written (Linux-tested, iOS transport to build on the Mac), screens with the app target |
| Performance: time-weighted return over 1M, 3M, year to date, 1Y and since origin (global, per asset class, per line) | — (computed on the phone) | 🔵 engine written and tested on synthetic series (`TimeWeightedReturn`), data pull and screen to do |
| Monthly balance: income, spending, savings capacity per month, internal transfers and deferred-card monthly debits left out | — (computed on the phone, from `GET /api/transactions/feed`) | 🔵 engine written and tested on synthetic data (`MonthlyBalance`), screen to do (#39) |
| Analysis scope: period (current month, last 3 / 6 / 12 months, this year, custom months), account categories, accounts one by one | — (computed on the phone, from `GET /api/accounts`) | 🔵 engine written and tested (`AnalysisScope`); the Spending screen uses it for its accounts, chosen by a switch each and kept on the phone; storage by the backend and the other screens to do (#37) |
| Retirement projection with "what if": savings to retirement and through it, in today's euros | — (computed on the phone) | 🔵 engine written and tested (`RetirementProjection`), screen and stored assumptions to do (#17) |
| Spending by category and monthly budget: per category and month, parent → child → transactions, internal transfers and deferred-card monthly debits left out; budget spent / remaining / over with rollover, a parent covers its children; recategorise, delete a category in use | `GET /api/user-data` (`category.data`, `transaction.category`, `budget.data`), `GET /api/user-data/history` (past budget amounts), `POST /api/edits`; sums computed on the phone | 🔵 engines written and tested on synthetic data (`CategoryBook`, `CategorySpending`, `BudgetPlan`, `BudgetMonth`, `CategoryEdits`); a hand-made category only (category rules: backend #5 lot 2), user data pulled and edits sent (`UserDataModel`, #111); "Spending" entry on the summary, hidden when the backend has no `/api/user-data`, opens the spending or income of a month or a longer period as a donut or monthly bars, down to the transactions, where each can be put in a category, a new one or one of 12 starter categories added on demand (#38, #9); investment accounts are left out unless you switch them on, account by account (#37); "3 months", "6 months" and "1 year" are complete months; built on the Mac, checked on the simulator with synthetic data (Debug launch argument `-spendingFixtures` for screenshots), device check pending; `/api/user-data/history` and budget screen to do (#9) |
| Household views: net worth as me, partner or household (joint accounts split by their share, unassigned accounts "to label") | `GET /api/user-data` (`account.assignment`) + `GET /api/accounts` | 🔵 engine written and tested (`HouseholdViews`, `AccountAssignments`), user data pulled (`UserDataModel`, #111), view switcher and owner picker to do (#8) |
| Net worth over time: chart over 1M / 3M / 1Y / all, assets, liabilities, liquid net worth, debt-to-assets | `GET /api/balances/history` | 🔵 computed on the phone from the balance observations it keeps (Linux-tested), screen built and captured on the simulator; one column in every posture; "Net worth history" entry on the summary, hidden when the backend has no history endpoint (asked with the summary's refresh) (#16); the axis spans the range picked, and an account first seen later counts at its first known balance until then, drawn dashed (#170, not compiled here: Mac build pending); the swipeable headline of the summary is to do; device check pending |

The net worth history without a backend (Debug builds only): launch with `-fixtures -screen history`, and optionally
`-fixtureScenario` followed by `history` (default), `startsToday`, `empty`, `lateLoan` or `unreachable`; all values
are invented, e.g. `xcrun simctl launch booted com.francoisgn.wealthmanager -fixtures -screen history`.

The Spending screen in the same way (Debug builds only, invented values, edits kept in memory): `-spendingFixtures`, after
its options `-spendingScenario` (`categories` by default, `noCategory`, `empty`, `emptyNoCategory`, `allCategorised`, `unreachable`, `certificate`, `refused`,
`refund`, `currencies`), `-spendingPeriod` (`currentMonth`, `previousMonth`, `threeMonths`, `sixMonths`, `year`),
`-spendingSide income`, `-spendingChart bars` and `-spendingOpen` followed by a category id or `uncategorised`.

## Quick start

```bash
# Package tests: Linux (Swift 6.2 toolchain) or Mac
cd WealthCore && swift test

# Other checks, as CI runs them
pre-commit run --all-files
swift format lint --strict --recursive App WealthCore/Sources WealthCore/Tests WealthCore/Package.swift

# App build (Mac, Xcode 16 or later), unsigned like CI
xcodebuild build -project WealthManager.xcodeproj -scheme WealthManager \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

Running it on your phone:

1. Deploy the [backend](https://github.com/francoisgn/ios-app_wealth-suite_backend#run-your-own) and issue a client
   certificate for the phone (`mtls/issue-client.sh iphone <dir>` in the backend repo).
2. Owner: nothing to do (the team is in `Config/Signing.xcconfig`). Another developer: `cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig` and put your Apple team id in it (the
   file is git-ignored; do not pick the team in Xcode's Signing tab, which would write it into the project).
3. Open `WealthManager.xcodeproj`, select your iPhone, Run. If you fork it, change `PRODUCT_BUNDLE_IDENTIFIER` too.
4. At first launch, enter your backend address (https only), choose the `.p12`, type its password and tap Import: the
   summary opens without a relaunch. The gear on the summary screen changes the address, replaces or deletes the
   certificate (deleting it also wipes the bank data cached on the phone).

Setup check without the file picker (Debug builds only): `-p12Path <file>` picks that file, `-autoImport` also imports it,
with the password read from the environment variable `WEALTH_P12_PASSWORD` (`SIMCTL_CHILD_WEALTH_P12_PASSWORD` for
`simctl launch`); `-backendURL https://host` sets the address; `-openSettings` opens the settings sheet. A simulator build
needs ad-hoc signing (`CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES`) for the Keychain to accept the identity: an
unsigned build reports "could not be saved to the Keychain".

Screens without a backend (Debug builds only): launch with `-fixtures`, and optionally `-fixtureScenario` followed by
`attention` (default), `allGood`, `waiting`, `noAccounts`, `currencies`, `accountsUnavailable`, `twoBanks`, `noEndpoint` (no history route: the summary has no history entry), `realEstate` (a property with its mortgage), `realEstateUnsupported` or `unreachable`; all values are invented.
`attention` and `allGood` serve a synthetic household on every route: 24 months of accounts, transactions, balance
history and positions (`SyntheticBackend`, deterministic), e.g.
`xcrun simctl launch booted com.francoisgn.wealthmanager -fixtures -fixtureScenario allGood`.

## Source map

<!-- readme:begin sitemap -->
```text
App/                         — the SwiftUI app "Wealth Manager SH": screens, theme, debug fixtures; start at WealthManagerApp.swift
WealthCore/                  — Swift package: backend contract, client certificate, API client, engines; tested with swift test
Config/                      — Signing.xcconfig (the published app's team, for Xcode Cloud)
Support/                     — Info.plist
WealthManager.xcodeproj/     — the Xcode project (scheme WealthManager)
docs/                        — DECISIONS.md, DELIVERY.md, diagrams/ (functional, architecture and their sources) and design/ (Cerne identity, rendered assets)
AGENTS.md                    — rules for every coding agent working here
CLAUDE.md                    — entry point for Claude Code, points other agents to AGENTS.md
CONTRIBUTING.md              — how to contribute (issue, claim, test first, draft PR)
SECURITY.md                  — how to report a security problem
LICENSE.md                   — PolyForm Noncommercial 1.0.0
README.md                    — this page
```
<!-- readme:end sitemap -->

## Contributing

Contributions are welcome, through issues first: describe the intent and the definition of done, claim it, write
the test before the code, open a draft PR. The full path is in [CONTRIBUTING.md](CONTRIBUTING.md); coding agents
also read [AGENTS.md](AGENTS.md). PRs go to `develop`; `beta` ships to TestFlight and `master` to the App Store
([docs/DELIVERY.md](docs/DELIVERY.md)).

## License

[PolyForm Noncommercial 1.0.0](LICENSE.md): free to use, study, modify and share for any noncommercial purpose
(personal use, research, education, charities, public institutions), keeping the license and the `Required Notice`
line. Commercial use needs a separate license: open an issue to ask.

## Support

If this project saves you an afternoon, you can buy me a coffee.

<p align="center">
  <a href="https://buymeacoffee.com/francoisgn"><img alt="Buy me a coffee" src="https://img.shields.io/badge/Buy%20me%20a%20coffee-%E2%98%95-FFDD00?logo=buymeacoffee&amp;logoColor=black"></a>
</p>
