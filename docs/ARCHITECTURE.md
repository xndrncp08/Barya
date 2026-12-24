# Architecture and security

## Ledger

The Go API is the sole financial write path. PostgreSQL stores payment entries as a debit and credit pair at the same absolute amount, in a single transaction. Account ownership and currency are constrained by composite foreign keys. The account types in this slice are cash, chequing, savings, and credit card. CAD, USD, EUR, GBP, and PHP use two decimal digits. Client amounts travel as strings, and the API validates precision before converting to integer minor units. Journal history is immutable. A correction adds a reversal with the original postings exchanged.

A wallet's version increments once per accepted mutation. The API records each client mutation ID and request hash in the same database transaction as the write. Repeating the same ID and request after an interrupted response returns the current wallet. A stale expected version or a reused ID with different content produces an explicit conflict. Actual history uses the effective civil date. Wallet account totals include posted entries, and history and statement comparisons use only entries through their selected date.

Statement reconciliation compares a signed statement amount with one account's historical ledger balance. The reported difference is statement minus ledger. Multiverse runs independent what-if branches from historical cash through the anchor date. Server date checks accept the client's local date up to today in UTC+14, the furthest-ahead zone. Cash, chequing, and savings are included, with a separate calculation per currency. Only entered hypothetical events move cash during the preview. Future posted entries, bills, income, interest, tax, and market changes do not enter the projection automatically. Both previews return their calculation and wallet versions.

## Work and forecasting

Employment, shifts and recurring obligations are plan records, not ledger entries. Each change is a wallet mutation (`employment`, `shift` with up to 100 shifts, `obligation`, `retire`), so plans share the ledger's revision, idempotency, offline queue and conflict handling. Plan tables are versioned: a row is valid from the revision that created it until the revision that replaced or retired it. The runtime role may insert rows and set `valid_to` once, and a trigger rejects any other update. A calendar re-import that matches the current shift exactly creates no new row.

**Payroll** follows CRA T4127 option 1 for periodic pay with claim code 1 and no other payroll deductions. Rule sets are versioned per edition and selected by pay date: `ca-ab-2026-01` (122nd edition) and `ca-ab-2027-01` (124th edition, which reduces the base CPP rate to 4.75%). Pay dates without published rules return gross pay with deductions marked unsupported. Arithmetic uses exact rationals and rounds each statutory amount half-up to cents. A test reconciles every published bracket constant and CPP maximum.

**Schedules:**
- A shift belongs to its local start date. Its paid time is the elapsed wall time in the employment's IANA zone, minus unpaid break; an end at or before the start crosses midnight.
- Alberta overtime takes the greater of daily time over 8 hours and weekly time over 44 hours. Weekly excess is taken from the latest days of the week. Weeks begin the day after the configured period end.
- Pay periods are weekly or biweekly from an anchor date, semimonthly (1–15 and 16–end), or calendar months. The pay date is the period end plus the configured delay.
- CPP and EI year-to-date amounts accumulate from paycheques estimated earlier in the same calendar year, based on recorded shifts only.

**Forecast.** `POST /v1/forecast` projects one currency's cash (cash, chequing and savings) for 7–120 days after the client's local date. It combines:
- posted entries dated in the horizon (basis *confirmed*);
- estimated net paycheques deposited to a cash account (*estimated*);
- obligation due dates (*planned*). Monthly dates clamp to short month ends.

Every input is read as of a wallet version in one repeatable-read transaction. With `compareVersion`, the server recomputes the same anchor and horizon at the earlier version. It returns each event whose amount changed and the mutations in between (up to 50) as causes. The ending change equals the opening change plus the event changes. Clients keep a per-device, per-currency reviewed version: the first forecast becomes the baseline, and "Mark reviewed" advances it.

Known limits: holiday pay, bonuses, tips, benefits, non-Alberta provinces, multiple jobs' combined tax, prior-employer year-to-date amounts and holiday-adjusted pay dates are not modelled. Estimates name their rule version and are not a substitute for an employer's statement.

## Reconciliation and statements

`POST /v1/paycheques/review` lists the paycheques paid from 60 days before to 14 days after the anchor.

