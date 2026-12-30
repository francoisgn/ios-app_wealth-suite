# Security

This app shows bank data for one person. Reports are welcome and handled seriously.

## Supported versions
The `develop` branch, and `master` once the app is published on the App Store. There are no maintained releases yet.

## Reporting a vulnerability
**In private, never in an issue, a PR or a public discussion.**

- [Open a private report](https://github.com/francoisgn/ios-app_wealth-suite/security/advisories/new)
  (Security tab → "Report a vulnerability").
- Include: the commit, the file, the steps to reproduce, the effect (what an attacker gets), a fix if you have one.
  No real secret, token or bank data in the report.

## What to expect
- Acknowledgement within **7 days**; then a confirmation or a reasoned refusal, a fix and an advisory (credited if
  you wish). Spare-time project: no guaranteed delay for the fix.
- Please disclose nothing before the fix is published.

## Scope
| In scope | Examples |
|---|---|
| Client certificate | the .p12 or its password readable outside the Keychain, or exported with a backup |
| Data | bank data written to logs, caches readable by other apps, or snapshots |
| Network | the app accepting a server certificate it should refuse, or sending the client certificate to another host |
| Powens webview | the callback URL (patrimoine://powens-callback) usable by another app to inject a result |

Out of scope: Powens and the backend (report to them; backend: ios-app_wealth-suite_backend), automated reports without
an exploitation scenario.
