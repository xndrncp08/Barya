# Architecture and security

## Ledger

The Go API is the sole financial write path. PostgreSQL stores payment entries as a debit and credit pair at the same absolute amount, in a single transaction. Account ownership and currency are constrained by composite foreign keys. The account types in this slice are cash, chequing, savings, and credit card. CAD, USD, EUR, GBP, and PHP use two decimal digits. Client amounts travel as strings, and the API validates precision before converting to integer minor units. Journal history is immutable. A correction adds a reversal with the original postings exchanged.

A wallet's version increments once per accepted mutation. The API records each client mutation ID and request hash in the same database transaction as the write. Repeating the same ID and request after an interrupted response returns the current wallet. A stale expected version or a reused ID with different content produces an explicit conflict. Actual history uses the effective civil date. Wallet account totals include posted entries, and history and statement comparisons use only entries through their selected date.

Statement reconciliation compares a signed statement amount with one account's historical ledger balance. The reported difference is statement minus ledger. Multiverse runs independent what-if branches from historical cash through the anchor date, up to the current UTC date. Cash, chequing, and savings are included, with a separate calculation per currency. Only entered hypothetical events move cash during the preview. Future posted entries, bills, income, interest, tax, and market changes do not enter the projection automatically. Both previews return their calculation and wallet versions.

## Synchronization

Clients persist a confirmed wallet snapshot and pending queue scoped to the authenticated identity. The initial load reads `GET /v1/wallet`. Foreground refresh requests `GET /v1/wallet/feed?after=<version>`, which returns a contiguous page of at most 100 mutations. Each page contains the new immutable journal entries and the latest balances of affected accounts through that page's revision. Account and entry order stays consistent with the full snapshot. The feed reads existing mutation and journal history in one tenant-scoped, repeatable-read database transaction.

A client verifies a page before saving the updated wallet and revision together. It resumes from the last saved revision after an interruption and ignores a page whose starting revision has already been superseded by another local writer. A server cursor behind the saved revision suspends delivery and preserves both confirmed records and drafts. Retry once the server has recovered. Revision comparisons assume one ledger history. A restore followed by writes that reuse revision numbers needs a separate recovery procedure. For disposable demos, use a fresh browser profile or a new web origin and native API port when starting a fresh database.

Clients send the oldest queued mutation with its saved ID and expected revision. An interrupted response can be retried with the identical request. A conflict pauses the queue for explicit review. Applying a rejected change to the latest wallet uses a new ID and version. Browser tabs coordinate replay using Web Locks where available. The browser service worker caches the public app shell and static assets for offline reopening.

Foreground delivery still uses polling. Supabase Realtime wakeups, paginated historical browsing, and partial mutation acknowledgements remain open. The initial snapshot and successful mutation replies currently contain complete wallet history. Deploy the additive Go endpoint before updating clients.

## Threat model

- **Compromised or stale clients.** Supabase Auth's authenticated user endpoint validates the access token server-side. Go attaches that verified UUID in a transaction-local PostgreSQL scope. Forced RLS, a dedicated runtime role, composite ownership constraints, idempotency and version checks defend data access and writes. Network timeouts, body caps, strict JSON decoding, and a bounded input domain limit exposure. There is no paid or external AI path.
- **Web session abuse.** The Next.js API uses HttpOnly cookies, secure cookies on HTTPS, same-origin write checks and an owner guard. Financial API responses are marked no-store, and the page uses a nonce-based script CSP. Browser ledger data and pending drafts live in that user's browser profile in IndexedDB. Browser profile access, malicious same-origin code, quota eviction, and clearing site data can compromise that cache or remove pending drafts. Sign-out hides the workspace. It does not erase browser database records or revoke all devices.
- **Native device access.** iOS stores sessions in device-only Keychain items. An AES-GCM encrypted, backup-excluded SQLite cache holds snapshots and queued changes. Enabling the device lock uses LocalAuthentication. Physical-device security, revocation, and background behavior need further verification.
- **Operational access.** Keep the runtime role separate from the migration role. Use TLS for hosted Go, Supabase and Postgres connections. Keep demo authentication restricted to local synthetic environments. The API uses Supabase's publishable API key, with no service-role key in either client. MFA, rotation and revocation workflows, shared-device browser protection, storage policies, exports, account deletion, and an external audit remain open.

## Hosting preparation

- **Supabase.** Use an isolated staging project to apply and verify the migration first. [Role provisioning](../supabase/README.md) describes the database login needed by the API. Verify Auth and use a dedicated TLS runtime connection string. Keep the `barya` schema absent from Data API exposed schemas.
- **Render.** The Blueprint builds the Go API from its Dockerfile. Set `DATABASE_URL`, `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` through Render; the configuration has manual deployment enabled and a health endpoint. Free-tier cold starts affect latency tests.
- **Vercel.** Set the project root to `apps/web`, enable source files outside that directory, and configure server-only `BARYA_API_URL`. Set `BARYA_SITE_URL` to the public app URL if a different canonical domain is used. Enable no demo variables in hosted environments.
- **iOS.** Configure the HTTPS API URL, signing team and bundle identifier for device installation. See the [native guide](../apps/ios/README.md). Store submission and TestFlight distribution need separate authorization.