- **Statuses:** reconciled, candidates, upcoming, awaiting (three days of grace) or missing.
- **Scoring:** candidate deposits (CAD income, not reversed, within five days of the pay date) are scored from:
  - the amount difference in basis points of the expected net;
  - the date offset;
  - the employer name in the description;
  - the pay account.

  Every point has a stated reason. Pairs are offered for split payments. Only a single deposit within 2% and two days, with a name or account match, rates as strong. Nothing is applied automatically.
- **Decisions:** a `reconciliation` mutation records a match or a rejection.
  - A deposit can pay one paycheque, and a paycheque is matched once.
  - These checks run under the wallet row lock, so they cannot race.
  - Rejected pairings are not suggested again.
  - Matched paycheques leave the forecast, so posted income is not counted twice.

Earning statements are read on the device: PDF text, or on-device OCR for images. Only the extracted text reaches `POST /v1/statements/parse`, which stores nothing.

- **Parsing:** one parser (`statement-text-v2`) serves every client. It returns each field with its source line and a confidence. Numeric day/month dates are accepted only when unambiguous. The review lists recognized deduction lines, their sources and any difference between gross less deductions and net. Conflicting amount or date candidates require manual review.
- **Import:** the user reviews the figures, then a `statement` mutation stores them once per SHA-256 of the text and once per employment and pay date. New statements must reconcile to the cent. A retry of an already accepted mutation uses its original digest before applying this check.
- **Effect:** statement year-to-date figures supersede estimates for later cheques. Each reviewed period is compared line by line with its estimate.

## Scenarios, Multiverse and Decision Lab

The forecast is a loader (`loadForecast`, all inputs at one wallet version) plus a pure projection (`projectForecast`). Scenarios apply hypothetical changes to a copy of the loaded inputs. The changes are:

- one-time purchases and deposits, and recurring costs or income;
- job offers (optionally replacing a job), job endings and raises;
- extra, fewer or patterned shifts;
- financed purchases, amortized monthly in exact arithmetic with the final payment settling the balance;
- bill changes.

They never write to the ledger or the plans.

**Refresh policy.** Saved scenarios are versioned records. A *pinned* scenario evaluates against the wallet as it was at its base version, so its results never drift. A *live* one follows the current wallet.

**Metrics.** Each branch reports ending and lowest cash, shortfall days, runway, scenario debt, net worth (ending cash plus credit card balances less scenario debt), income and outflow. Runway is ending cash divided by the greater of:

- the recent 90-day posted spending rate, or
- the branch's recurring outflows, meaning bills and hypothetical recurring costs and loan payments.

Projections reach 365 days. Pay dates after the latest published CRA edition carry those rules forward, marked `-projected` in the paycheque and in the assumptions.

**Decision Lab** turns a decision into server-side option templates; a financed purchase is compared with paying cash. Each option is evaluated against the same 365-day baseline. It reports the cash difference:

- immediately;
- the day before the next estimated paycheque;
- at 30, 90 and 365 days.

It also reports hypothetical spending in the first 30 days as working time at the baseline's estimated net pay per minute, plus shortfall and runway changes. Options return their scenario changes so a client can save them. Promoting a scenario creates planned records only after the user confirms.

## Sentinel, inbox and Autopilot

Sentinel rules are deterministic functions of the wallet, plans, a 60-day forecast, the forecast as recorded seven days earlier, and the paycheque review. Each finding has:

- a stable fingerprint, a severity and a title (what happened);
- why it matters, the impact and the supporting records;
- a confidence (certain, likely or possible) and its limitations;
- actions.

Possible duplicates are never called fraud.

- **Decisions:** dismissals, snoozes and resolutions are versioned `alert` settings whose IDs derive from the fingerprint, so devices converge. Preferences disable rules or set a low-balance threshold.
- **Targeted reevaluation:** each rule declares the mutation kinds it reads. A per-instance cache keeps the last results per user; at a new revision only rules whose dependencies changed are rerun. A change of anchor date reruns everything.
- **`POST /v1/inbox`:** combines findings, paycheques awaiting a decision, bills due in seven days and recent Autopilot messages, read at one version. Clients add their own queued changes and sync conflicts.

Autopilot rules (`automation` settings) pair a trigger with conditions and actions.

- **Triggers:** a reconciled paycheque, a shift change, a recorded transaction, an upcoming bill, a projected balance below a threshold, or a savings milestone.
- **Actions:** these only create virtual records: envelope allocations, bill reserves, categories, summaries, inbox items and notification requests. Autopilot never creates ledger entries or moves money.
- **Execution:** a dry run previews through the same code path. A real run is written as one server-authored `autopilot` revision, which clients cannot submit. Each (rule, event) pair runs once, and failed runs are retried. Triggers never read Autopilot's own outputs, so rules cannot trigger themselves or each other.

