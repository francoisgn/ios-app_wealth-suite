# Test fixtures

Synthetic data only: no real account, no real certificate.

| File | What |
|---|---|
| `summary.json` | shape of `GET /api/summary` (backend `store.py`), invented values |
| `cert-utctime.der` | self-signed public certificate, CN `test-device`, notAfter 2028-12-06 13:04:14 UTC (UTCTime) |
| `cert-generalizedtime.der` | CN `far-device` (after O), notAfter 2052-12-10 13:04:14 UTC (GeneralizedTime) |
| `cert-no-cn.der` | subject without CN |
| `investments-with-details.json` | `GET /api/investments` with the fields backend #18 adds (`asset_category`, `unitprice`, `vdate`, `deleted`, `deleted_at`; shape of backend draft PR #20 at 8ed9add): a live row, a gone one served with its last known values, null in every new column; invented values |
| `accounts.json`, `transactions.json`, `investments.json` | shapes of `GET /api/accounts`, `/api/transactions`, `/api/investments` (backend `store.py`), invented values, null in every nullable column |
| `balance-history.json` | shape of `GET /api/balances/history` (backend `store.py` › `balance_history` at b419e90), invented values, `observed_at` with and without microseconds, null in every nullable column |

Generated with `openssl req -x509` (OpenSSL 3.0); the private keys were discarded.
