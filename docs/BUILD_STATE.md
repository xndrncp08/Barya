# Barya build state

## Current checkpoint

Phases 0–3 have a locally runnable foundation. Phase 4 includes transfers, reversals and read-only statement reconciliation. Phase 6 includes posted cash history and isolated cash scenarios. The application is suitable for synthetic evaluation. Production, physical devices, and the full product brief remain open.

| Area | Implemented |
| --- | --- |
| Identity | Provisional Orbit SVG paths, outlined wordmark, adaptive palettes, motion with reduced-motion fallback, favicon/PWA/touch/iOS assets and social image. Option 02 comparison remains blocked on the source reference. |
| Ledger | CAD-first exact minor-unit accounting, account creation and opening balances, expenses, income, one-currency transfers, reversals, tenant security and revision-aware retries. |
| Web | Landing, password sign-in for configured accounts, synthetic workspace, overview, Wallet, Chronos, Multiverse, command shortcuts, transaction search and statement comparison. |
| iOS | SwiftUI navigation, Swift Charts, Wallet, Chronos, Multiverse and statement comparison. Device-only Keychain, encrypted SQLite, local device lock, offline queue and visible sync status. |
| Sync | Both use one Go API. Foreground cursor polling, bounded incremental catch-up with durable checkpoints, offline queues, idempotency and explicit conflict review. |
| Cash comparisons | Historical cash uses posted dates. Account reconciliation computes statement minus ledger. Scenarios compare an isolated baseline with a hypothetical purchase or deposit. Both previews are read-only and versioned. |
| Infrastructure | OpenAPI contract and generated TypeScript types, local PostgreSQL harness, Compose, CI workflow, and Render/Vercel/Supabase configuration. Swift uses typed Foundation request models. |

## Verification

- PostgreSQL 16.15 migration and forced RLS assertions in a disposable local database. Go race/integration tests cover ownership, parallel duplicate delivery, stale writes, balanced postings, transfer/reversal cases, reconciliation and scenario isolation. Go vet passed.
- Node 22 type checking and lint, four financial presentation and feed tests, and a production Next.js build. npm's production audit reported zero known vulnerabilities when checked.
- Six Playwright journeys passed in both Chromium and WebKit. They exercised desktop, tablet and dark mobile layouts, command navigation, Chronos scrubbing, offline shell reopening, queue persistence, reconciliation and scenario isolation. The feed-specific tests interrupt the second page and simulate a stale server, verifying the saved revision, draft preservation and absence of another full download.
- Xcode 27.2 built the app. Seven Swift unit tests and two UI tests passed on the iPhone 18 Pro simulator with iOS 27.2. An iOS account appeared through the browser feed without a reload or full snapshot. The already-open iOS wallet also received a server-side account change.
- Render Blueprint and Vercel configuration checked against published JSON schemas. Compose YAML parsed and the Actions workflow passed actionlint. Hosted CI and Docker runtime still require execution.

On an Apple M4 with macOS 27.0.1, Go 1.27.4, PostgreSQL 16.15 and a seeded 16-mutation wallet, a single Node client sampled 120 sequential warm loopback requests per endpoint after 20 warm-ups. This includes HTTP round trip and response parsing. Wallet p95 was 15.65 ms and unchanged cursor p95 was 8.78 ms. Hosted latency, cold launch, cached rendering and the foreground sync latency target remain unmeasured.

In the local feed check, a 126-entry synthetic ledger contained 26,892 bytes in the uncompressed full response and 414 bytes in the uncompressed latest-revision page. Catch-up from zero completed in a 100-revision page and a 26-revision page.

## Next implementation

1. Add Supabase Realtime wakeups and exercise expiration, switching accounts, interrupted attachments, and physical-device network transitions with isolated accounts.
2. Add durable reconciliation records, budgets, obligations, goals and confirmed CSV import batches on the shared ledger.
3. Build the authorized EventKit and ICS import slice with stable shift identity, explicit calendar selection, DST fixtures, and both clients showing synchronized shifts. Add versioned Canadian payroll rules using current CRA and Alberta sources before presenting net-pay estimates.
4. Add saved scenarios and forward forecasts from actual planned bills and shifts. Expand to the remaining investment, debt, tax, automation, intelligence, and native extension modules after those foundations are verified.

## Active limits

The reference image has not been supplied. The current SVGs require visual comparison before production brand approval. A hosted Supabase staging project, hosted sign-in, browser shared-device protections, device revocation, physical-iPhone verification, Docker execution, deployment and performance targets remain unverified. No paid service, production migration or app publication has been performed.