## Replay

`POST /v1/replay` accepts an inclusive `throughDate` (UTC), a `toVersion`, or neither for the latest page. A read-only repeatable-read transaction under the authenticated owner returns up to eight consecutive revisions in ascending order. Date navigation takes the longest contiguous prefix submitted by the end of that day. The timeline spaces revisions equally regardless of elapsed time.

Each frame uses its revision and UTC submission date. Cash and card debt use effective postings through that day. Income and spending are posted totals for the trailing 30 days, including that day. A partial ledger can understate them. The forecast and virtual goals show day 90. Black Box compares adjacent versions at the **same** anchor to isolate the event, even across midnight. The largest impact shortcut ranks absolute day 90 cash changes on the loaded page. Gravity, Pulse and Flight Plan use that frame's inputs. Current Sentinel findings are excluded. The estimates use current engines and versioned payroll rules. No original forecast archive is implied.

The 30-day check freezes expected cash at the selected revision. Only the recorded outcome reads later versions. It requires a closed UTC day, a subsequent CAD cash posting by the cutoff, and excludes both later submissions (even backdated imports) and later effective dates. This is evidence from the recorded ledger and cannot prove completeness. Neither comparison feeds the other calculations.

Web and iOS persist one nonempty page inside the existing owner-scoped wallet cache. Playback and evidence inspection run locally. Seeking other pages needs a connection. Replay creates no ledger, planning, sync or alert records.

## Pulse

`POST /v1/pulse` accepts a civil anchor date. Sentinel pins the authenticated owner's wallet version. A read-only repeatable-read transaction replays up to eight consecutive versions through the same 90-day CAD projection as Flight Plan. The date stays fixed so an earlier point shows the effect of different records at that date. The points have unequal spacing in time. Current alerts and recommendations are separate from the selected historical reading.

`pulse-v1` reports seven independent readings. Thresholds are explicit review rules. Each reading carries its basis, supporting values and state. Missing inputs leave a gap. The clients format amounts and calculate adjacent differences using integer minor units.

- Liquidity uses posted cash, including virtual reserves. Runway reuses Multiverse's whole days of coverage after day 90 at the higher daily cost from posted cash expenses or scheduled bills.
- Income stability measures the CAD range across three consecutive 30-day periods. Spending pressure compares the last 30 days of expenses with income. These windows exclude reversed postings and transfers. The oldest CAD posting establishes history length. It cannot establish import completeness.
- Debt sums amounts owed on individual cards so a positive card balance cannot mask debt elsewhere. Gravity's Credit node separately reports the net position.
- Savings velocity measures new virtual funding to day 30 after opening envelopes. Obligations total scheduled cash bills through day 30 and flag pressure using the projected cash low.

The latest report belongs to the existing per-owner workspace cache on web and encrypted per-server, per-user wallet on iOS. Both require a matching wallet version and display generation time, date and pending sync status. No new records, feed kinds, background sampling or schema changes.

## Black Box

`POST /v1/black-box` reads a bounded range of up to eight consecutive wallet revisions. The authenticated owner and a read-only repeatable-read transaction scope the whole replay. The mutation submission timestamp describes when Barya recorded the change. A journal row's effective date separately determines whether it contributes to opening cash or a future day. Account balances include all posted entries through the selected revision in the account's own currency.

Each adjacent pair uses the same civil date and 90-day CAD horizon as Flight Plan. The waterfall shows differences in estimated ending cash, recalculated with the reported versions. The numbers may differ from those displayed on the original submission date. Opening cash plus dated cash flows determines the ending amount. The account, risk and virtual savings rows describe other consequences and must not be added to that difference. Batched shifts are attributed together at their revision. The recorder compares the wallet baseline and leaves hypothetical assumptions in Multiverse.

The dependency path follows edges from one evaluated Gravity graph, including the prior graph when a dependency disappeared. Links open current tools. Both clients cache the newest recording inside the signed-in wallet and require a matching revision to show it offline. Older pages require connectivity.

## Flight Plan

