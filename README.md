# Barya

**Money meets time.**

Barya is a personal finance workspace with a Next.js web app and a native SwiftUI app. Both connect to one Go API and one PostgreSQL ledger.

The current build supports accounts, income, expenses, same-currency transfers, reversals, historical statements and read-only scenario comparisons. It also connects work to money: Alberta hourly shifts produce estimated paycheques under published CRA payroll rules, and those feed a reproducible cash forecast that explains what changed and why. Both apps save supported wallet changes locally and retry when they reconnect. The implementation and remaining product phases are tracked in [Build state](docs/BUILD_STATE.md).

## Start with synthetic data

Install Node 22+, Go 1.26+, and PostgreSQL 16 server and client tools. Make sure `initdb`, `pg_ctl`, and `psql` are on your PATH. On a Homebrew install, add `$(brew --prefix postgresql@16)/bin` to PATH.

```sh
npm ci
scripts/with-local-wallet.sh npm run dev -w @barya/web -- -H 127.0.0.1 -p 3000
```

Open [http://127.0.0.1:3000/workspace](http://127.0.0.1:3000/workspace) and use **Open sample workspace**. The script starts a private disposable PostgreSQL database and a Go API bound to loopback, loads a fictional wallet, and stops both when the command exits. Start with a fresh browser profile if a previous disposable database used the same web origin. Real data belongs in a separately configured environment.

To use the same sample wallet on the Simulator, export a locally generated `BARYA_DEMO_TOKEN` before starting the script. Use the same token and the loopback API at port 8841 in the [iOS setup](apps/ios/README.md). `BARYA_LOCAL_PORT` overrides that port.

To verify a native write arriving in an already-open browser, build the web app, then point the shared test at a Simulator UUID from `xcrun simctl list devices available`:

```sh
npm run build
scripts/with-local-wallet.sh scripts/verify-cross-device.sh <simulator-uuid>
```

Local Docker Compose can persist a synthetic database between runs. Fill in distinct hexadecimal environment values using [.env.example](.env.example), then run `docker compose up --build`. The web app still runs separately. The Compose API defaults to port 8080.

## Verify

```sh
npm run check
npm test
npm run build
supabase/tests/local-postgres.sh
npx playwright install chromium
scripts/with-local-wallet.sh npm run test:e2e
```

The native UI tests share the synthetic API through the cross-device runner. A simulator keeps its encrypted cache per server origin, so use a new `BARYA_LOCAL_PORT` (or uninstall the app) after starting a fresh database:

```sh
BARYA_LOCAL_PORT=8870 scripts/with-local-wallet.sh scripts/verify-cross-device.sh <simulator-uuid>
```

The [architecture and security notes](docs/ARCHITECTURE.md) explain financial rules, payroll estimates, forecasting, synchronization and deployment boundaries. [Feature parity](docs/FEATURE_PARITY.md) tracks the web and iOS clients. The [API contract](packages/api-contracts/barya.openapi.yaml) defines the shared requests. Regenerate TypeScript types with `npm run generate:api`. iOS uses typed Foundation requests against the same contract.

The [brand guide](assets/brand/README.md) records the status of the Orbit artwork and explains how to regenerate platform assets. [Third-party notices](docs/THIRD_PARTY_NOTICES.md) cover the dependencies and fonts used here.
