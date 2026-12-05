# Barya build state

## Current checkpoint

The ledger, sync and identity foundation is joined by the first interconnected vertical slice: **work → paycheque → forecast → explanation**. A shift recorded or imported on either client changes the estimated paycheque, which changes the projected cash balance. The Future workspace explains the difference with the exact events and mutations that caused it. Everything runs on synthetic data locally. Production, physical devices and most of the product brief remain open.

| Area | Implemented |
| --- | --- |
| Identity | Provisional Orbit SVG paths, outlined wordmark, adaptive palettes, motion with a reduced-motion fallback, and favicon, PWA, touch, iOS and social image assets. The Option 02 comparison is still blocked on the source reference. |
| Ledger | CAD-first exact minor-unit accounting: account creation and opening balances, expenses, income, one-currency transfers, reversals, tenant security and revision-aware retries. |
| Work | Alberta hourly employment and shifts, entered manually or imported from an .ics export (with stable identity from the event UID). Paid time accounts for DST and overnight shifts, and Alberta overtime takes the greater of daily or weekly. Supported pay frequencies are weekly, biweekly, semimonthly and monthly. Paycheques are estimated under the CRA T4127 2026 and 2027 rule sets, with a full breakdown. Cost in time converts a price into working hours. |
| Future | A server forecast covering 7–120 days, built from posted entries (confirmed), estimated paycheques and recurring bills (planned). It is reproducible at any wallet version, and "What changed" compares against the version the device last reviewed. |
| Web | Today, Money, Work and Future workspaces. Future contains Forecast, Chronos and Multiverse. Also landing, sign-in, the command palette, transaction search and statement comparison. |
| iOS | SwiftUI tabs: Home, Wallet, Work, Chronos (History and Future) and Multiverse, plus statement comparison. Device-only Keychain, encrypted SQLite, a device lock, an offline queue and visible sync status. |
| Sync | One Go API. Foreground cursor polling, bounded incremental catch-up with durable checkpoints, offline queues, idempotency and explicit conflict review. Plan changes travel in the same revision feed. |
| Infrastructure | OpenAPI contract and generated TypeScript types, a local PostgreSQL harness, Compose, a CI workflow and Render, Vercel and Supabase configuration. |

[Feature parity](FEATURE_PARITY.md) lists each capability per client with its verification.

## Verification (2026-12-04, Apple M4, macOS 27.0.1)

- **PostgreSQL 16.15 policy tests** in a disposable database:
  - forced RLS on all tables;
  - append-only journal;
  - plan rows can only open, or close once, at the revision being written;
  - cross-tenant plan writes are rejected.
- **Go 1.27.4 tests**, with the race detector and against PostgreSQL:
  - payroll fixtures derived step by step from the T4127 formulas;
  - a reconciliation of every published bracket constant and CPP maximum;
  - contribution caps and the CPP2 boundary;
  - pay periods, overtime, DST and overnight shifts, distant anchors;
  - an end-to-end test showing that removing a shift lowers the paycheque, the forecast comparison names the cause, and recomputing the earlier version reproduces its result exactly;
  - tenant isolation and idempotent retries.
- **Node 22 checks:** type checking and lint pass. 7 unit tests pass, covering money, feed merging with plan pages, and calendar import edge cases (alarms, recurrence overrides, quoted and Windows zones). The production Next.js build passes.
- **Playwright:** 7 journeys pass in Chromium, including an axe audit of Today. The new journey shows a shift removed by another client reaching the open web workspace, the forecast explaining the lower paycheque, and "Mark reviewed" persisting across a reload.
- **Xcode 27.2, iPhone 18 Pro simulator (iOS 27.2):**
  - 14 Swift unit tests pass, including plan-feed acceptance and rejection, legacy cache decoding, plan drafts and forecast decoding.
  - 3 UI tests pass against a live synthetic API. They cover shift entry, a remote plan-only feed page, paycheque estimates and adding a bill.
  - The cross-device runner confirmed that a native write reached an already-open browser through the incremental feed.

### Latency

Method: a single Node client on loopback, 20 warm-ups, then 120 sequential requests, timed including the HTTP round trip and parsing. Data: the sample wallet plus 261 synthetic shifts covering a year.

| Request | p50 | p95 |
| --- | --- | --- |
| 60-day forecast | 1.62 ms | 1.83 ms |
| 120-day forecast with comparison | 2.68 ms | 3.08 ms |
| Wallet snapshot | 1.28 ms | 2.20 ms |

Hosted latency, cold launch and foreground sync time remain unmeasured.

## Next implementation

1. **Sentinel, starting with payroll.** Match each estimated paycheque against posted income near its pay date. Flag missing deposits and differences beyond a stated tolerance, show the supporting records, and surface the results in a Financial Inbox on Today.
2. **Earning statement import.** Use statement PDFs (or confirmed actual pay) to record actual hours and deductions and to seed year-to-date CPP and EI. Add holiday pay, business-day pay-date rules and multiple jobs with combined tax.
3. **Native calendar sync.** EventKit with explicit calendar selection on iOS, using the same UID-derived shift identity as the web import.
4. **Saved scenarios.** Multiverse branches stored as immutable snapshots that layer onto the forecast: job offers (Career), purchases (Decision Lab, Carbon) and reduced hours.
5. **Sync and session hardening.** Supabase Realtime wakeups, per-client rate limiting in front of Supabase Auth, durable refresh-token rotation on iOS, and an expired-session and device-revocation pass.

## Active limits

- **Payroll scope.** Estimates cover Alberta only, claim code 1, and one job per user in the interfaces. They exclude holiday pay, tips, bonuses, benefits, other payroll deductions and prior-employer year-to-date amounts. Pay dates are not moved off weekends or holidays.
- **2027 values.** The 2027 rules (including the base CPP rate reduction to 4.75%) were transcribed from the 124th edition. They have not yet been cross-checked against CRA's PDOC calculator.
- **Time zone data.** The bundled zone data records Alberta on permanent UTC−6 from November 2026. Clients with older zone data may show imported shift times an hour apart until updated.
- **Auth rate limiting.** All Supabase Auth calls leave from the API's single IP, so Supabase's per-IP limits apply to every user together. This needs a per-client limiter and adjusted project limits before hosted use.
- **Not yet done.** The brand reference has not been supplied. Hosted Supabase staging, hosted sign-in, physical-iPhone verification, Docker execution, deployment and performance targets remain unverified. No paid service, production migration or app publication has been performed.
