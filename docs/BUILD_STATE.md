# Barya build state

## Current checkpoint (2026-12-05)

Barya connects work, pay, cash, plans and decisions in one versioned model. Shifts become paycheques under published CRA rules. Paycheques reconcile with deposits and pay statements. All of these feed a reproducible forecast, and Multiverse scenarios, Decision Lab, Sentinel and Autopilot run on that forecast without touching the ledger. Everything runs on synthetic data locally. The Orbital interface redesign is in progress (see [ORBITAL.md](ORBITAL.md)). Production, hosted services and physical devices remain unverified.

| Area | Implemented |
| --- | --- |
| Ledger | Exact minor-unit, append-only accounting covering accounts, expenses, income, transfers and reversals. Tenant isolation is forced by RLS, and writes are revision-aware and idempotent. |
| Payroll | **Rules:** CRA T4127 option 1 for 2026 and 2027, plus carried-forward rules labelled "projected" for later pay dates. **Employers:** several at once, each withholding independently with its own TD1 claim amounts. **Pay:** hourly or salary with rate history, employment start and end dates (salary prorated), Alberta overtime, general holiday pay with the average daily wage, vacation paid per cheque or accrued, bonuses taxed with the bonus method, and pre-tax and after-tax deductions. **Dates and totals:** weekend and holiday pay-date rules, and year-to-date figures from statements. |
| Reconciliation | Explained deposit candidates; matches and rejections need the user's confirmation. A deposit pays one cheque, and reversed deposits unlink. Matched cheques leave the forecast. Pay statements are parsed from device-extracted text with provenance, de-duplicated, compared line by line, and their YTD figures are applied. |
| Calendar | Web: .ics import with stable UID identity. iOS: EventKit import that retires shifts only after a complete, authorized read, plus background refresh. |
| Forecast | 7–120 days (365 inside Multiverse), with basis labels, the What changed comparison and reproducibility at any version. |
| Multiverse and Decision Lab | Versioned scenarios: pinned or live, fork, archive, and promotion to planned records after confirmation. Comparison metrics: ending, lowest, shortfall days, runway, debt and net worth. Decision templates: purchase, job, move, vehicle (finance or cash), fewer hours and extra shift. |
| Sentinel and Inbox | Eight explained rules with fingerprints, dismiss, snooze, resolve and preferences, and targeted reevaluation. The inbox combines findings, paycheques awaiting a decision, bills and Autopilot messages. |
| Autopilot | Trigger, condition and action rules on virtual records only, with dry runs (including disabled rules), idempotent server-authored runs, retries and no self-triggering. |
| Auth | Local JWKS token verification, per-client `Sb-Forwarded-For` with a secret key, a signed web proxy address or trusted hops, and limiters per IPv6 /64, per email and address, and per email. |
| Web | Workspaces: Today (briefing, Inbox), Money (ledger, Autopilot), Work (jobs, paycheques, statements, Cost in time) and Future (forecast, Chronos, Multiverse, Decision Lab). Orbital palette and Geist type are adopted; the full redesign is in progress. |
| iOS | Native Work (several employers, full terms, bonuses), paycheque review, EventKit and statement import (PDFKit, Vision, Share Extension), the Home brief with Cost in time, Chronos and Future, and Multiverse previews. Native Orbital and Barya Live are in progress. |

[Feature parity](FEATURE_PARITY.md) maps each capability to its clients and checks.

## Verification (2026-12-05, Apple M4, macOS 27.0.1)

- **PostgreSQL 16.15** policy tests:
  - every table forces tenant RLS;
  - every versioned table carries the revision trigger;
  - the runtime role cannot update any versioned column except `valid_to`, and cannot delete from any table.
- **Go 1.27.4:** 54 unit tests, plus race-enabled integration tests against PostgreSQL:
  - **Payroll:** CRA calculator cases; holiday pay; salary, bonus and deductions; claim code 0; YTD snapshots; distant anchors.
  - **Forecast and reconciliation:** the shift-to-forecast chain; reconciliation and double-counting; statements and duplicates.
  - **Scenarios:** pinned vs live scenarios with no ledger writes; financing vs cash decisions; bounded overlays.
  - **Sentinel and Autopilot:** inbox dismissal and targeted reruns; Autopilot dry, real, idempotent and forged runs and feed accounting.
  - **Auth:** concurrent token verification with one key fetch, forged and expired tokens, key-rotation throttling, simultaneous sign-ins, spoofed headers, lockout resistance, IPv6 /64 grouping, signed proxy addresses and refresh limits.
- **CRA Payroll Deductions Online Calculator** (version 2026-12-03, Alberta, synthetic amounts, eight cases): six match to the cent. Two differ by one cent in one tax line: federal tax at $9,000 biweekly in the basic personal amount phase-out, and provincial tax on a $1,000 bonus. Their source has not been identified, and they are pinned as known differences.
- **Web:** type checking and lint, 18 unit tests, a production build, and 17 Playwright journeys in Chromium, with axe on Today, Inbox and Multiverse.
- **iOS** (Xcode 27.2, iPhone 18 Pro simulator, iOS 27.2): 43 unit and 7 UI tests pass against a live synthetic API. These cover paycheque confirm and undo, statement import through the App Group, calendar import with a test event source, and Home. The cross-device runner confirmed that a native write reached an open browser through the feed. These are simulator results, not physical-device results.

### Latency

Method: a Node client on loopback, 20 warm-ups, then 120 sequential requests, with the sample wallet plus 261 synthetic shifts. A 60-day forecast had a p95 of 1.83 ms, a 120-day forecast with comparison 3.08 ms, and a wallet snapshot 2.20 ms (measured on 2026-12-04, before scenarios and Sentinel).

## Next implementation

1. Finish Orbital: the web shell and workspaces, landing and sign-in, the native Orbital direction, then an independent screenshot review.
2. Barya Live: work-session Live Activities, widgets and App Intents (in progress).
3. Hosted staging: a Supabase project with IP forwarding enabled, Render and Vercel with `BARYA_PROXY_SECRET`, and measured hosted latency.
4. Savings goals (Sentinel's goal rule and scenario goal dates depend on them), transaction categories in the ledger views, and Replay or Wrapped built on verified history.

## Active limits

- **Payroll scope.** Estimates cover Alberta only. They exclude tips, taxable benefits, provinces other than Alberta, and Payments Canada processing calendars beyond weekends and Alberta general holidays. Later-year pay dates use projected rules until CRA publishes them.
- **Statement parser.** It has been tested on synthetic Dayforce-style and generic text, not on real employer statements.
- **Per-instance state.** Sentinel's cache and the auth limiters live in memory per API instance; multiple instances need shared storage.
- **Migrations.** The 2026-12-04 and 2026-12-05 migrations were amended in place before being applied anywhere outside disposable databases. Any database that applied an earlier draft must be recreated.
- **Not verified.** The brand reference image has not been supplied. Hosted Supabase, deployment, physical-iPhone behaviour (EventKit permissions, the Share Extension, background refresh), Docker execution and hosted latency remain unverified. No paid service, production migration or publication has been performed.