`POST /v1/flight-plan` is an authenticated, read-only projection for one civil anchor date. It uses the wallet revision reported by Sentinel for the forecast, goal definitions and any Autopilot envelope balances. The response includes the opening CAD balance, 90 daily points, source versions and ordered milestones. Sentinel retains its 60-day review window. A credit milestone uses the confirmed net card balance. No due date or minimum payment is inferred.

Goal projections protect the lowest remaining cash balance within those 90 days, matching Gravity at the same horizon. The separate Goals view protects a full year of bills, which can shift completion dates. A proposed deadline is an estimate. Confirming enqueues one ordinary version-checked goal edit. The existing conflict review handles changes made elsewhere while offline. The roadmap has no write endpoint or table.

## Synchronization

Clients persist a confirmed wallet snapshot and pending queue scoped to the authenticated identity. The initial load reads `GET /v1/wallet`. Foreground refresh requests `GET /v1/wallet/feed?after=<version>`, which returns a contiguous page of at most 100 mutations. Each page contains the new immutable journal entries and the latest balances of affected accounts through that page's revision. Account and entry order stays consistent with the full snapshot. The feed reads existing mutation and journal history in one tenant-scoped, repeatable-read database transaction.

A client verifies a page before saving the updated wallet and revision together. It resumes from the last saved revision after an interruption and ignores a page whose starting revision has already been superseded by another local writer. A server cursor behind the saved revision suspends delivery and preserves both confirmed records and drafts. Retry once the server has recovered. Revision comparisons assume one ledger history. A restore followed by writes that reuse revision numbers needs a separate recovery procedure. For disposable demos, use a fresh browser profile or a new web origin and native API port when starting a fresh database.

Clients send the oldest queued mutation with its saved ID and expected revision. An interrupted response can be retried with the identical request. A conflict pauses the queue for explicit review. Applying a rejected change to the latest wallet uses a new ID and version. Browser tabs coordinate replay using Web Locks where available. The browser service worker caches the public app shell and static assets for offline reopening.

Plan records travel in the same feed. A page reports `planChanges`: the number of non-ledger mutations in its range (plans, reconciliations, statements, scenarios, alert decisions, preferences, automations and Autopilot runs). When that is non-zero, the page carries the complete plan state at its version, which replaces the cached plans. Clients count account and entry mutations plus `planChanges` against the page's revision span, so a page cannot silently drop a revision.

Foreground delivery still uses polling. Supabase Realtime wakeups, paginated historical browsing, and partial mutation acknowledgements remain open. The initial snapshot and successful mutation replies currently contain complete wallet history. Deploy the additive Go endpoint before updating clients.

## Export and deletion

`GET /v1/account/export` returns every stored row of the account in one read-only repeatable-read transaction: one array per table, history included (closed plan rows keep `valid_to`), amounts in integer minor units. Request digests and the owner column are left out. A database test fails when a table in the `barya` schema is missing from the export list.

`POST /v1/account/delete` needs `{"confirm":"delete"}`, a sign-in within the recent window (the clients confirm the password, and the authenticator code when one is set, just before) and assurance level 2 when the account has an authenticator. In order it:

1. ends every session (`/logout?scope=global`), so no other device can write during the erase;
2. calls `barya.erase_wallet()`, which deletes every row of the owner the transaction is scoped to, plan and settings tables first, then the journal, accounts, mutations and wallet state, after locking the wallet row;
3. deletes the Supabase Auth user with the secret key, which also removes its sessions and authenticators.

If the last step fails the wallet is already erased and every session has ended; the API answers `deletion_incomplete`, and signing in again and repeating the request completes it (an already deleted user counts as deleted).

The runtime role still cannot delete anything. `barya.erase_wallet()` is a security-definer function owned by the migration owner, reachable only by the runtime role, and it reads the owner from `barya.user_id`, the same setting row-level security uses, so it cannot reach another account. Because forced row-level security also applies to the owner, each table has an `erasure_scope` policy giving the owner that tenant scope; the catalog test requires it on every table. Erasure is the single exception to append-only history and leaves nothing to replay: an account is gone, not reversed.

Web clients delete the workspace's IndexedDB record and iOS removes the encrypted SQLite file and then its key, discarding queued changes. Recovery grants for the address expire within the hour; rate-limit buckets hold only digests.

## Threat model

- **Compromised or stale clients.** The API verifies Supabase access tokens locally against the project's JWKS (ES256 or RS256 only). It checks issuer, audience, role, expiry and non-anonymous users, and refreshes keys at most every 30 seconds for an unknown key ID. With production session checking enabled, requests require an asymmetric signing key and an active, user-bound session row. The legacy Auth user lookup is available only when session checking is disabled. Go attaches that verified UUID in a transaction-local PostgreSQL scope. Forced RLS, a dedicated runtime role, composite ownership constraints, idempotency and version checks defend data access and writes. Network timeouts, body caps, strict JSON decoding, and a bounded input domain limit exposure. There is no paid or external AI path.
- **Authentication abuse and shared limits.**
  - Sign-in and refresh pass through the API so web refresh tokens stay in HttpOnly cookies.
  - Supabase limits token grants per client IP. With `SUPABASE_SECRET_KEY` set, the API sends each grant with the end user's address in `Sb-Forwarded-For`, as Supabase's server-side guidance requires. The only other use of that key is deleting the signed-in person's own Auth user (see Export and deletion).
  - The address comes from a header the web proxy signs with `BARYA_PROXY_SECRET` (HMAC, valid for 60 seconds), or from `BARYA_TRUSTED_PROXY_HOPS` entries of `X-Forwarded-For` appended by a trusted load balancer, or else from the TCP peer. A client's own `X-Forwarded-For` is never trusted.
  - PostgreSQL token buckets admit 10 sign-ins per address, 5 per email/address pair, 30 per email and 30 refreshes per address per five minutes across instances. Token grants pause when PostgreSQL is unavailable.
- **Web session abuse.** The Next.js API uses HttpOnly cookies, secure cookies on HTTPS, same-origin write checks and an owner guard. Financial API responses are marked no-store, and the page uses a nonce-based script CSP. Browser ledger data and pending drafts live in that user's browser profile in IndexedDB. Browser profile access, malicious same-origin code, quota eviction, and clearing site data can compromise that cache or remove pending drafts. Sign-out hides the workspace and attempts to revoke the current server session; it warns when revocation cannot be confirmed. A completed proxy response clears session cookies even if the provider is unavailable. Offline sign-out preserves drafts but leaves HttpOnly cookies in place and server revocation unconfirmed. It does not erase browser database records or revoke other devices.
- **Native device access.** iOS stores sessions in device-only Keychain items. An AES-GCM encrypted, backup-excluded SQLite cache holds snapshots and queued changes. With Face ID on, the session moves to a keychain item bound to the current biometric enrollment (`biometryCurrentSet`, passcode required, this device only); Barya reads it only with a context that passed LocalAuthentication, and a changed enrollment requires the password and authenticator code again. The cache key stays device-bound, so a changed enrollment cannot destroy queued changes. A window above every sheet hides the wallet in the app switcher and holds the lock screen. Physical-device security, revocation, and background behavior need further verification.
- **Operational access.** Keep the runtime role separate from the migration role. Use TLS for hosted Go, Supabase and Postgres connections. Keep demo authentication restricted to local synthetic environments. The API uses Supabase's publishable API key, with no service-role key in either client. Rotation and revocation workflows, shared-device browser protection, storage policies and an external audit remain open.

## Hosting preparation

- **Supabase.** Use an isolated staging project to apply and verify the migration first. [Role provisioning](../supabase/README.md) describes the database login needed by the API. Verify Auth and use a dedicated TLS runtime connection string. Keep the `barya` schema absent from Data API exposed schemas.
- **Render.** The Blueprint builds the Go API from its Dockerfile. Set `DATABASE_URL`, `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` through Render, plus `SUPABASE_SECRET_KEY` and `BARYA_PROXY_SECRET` (shared with Vercel) for per-client auth limits. Enable IP address forwarding (`security_sb_forwarded_for_enabled`) in the Supabase project. Configure trusted hops and dedicated proxy CIDRs together only after verifying Render ingress; the configuration has manual deployment enabled and a health endpoint. Free-tier cold starts affect latency tests.
- **Vercel.** Set the project root to `apps/web`, enable source files outside that directory, and configure server-only `BARYA_API_URL` and `BARYA_PROXY_SECRET`. Set `BARYA_SITE_URL` to the public app URL if a different canonical domain is used. Enable no demo variables in hosted environments.
- **iOS.** Configure the HTTPS API URL, signing team and bundle identifier for device installation. See the [native guide](../apps/ios/README.md). Store submission and TestFlight distribution need separate authorization.
