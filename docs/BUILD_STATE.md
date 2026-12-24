# Barya build state

## Data export and account deletion (2026-12-23)

Accounts can now take their data with them and delete themselves, on web and iOS, as App Store guideline 5.1.1(v) requires of an app with sign-up. Additive API (`GET /v1/account/export`, `POST /v1/account/delete`) and one new migration (`20261223000000_account_erasure.sql`); [ARCHITECTURE.md](ARCHITECTURE.md#export-and-deletion) has the design.

- **Export.** Security > Your data downloads a JSON file (web) or saves one through the Files exporter (iOS): every stored row of the account read at one wallet version, one array per table, history included, amounts in minor units. A database test fails when a table is missing from the export.
- **Deletion.** Security > Delete account asks for the password, and the authenticator code when one is set, then the API ends every session, erases the wallet through `barya.erase_wallet()` and deletes the Supabase Auth user with the secret key. If that last step fails the API says `deletion_incomplete`; signing in again and repeating finishes it. Web removes the workspace's IndexedDB record; iOS signs out and removes the encrypted SQLite file and then its key, so queued changes go too.
- **Append-only still holds for the runtime role.** It has no DELETE privilege. Erasure is a security-definer function scoped by `barya.user_id`, the setting row-level security uses, and every table carries an owner `erasure_scope` policy because forced RLS binds the owner too. The catalog test checks both.
- **Deploy order:** apply the migration, then the API (its readiness check now requires `barya.erase_wallet()`), then web, then the iOS build. Hosted deletion needs `SUPABASE_SECRET_KEY` on the API, which staging already has; without it deletion answers `deletion_unavailable`.
- `scripts/smoke-staging.mjs --delete-accounts` ends a smoke run by deleting both disposable accounts, one directly with its code and one through the web proxy.

| Check | Result |
| --- | --- |
| Go deletion order with stubbed Auth: no secret key, missing or wrong confirmation and a stale sign-in touch nothing; sessions end, then the erase, then the Auth user; an already deleted user completes; an Auth failure reports `deletion_incomplete`; a failed erase never deletes the user | Passed |
| Go and Postgres (`TestExportAndEraseWithPostgres`): two filled wallets, export of every table in schema order with history and no owner or digest columns, an unscoped erase refused (42501), erasure leaves no row of the owner in any table, the other wallet byte-identical, a repeat erase and a fresh wallet afterwards | Passed |
| `supabase/tests/catalog_policies.sql`: owner erasure policy on every table, execute grants and security definer | Passed |
| Hosted rehearsal (`scripts/rehearse-staging.sh`, migrations applied as `postgres` on local Supabase, session check on): an account with two-step verification refuses deletion from a session without the code, deletes from one with it, both sessions answer 401, the password no longer signs in, no rows remain | Passed, with the hosted-mode and two-step tests |
| Playwright `auth.spec.ts` against local Supabase and Mailpit: the new test (download, wrong password, deletion, refused sign-in) on a fresh build | Passed; the three existing auth tests passed in the same session |
| iOS UI `testAccountExportAndDeletion` against local Supabase: sign-in with the code, the Files exporter opens, deletion with password and code, refused sign-in | Passed |
| iOS unit tests, including erasing one offline wallet leaves another intact | 81 passed |

## Precision audit (2026-12-19)

An audit of `3ba482e`, with staging serving `2d82845`. One defect was fixed (`b1cbf6c`); CI `Verify` passed on it.

- **Tap targets.** The Work "Edit employment" button kept its 44-point frame outside a borderless button, which hit-tests only its label, so only the pencil glyph responded. The frame and a circular content shape now sit inside the label. The iOS audit's small-hit-area findings went from 1 to 0, and `testWorkShiftsEstimatePaychequesAndFutureBills` passes.
- **Audit variance.**
  - Two design tours of the same build on fresh installs (iPhone 18 Pro, light, default text size) reported 72 and 76 contrast findings, and 20 and 34 clipped.
  - On Today alone, one run flagged none and the other flagged 14, nearly every label at once. The audit sometimes runs while the entrance transition is still settling.
  - A tour on an install that earlier UI tests had used reached 97 and 52.
  - Compare audits only between fresh installs, and expect differences of about 15 in clipped text. No regression was found.
- **Hosted staging (`2d82845`):**
  - `scripts/check-staging.sh`: 13 of 13 checks pass.
  - `scripts/smoke-staging.mjs` with two disposable accounts: all checks pass. ES256 sign-in, two-way sync between the web proxy and the direct API, tenant isolation (404), two-step enforcement on both paths, and sign-out plus sign-out everywhere.
  - A reset request returned 202 and stored one live single-use grant that expires after an hour. Supabase sent no email, because there is no custom SMTP.
- **Web idle** (local production build, Chromium at 1440 × 900):
  - Landing: 651 ms of main-thread work in 30 s, with no requests.
  - Sign-in: 57 ms.
  - Today and Future, once the bounded entrance motion has finished: 17–18 ms per 30 s, heap about 8 MB.
  - The wallet feed is polled every 4 s by design: 8 requests per 30 s, with no re-render when nothing changed.
- **iOS idle** (simulator, optimized build): sign-in 8.7% CPU and 56 MB; Today at rest 7.8% CPU and 53 MB.
- **Not verified or not done:**
  - Install on the owner's iPhone 15 Pro Max: the build is signed, but the phone was locked.
  - Physical Face ID, and hosted reset emails.
  - Deleting the two disposable staging accounts: the SQL tool's confirmation expired three times. The guarded statement is in the owner's local `.barya-local/staging/delete-smoke-20261217.sql`.

## Project Precision (2026-12-16)

- **Recovery authorization.** A reset Barya requests (`POST /v1/account/recover`) issues a 32-byte single-use grant and passes it to Supabase in `redirect_to`, so the default reset link returns to `/auth/confirm?grant=…`. The API keeps only SHA-256 digests of the grant and the normalised address in `barya_ops.recovery_grants` (one hour), and accepts a default-link session as a reset only by spending a grant for the session's own address; spending one spends every grant for that address. This replaces the `recovery_sent_at` timestamp match. Branded `token_hash` links are unchanged, since Supabase spends those itself. `BARYA_WEB_URL` names the web origin; without it no grant is issued and default reset links are refused.
- **Landing page on iPhone Safari** (iPhone 15 Pro Max, iOS 26.6.1, opened through `devicectl`). Safari draws the page under its floating toolbar, so a `100svh` chapter left a strip of the next chapter beneath it. Chapters now fill `100lvh` plus the bottom safe area and pad their content by `100lvh − 100svh`, which is zero wherever the two match. Ignition instruments are 44 pt tall with press feedback, and the navigation turns to a light material on the ivory chapter. The phone-width currency picker stays at 16 px so Safari does not zoom into it.
- **Accessibility, measured per finding.** Each contrast finding from the design tour was cropped from its screenshot and measured (most common colour as background, 98th-percentile contrast as text). Most flags were frames over blank canvas, chart fill or the floating tab bar. The real failures were the Today date on forest (4.41:1), the Inbox label (4.31:1), Replay's citron buttons (4.34:1), system-grey list footers, Autopilot and Decision Lab headers and empty-state text (about 3.3:1), and the copper pay-period labels (3.85–4.29:1). Fixes: light-mode `instrument` #56606A and `focus` #4A6400; footers and the two headers in the primary or muted colour; enamel labels in the enamel tone. In the final tour no measured text falls below 4.5:1.
- **Accessibility text sizes.** The Inbox card drops its icon and count (the summary states the count), Replay stacks its date and buttons, Pulse tiles widen to 300 pt without the sparkline and its header stacks, and the Gravity pickers stack.
- **Not reproduced.** "Dynamic Type partially unsupported" flags standard text styles that scale at the largest size; the clipped status lines carry longer spoken labels than their visible text; the Black Box and Forecast chart axes are covered by per-bar labels and the chart descriptor; Work's small hit area names no element, and its controls are 44–48 pt.

| Check | Result |
| --- | --- |
| `npm run check && npm test && npm run build` | Passed |
| `supabase/tests/local-postgres.sh` (migrations, catalog and RLS tests including recovery grants, Go race tests, grants shared across instances) | Passed |
| Go account lifecycle against local Supabase Auth: magic, signup and invite sessions without a grant refused; another address's grant refused; the reset's own grant spent once; replay and spent-grant sessions refused | Passed |
| Playwright `auth.spec.ts` against local Supabase (default link without a grant, unissued grant, branded reset with the authenticator code) | 3 passed |
| Browser e2e (`scripts/with-local-wallet.sh npm run test:e2e`) | 32 passed, 5 skipped |
| iOS unit and UI tests (simulator) | 95 passed, 13 skipped (paired, hosted and opt-in) |
| iOS Face ID lock and unlock, two-step sign-in, email links, account creation (local Supabase) | 4 passed |
| Landing accessibility (axe, keyboard, slider, reduced motion) in Chromium and WebKit | Clean |
| iOS design tour at default and largest text sizes | Passed; layouts verified by screenshot |
| iPhone 15 Pro Max cold launch (Instruments App Launch) | Previous build 250 ms process start to first frame; this build 279 ms on its first launch after install, all of the difference in system framework initialisation (83 ms against 45 ms). UIKit start to first frame: 142 ms and 145 ms |
| Landing, WebKit at 430×932 (local production build) | First contentful paint 226 ms, largest 439 ms, 87 KB, 19 requests, no long tasks |

Staging release: migration `recovery_grants` applied to the staging project (stored text matches the file by MD5; `barya_api` may execute both functions, `anon` and `authenticated` may not, and the runtime role cannot read the table), `BARYA_WEB_URL` set on Render, API `2d82845` live with `/readyz` 200, web deployed to `barya-staging.vercel.app` with the new landing CSS served, hosted checks (used and rejected reset links show "This link has expired"; `/`, `/workspace`, `/auth/confirm` 200), and the build installed on the iPhone.

Not verified: hosted reset emails (no custom SMTP), physical Face ID (needs the owner's face), and on-device scrolling hitches and battery (the UI test runner cannot be signed for the phone, and the phone was in use).

## Project Clarity, phase 3 (2026-12-15)

- **Recovery sessions.** Every Supabase email link signs in with method `otp`, so the sign-in method alone cannot tell a reset link from a magic, signup or invite link. A session presented as recovery must now also come from a link Supabase sent as a recovery: the user's `recovery_sent_at` (shared by recovery and magic links, never set by signup or invite links) is at most one second after the link sign-in, and both fall within ten minutes. Replayed links, signup and invite sessions and sessions older than the reset are refused.
- **Landing page.** Seven full-screen chapters (Barya, Work, Today, Future, Decisions, Ignition, Begin) on native scrolling with CSS scroll snap: mandatory for fine pointers, proximity on touch, none below 600px of height, and chapters grow when their content needs it. Every chapter uses Barya's own components and a synthetic sample: the shift-to-paycheque demo, an iPhone Home drawn with the product's figures, the 91-day trajectory, a purchase slider that re-runs the 60-day forecast without touching a ledger, and the eleven Ignition instruments around the forecast. Motion is CSS: the hero enters once, later chapters rise on a scroll-driven view timeline where supported, and the light behind each chapter drifts. Reduce Motion keeps every chapter still and complete. Obsidian, forest, jade and ivory carry the page; citron marks only the calls to action and the active state. A chapter index (desktop) and the keyboard reach every chapter.
- **Web workspace.** The top bar shows sync state as a dot when connected and up to date (the label stays for screen readers and appears for every other state), the currency picker loses its caption, Today's briefing drops its instrument label, and Cost in time on Work folds into a disclosure.
- **iOS.** Grouped list headers use increased prominence so they draw in the primary text colour, and the Future mode switch draws unselected modes in `muted` instead of the tint.

| Check | Result |
| --- | --- |
| Supabase email-link probe (local Auth) | Magic, recovery, signup and invite links all sign in with `otp`; only recovery and magic links set `recovery_sent_at`, and a new magic link replaces an outstanding recovery token |
| Go unit tests, including the recovery-session table (recent recovery or magic link, same-second verification, signup, invite, password session, stale link, stale send, later request) | 74 passed |
| Go account lifecycle against local Supabase Auth: magic-link session accepted as recovery; signup and invite sessions refused; recovery reset; replayed link refused; reused reset token refused; a session opened before the reset refused | Passed |
| Playwright `auth.spec.ts` against local Supabase Auth and Mailpit | 3 passed |
| `npm run check && npm test && npm run build` | Passed; 36 web unit tests |
| `supabase/tests/local-postgres.sh` (migrations, RLS, Go race and integration) | Passed |
| Web end-to-end (`scripts/with-local-wallet.sh npm run test:e2e`) | 32 passed, 5 skipped (Supabase Auth, run above, or the tour) |
| Landing in Chromium and WebKit at 1440×900 and 390×844 | No console errors or horizontal overflow; axe clean; the purchase slider works from the keyboard; Reduce Motion removes the scroll-driven motion. At 1280×720, 1366×768, 1440×800, 1440×900, 1024×768 and 1920×1080 every chapter is exactly one screen; tablets and phones grow taller chapters where needed |
| Web design tour with axe, 12 views | No violations |
| Full iOS suite on an iPhone 18 Pro simulator | 80 unit tests passed; 27 UI tests, 15 passed and 12 skipped (Supabase, paired browser or hosted staging), 0 failed |
| iOS design tour at the default and the largest accessibility text size | Both pass. Default size: 74 contrast, 81 partial Dynamic Type, 27 clipped. Largest size: 22 contrast, 4 clipped, 0 Dynamic Type. The clipped items at the largest size are captions whose spoken label is longer than the visible text, and the remaining contrast flags sit over gradients and translucent layers, in text colours that measure above 4.5:1 against the canvas |
| CI (`Verify`: wallet and ios) on `75c5cbd` | Passed |
| Staging: API on Render first, then web on Vercel (`barya-staging`), not production | Deployed. An expired default link and a recovery fragment with a refused session both land on `/auth/confirm` with "This link has expired"; `/`, `/workspace`, `/auth/confirm` and `/readyz` answer 200; the landing page renders seven chapters with working controls and no console errors in Chromium and WebKit |
| Physical iPhone 15 Pro Max | Installed against staging |
| Hosted email click-through | Not verified: staging still has no custom SMTP and no email was sent |

## Project Clarity, phase 2 (2026-12-15)

- **Password recovery with Supabase's default links.** Without custom SMTP, Supabase sends its own links: it verifies them itself and returns to the Site URL with the session in the address fragment. The home page now passes that fragment to `/auth/confirm`, which clears it from the address bar and sends the refresh token to `POST /v1/account/verify` (additive: `refreshToken` beside `tokenHash`, exactly one). The API exchanges the token at once, which rotates it. For a reset it accepts only a session an email link signed in within the last 10 minutes; Supabase records every link sign-in as `otp`, so this is the same proof of inbox control a recovery gives, and a password session is refused as an expired link. The reset then takes the existing path: a 15-minute reset cookie, the authenticator code when two-step verification is on, then sign-out everywhere. A used or expired link shows "This link has expired". Barya's branded `token_hash` links are unchanged. On iOS, default links finish in the browser; the reset revokes the app's session, which then asks for the new password. Password length (15 on staging) and two-step rules are unchanged.
- **Ignition (iOS).** Replay, Black Box and Flight Plan drop their large titles, since the mode chip already names the screen. Replay, Flight Plan, Gravity and Goals move ledger versions and UTC notes into accessibility labels and show plain dates and short times. Captions across Ignition use the interface typeface instead of monospace.
- **Web.** Today's hero folds horizon, basis, review state and source into "How this is calculated", and shows the change since the last review on its own line only when there is one. Labels, legends and basis tags use the interface typeface, and tags lose their frames; tables, codes and keys keep monospace. Flight Plan, Gravity, Pulse and Replay drop version stamps (Flight Plan keeps it as a tooltip) and show short times. iOS shows the same facts in the same places.
- **Tab bar (iOS 26 and later).** It minimises while content scrolls down and returns on the way up, as in Apple's own apps; tapping it or scrolling up restores it. UI tests open tabs through a helper that restores it first.

| Check | Result |
| --- | --- |
| Go unit tests for the link rules (exactly one credential, email-link sign-in time) | Passed |
| Go account lifecycle against local Supabase Auth, default links included: recovery link to session, reset, old password refused, used link reported as `otp_expired`, a password session refused as a recovery | Passed |
| Playwright `auth.spec.ts` against local Supabase Auth and Mailpit: branded confirmation and reset, then a default reset link arriving on `/` with two-step verification on: new password with authenticator code, used link shows expired, sign-in with the new password and code | 3 passed |
| `npm run check && npm test && npm run build` | Passed; 36 web unit tests |
| `supabase/tests/local-postgres.sh` (migrations, RLS, Go race and integration) | Passed |
| Web end-to-end (`scripts/with-local-wallet.sh npm run test:e2e`) | 32 passed, 5 skipped (they need Supabase Auth and ran above, or the tour) |
| Full iOS suite on an iPhone 18 Pro simulator, tab bar minimising | 80 unit tests passed; 27 UI tests, 15 passed and 12 skipped that need Supabase, a paired browser or hosted staging; the design tour passed |
| Web design tour with axe on 12 views, light and dark, desktop and mobile | No violations |
| iOS accessibility audit over the tour | 222 items: 79 contrast, 91 partial Dynamic Type. Text in Barya's `muted` colour (about 7:1 on the canvas) is still flagged over translucent layers, so those flags look like sampling artefacts. Form section headers use the system secondary grey. Giving them `muted` through the list style also recoloured destructive buttons, so it was reverted; they remain as before |
| CI (`Verify`: wallet and ios) on `ac28f39` | Passed |
| Staging: API on Render first, then web on Vercel (`barya-staging`), not production | Deployed. On https://barya-staging.vercel.app an expired default link and a recovery fragment with a refused session both move from `/` to `/auth/confirm`, clear the fragment and show "This link has expired"; `/`, `/workspace`, `/auth/confirm` and the API's `/readyz` answer 200 |
| Physical iPhone 15 Pro Max | Installed against staging |
| Hosted email click-through | Not verified: staging has no custom SMTP and no email was sent. The local runs use the same Supabase verify endpoint and default link format |

## Project Clarity (2026-12-14)

The iOS app shows less by default and keeps everything one tap away. No API, web or SQL change.

- **Home** answers four things in order: available before payday (one figure and its payday), what is coming up, where cash is heading, the next three events, and one action. Basis, low point, confirmed cash, review change, ledger and calculation versions moved to a Forecast details sheet behind the info button; confirmed cash appears on the hero only when it differs from the headline. Recent entries and Cost in time left Home; Money and Work keep them.
- **Shared.** Section headings lose the glowing accent and rule; basis and unit tags lose their outline; the Future chart loses its starfield; a synced wallet shows only a cloud icon (other states keep their words).
- **Money** drops the "Wallet position" heading and helper footers. **Work** puts Cost in time in a disclosure and shortens footers. **Future** shows the currency picker only for multi-currency wallets, moves versions into a Calculation disclosure, and drops the duplicate Today row. **Inbox** replaces the enamel banner with a headline and folds the method note into "About these findings". **Pulse** drops its duplicate title and version stamp and folds formula and thresholds into "How it’s measured".
- **Settings** is a compact account row, then Privacy (Security, hide amounts, collapsed Lock Screen preview), Sync, and Sign out last.
- Home went from about 31 default elements to 18; Settings now fits on one screen. Before and after captures of all 17 tour screens are kept outside Git.

| Check | Result |
| --- | --- |
| Full iOS suite on an iPhone 18 Pro simulator with the design tour | 80 unit tests passed; two UI tests that expected the old layout (Cost in time on Home, Pulse's formula always shown) were updated to open the new disclosures and pass; the Lock Screen privacy test passes with the collapsed preview |
| Accessibility audit over the tour | 218 issues before, 198 after. Most remaining differences are moved or renamed text on the same backgrounds; the two new disclosure labels that inherited a low-contrast tint now use the text colour. Muted captions over the ambient canvas still fail contrast in places, as before |

## Face ID and app privacy (2026-12-14)

Merged `integration/liftoff` (`5240800`) into `feat/barya-foundation` without rewriting either branch; both now carry the iPhone connection fix and the Liftoff verification. No API, web or SQL change, so nothing was redeployed.

- **Face ID.** After a sign-in completes, including its authenticator code, Barya offers Face ID once; Settings > Security > Face ID turns it on or off, with auto-lock immediately or after 1, 5 or 15 minutes. Turning it on moves the session into a keychain item bound to this device's current enrollment (`biometryCurrentSet`, passcode required, this device only). A cold launch reads the session only after LocalAuthentication succeeds. A changed enrollment makes the item unreadable, so Barya asks for the password, and the code when two-step verification is on. Barya never falls back to the device passcode. Server authorization is unchanged: an unlocked session still syncs, refreshes and expires as before, and a revoked one shows "Sign in to sync".
- **Privacy.** A window above every sheet shows the Orbit in the app switcher and holds the lock screen, so neither a sheet nor a preview shows amounts. The encrypted wallet cache stays on its device-bound key, so a Face ID change cannot destroy queued changes; "Sign in with password" clears the wallet from memory and keeps them for the same account.
- **Lock screen.** The Orbital field and rings, a breathing glow behind the Face ID mark, a fade on unlock and success or error haptics. Face ID is offered as soon as Barya is in front; choosing the password closes a pending prompt.
- **Server status.** A signed-in wallet shows "Waking the server" when the server times out, refuses the connection or answers 502–504, and "Offline" only when the device has no network.
- The previous UI-only device lock, which allowed the passcode, is replaced. Turn Face ID on again after updating.

| Check | Result |
| --- | --- |
| Full iOS suite on an iPhone 18 Pro simulator: 80 unit tests, including auto-lock timing and waking versus offline, and 15 UI tests | Passed; 12 UI tests that need Supabase, a paired browser or hosted staging skipped and run below |
| Simulated Face ID on a local Supabase stack: offer after the code step, lock on return, cold launch, cancelled prompt, password route back to the code step | Passed |
| Two-step sign-in and Security; sign-up, confirmation and sign-in | Passed |
| Physical iPhone 15 Pro Max | Installed. Face ID itself needs the owner: the phone was locked, so the build could not be opened remotely |

Hosted authentication (staging, set in the dashboard): Site URL `https://barya-staging.vercel.app`, one redirect URL (`/auth/confirm`), no `localhost` entries, email confirmation and secure password change on, minimum password length 15. Branded templates need custom SMTP, which staging does not have, so Supabase sends its default links: confirmation verifies the address and returns to the staging home page; a recovery link returns there too, and at that time Barya only completed resets from `/auth/confirm?token_hash=…` (fixed in phase 2 above). Neither email was sent during this check. Face ID was confirmed by the owner on the iPhone 15 Pro Max.

## iPhone connection to staging (2026-12-13)

"Could not connect to the server" on a physical iPhone had two causes:

- **A local address in the build.** `with-device-wallet.sh` left its settings behind, so a later build pointed at a Mac server that had stopped. The script now puts back the settings it replaced. A build phase (`scripts/check-ios-server.sh`) stops an iPhone build whose address is neither HTTPS nor a local server that answers.
- **A timeout shorter than a cold start.** Sign-in gave up after 12 seconds and Render needs about 13 to wake. The sign-in screen now checks `/healthz` as it opens, up to six times with growing pauses, and shows "Waking the server" after two seconds.

Emails, passwords, codes and one-time links are sent once, only after that check passes, and are never repeated. Offline, not secure, too slow, unreachable, wrong password and too many attempts each have their own message. Network diagnostics log the endpoint path, status or error code, and duration only. TLS, App Transport Security and the API are unchanged.

| Check | Result |
| --- | --- |
| iPhone 18 Pro simulator, fresh install | 78 unit tests and 15 UI tests passed; 11 UI tests that need a paired browser, Supabase or hosted staging skipped |
| Sign-up, confirmation, wrong password, sign-in, authenticator code and Security on a local Supabase stack | Passed |
| Waking and unreachable states against a server that answers after 14 seconds | Checked in light and dark |
| Physical iPhone 15 Pro Max against hosted staging | Health check, sign-up, sign-in and six synced changes succeeded. The password was sent once |

Open on hosted staging: the confirmation email still uses Supabase's default template and a `localhost` Site URL. The address is confirmed, but the link then opens a dead page, and password reset cannot finish. Complete the Authentication steps in [STAGING.md](STAGING.md). Two-step verification, a real cold start and browser sync have not been tried on the physical iPhone. A signed-in app shows "Offline" until a sleeping server answers, then syncs by itself.

## Liftoff verification (2026-12-13)

The staging release already includes the Liftoff integration through `6c88c64`. Fast-forwarded `integration/liftoff` through the release checkpoint `0739e99`. Application, API, package and migration sources match live `ceb4fd0`.

- Paired sync passed for wallet, savings goals, scenarios, decisions, Inbox, Autopilot and promotion. The browser received the native account via the feed without reloading or taking another snapshot. The goals check read a web edit in the simulator and a simulator-created goal in the browser.
- Local Supabase passed native account confirmation, email links and two-step security. Chromium and WebKit verified that reloading a pending challenge preserves the code step and the wallet stays protected. The final focused WebKit run passed 12 tests. The opt-in shared goal case ran separately in the paired suite.
- The Lock Screen privacy UI test now uses short drags toward the privacy label. A full swipe could unload the running session card before its assertions. The simulator verified the hidden amounts, end-session control and persisted setting after relaunch.
- Idle check on local production builds of `b944c8f` and `ceb4fd0`, Chromium 1280 × 640, normal motion. Confirmed the shift demo advanced onscreen, then scrolled it entirely out of view and counted changes to the shift chart label for 10.5 seconds. Across three paired trials it changed four times per trial before and zero after. Median page main-thread task time fell from 478 ms to 338 ms (385/478/496 vs 306/338/389). This includes other page work under variable load and does not measure device battery use.


## Staging release (2026-12-13)

`release/staging-candidate` carries Goals, Gravity, Flight Plan, Black Box, Pulse and Replay with the Liftoff navigation. It adds no SQL or dependency. The eight migrations recorded on staging match the repository files by MD5.

Fixed while preparing the release:

- **Chart gestures on iPhone:** a swipe that started on the Future chart did not scroll the page. Charts now use the system selection gesture. A swipe scrolls, a tap selects a day, and hold and slide scrubs. The Chronos UI test covers all three.
- **Xcode 26 build:** Replay's evidence text uses interpolation, because the older compiler could not type-check the long concatenations.
- **Paired sync runner:** a sync run straight after the full UI suite stopped with "The test runner hung before establishing connection". The work-session test leaves its finished Live Activity on the Lock Screen for the intended 30 minutes. Installing the next build dismissed it, and iOS relaunched Barya in the background 11 ms after Xcode requested the test host. Xcode then waited on a process without the tests. The app itself was idle and healthy. The runner now uninstalls Barya before testing.

Verified on iOS 27.2 simulators (iPhone 18 Pro). On a fresh install the full suite passed: 76 unit tests and 15 UI tests, with 11 UI tests that need a paired browser, Supabase or hosted staging skipped. Paired browser sync passed for scenarios, decisions, inbox, autopilot and promotion. Scenarios and decisions also passed directly after the work-session tests, the sequence that had stopped. CI ran the web unit, build, Chromium, migration, RLS and Go race checks, and the iOS unit tests on Xcode 26. See the [staging record](STAGING.md) for hosted evidence.

The UI suite needs a fresh install. The seeded statement and the calendar link persist by design, so a second full run on the same install fails the Calendar and Statement tests.

## Liftoff integration (2026-12-12)

Merged Replay through `d5411bc` and the editorial web and native layouts through `8d77db3` on `integration/liftoff`. Hosted fixes through `bd7c5ef` are ancestors. Future keeps Forecast, Goals and Pulse visible at entry. All tools groups the ten destinations by task and preserves deep links. Forecast links to milestones, dependencies and change explanations. Black Box links to Replay. Reconstructed estimates use today's engines on then-known records.

The web session store distinguishes a pending authenticator challenge from signed-out and active sessions. Reload rechecks the API, and a challenge has no offline wallet owner. Dialog focus returns on Escape. Cache reuse is keyed by owner, revision and calculation inputs. Only immutable build assets bypass repeat shell downloads. Both clients suspend decorative motion, with an eight-second limit for native ambient timelines.

On the seeded local wallet, Chromium at 1280 × 900 visited Flight Plan, Gravity, Pulse and Replay three times without a revision change. The four calculation endpoints received 10 requests before and 4 after. Main-thread task time was 653 ms and 598 ms in single runs under variable load. The normal active iOS polling interval is four seconds, retaining two seconds for active work and queued writes.

Verified the eight migration texts against staging. No new SQL or dependency. Local RLS, Go race, Supabase auth and MFA, 36 web unit tests, 32 Chromium workflows, focused WebKit and 76 Swift tests passed. See the staging release above for later evidence.

## Replay (2026-12-12, local)

Future → Replay (`/workspace#replay`, `barya://future/replay`) plays eight revisions at a time with a scrubber, step controls, 0.5×–4× speeds and UTC date navigation. Inspect posted CAD cash, trailing income and spending, card debt and day 90 goal and cash estimates. Jump to the largest absolute forecast impact on the page. Historical Black Box explanations, Gravity dependencies, Pulse readings and Flight Plan milestones use the selected version. The last nonempty page is available offline.

The [replay model](ARCHITECTURE.md#replay) reconstructs estimates with current engines. It cannot recover the exact forecast originally displayed or historical Sentinel alerts. The day 30 comparison needs observed activity by a closed cutoff. A missing import can make recorded cash incomplete.

Verified locally with synthetic wallets. Isolated PostgreSQL migrations, RLS and focused Go race tests passed, including tenant separation, reversal history, backdated imports, invalid dates and unchanged wallet versions. A separate three-revision UTC fixture held the estimate at CAD 1,234.56, counted a CAD 9.01 expense one second before the cutoff and excluded a CAD 555.55 backfill at midnight. Web checks, 36 unit tests and production build passed. Chromium covered Replay, Pulse and Black Box. Chromium and WebKit covered responsive captures, axe, keyboard, precise timing, pause, date seek and reduced-motion offline playback after a page change. The iPhone 18 Pro simulator passed 76 unit tests and Replay UI selection, play/pause, channel switching, paging and ledger invariance. Native offline evidence covers encrypted cache persistence and user/server isolation. Airplane mode, physical haptics and live VoiceOver remain device checks.

Deploy the additive API before clients. No new database migration or dependency. No hosted changes.

## Pulse (2026-12-12, local)

Future → Pulse (`/workspace#pulse`, `barya://future/pulse`) tracks liquidity, cash runway, income stability, spending pressure, card debt, savings velocity and upcoming cash bills. Scrub the latest eight revisions at one anchor date or jump to the last change. Inspect formulas and thresholds, open the selected Black Box revision, trace the related Gravity node and review current Sentinel alerts and Flight Plan actions. Pending edits enter readings after sync.

Local checks passed with synthetic wallets. Isolated PostgreSQL migrations, RLS and focused Go race tests covered threshold edges, day boundaries, reversals, card credits, transfers, virtual savings and separate tenants. Web checks, 36 unit tests and production build passed. Chromium covered Pulse, Black Box and Flight Plan. WebKit covered Pulse. Pulse browser checks included keyboard navigation, axe, responsive captures, reduced motion and offline reload. The iPhone 18 Pro simulator passed 76 unit tests and Pulse UI replay of an exact $81.43 cash change without advancing the wallet. All 24 wallet tests passed again after adding Pulse to the encrypted cache isolation check across users and servers. Haptic feel and live VoiceOver remain device checks.

Deploy the additive API before clients. No new migration or dependency. No hosted changes.

## Native finish (2026-12-12)

Codex's `feat/black-box` (including Flight Plan) is merged in, and the remaining native gaps are closed (see [ORBITAL.md](ORBITAL.md#iphone)).
- **Screens:**
  - Settings opens on an enamel account card, with tinted icon tiles that scale with Dynamic Type.
  - Inbox leads with an enamel Sentinel summary.
  - Every sheet shares `orbitalSheet()`.
  - The transaction form sits on the workspace light, adds a Done key to the decimal pad, and gives a warning haptic when an amount turns invalid.
- **Accessibility:**
  - On enamel, instrument labels and unit tags use a light sage (`onEnamel`).
  - The hero satellite fades out behind text, and the horizon is softer.
  - Light-mode ambient is lighter.
  - The Money readout wraps instead of clipping.
  - Audit totals against the start of the native work (iPhone 18 Pro): contrast failures in light 43 → 40 and in dark 49 → 37; "Dynamic Type unsupported" 2 → 0; clipped text steady at 6. The 18 small-hit-area findings are unchanged.
- **Performance** (simulator, optimized build with the development configuration): the sign-in orbit used 4.9% CPU and 54 MB, and Today at rest 12.3% CPU and 61 MB. The 8-second trace recorded no hangs or hang risks.
  - The mesh drift now runs at 15 fps and the satellite and orbit at 24 fps. Today's CPU change was within simulator noise.
  - Time Profiler sampling is unavailable for simulator processes, so this records CPU, footprint and hang detection only.
- **Verified:**
  - Swift unit tests
  - design tours passing in light, dark and accessibility-extra-large on the iPhone 18 Pro, and in light on the iPhone 17e
  - native Supabase journeys against local Supabase Auth: account creation and confirmation, two-step sign-in and Security, and email-link confirmation plus recovery with MFA
  - web check after the merge
- **Not verified:** a physical iPhone, and Instruments on a device.

## Black Box (2026-12-12, local)

Future → Black Box (`/workspace#black-box`, `barya://future/black-box`) replays up to eight consecutive revisions per page. Select a waterfall step or timeline event to see its original timestamp, supporting records, exact account impacts, estimated pay, projected savings and cash risk. The [replay model](ARCHITECTURE.md#black-box) uses one 90-day CAD forecast anchor. Other account currencies stay separate. Gravity opens on the relevant node in the current plan. The latest visited page ending at the synced revision is available offline.

Local PostgreSQL, RLS and focused Go race tests covered shift removal, transfer and reversal accounting, virtual savings, timing risk, historical reproducibility and cross-tenant isolation. Web types, lint, build and 36 unit tests passed. Chromium passed Black Box, Flight Plan and Gravity. WebKit passed Black Box. Browser checks included keyboard navigation, automated accessibility, reduced motion, offline reload and responsive screenshots. All 76 Swift tests and the iPhone 18 Pro simulator recorder journey passed, including selection, paging and unchanged wallet revision.

No new database migration. Deploy the additive API before either client. No hosted deployment or physical-device testing.

## Flight Plan (2026-12-12, local)

Future → Flight Plan (`/workspace#flight-plan`, `barya://future/flight-plan`) opens a 90-day CAD cash trajectory and interactive timeline. Select payroll, bills, scheduled entries, card debt, savings targets and open Sentinel findings. The selected milestone travels into Gravity, Goals, Multiverse and Decision Lab. Only an explicitly confirmed goal deadline enters the existing sync queue. The last roadmap is available offline for its owner and wallet revision. Pending edits take effect after sync.

Sentinel v2 handles an opening deficit that recovers the next day and excludes non-CAD expenses and obligations from CAD comparisons. No new database migration. Staging requires the existing `20261212000000_savings_goals.sql` and the API with `POST /v1/flight-plan` before either client. No hosted changes made.

Local verification passed PostgreSQL migration and RLS checks with focused Go race tests, web types, lint, build, 36 web unit tests and 76 Swift tests. Chromium and WebKit verified the Gravity round trip, keyboard chart access, responsive widths, automated accessibility checks, cancellation and offline replay without ledger changes. Chromium also passed the Goals, Gravity and Inbox regressions. The iPhone 18 Pro simulator verified the linked Goals node, cancellation and the recalculated deadline. The paired cross-device Goals test was skipped. Physical-device haptics and hosted behavior remain unverified.

## Native composition (2026-12-12)

The iPhone app is recomposed with shared SwiftUI components (see [ORBITAL.md](ORBITAL.md#iphone)). It changes no financial, sync or security logic.
- **Per workspace:**
  - Today has a full-bleed forest hero with a floating glass inbox and editorial sections.
  - Money has a net-position hero and a snapping 3D account-card carousel that zooms into each statement comparison.
  - Work's pay period is copper enamel, and Future's readout and chart are one deep-space instrument.
  - Sign-in has a hero with a native particle orbit.
- **Charts:** scrubbing starts after a short hold, so vertical swipes over a chart scroll the page.
- **Tests:**
  - The Chronos UI test now holds before scrubbing and taps the account card as a button.
  - The design tour scrolls Future's mode strip at accessibility sizes. Gravity and Goals had pushed History out of reach.
- **Verified:** see the commit.
- **Not verified:** a physical iPhone, the Supabase-backed sign-in journeys against the new gate (the gate's layout changed, not its form), and Instruments profiling.

## Editorial composition (2026-12-12)

The layout composition is set in `editorial.css`, which keeps the Orbital depth, motion and React Three Fiber work and changes no backend or financial logic. See [ORBITAL.md](ORBITAL.md#composition).
- **Raised and unboxed:** heroes and tools stay raised; reading sections are unboxed with editorial headlines and rules.
- **Layouts:**
  - Today: an asymmetric briefing, with a margin of readouts and a timeline agenda.
  - Money: a sticky wallet column beside the ledger.
  - Work: paycheques beside the Cost in time tool.
  - Future: one fused flight instrument.
  - Settings: a ruled sheet.
- **Light and charts:** light-mode borders and shadows are deeper, and chart tooltips are glass.
- **Fixes:**
  - The sign-in motto now uses background longhands, because WebKit rejects `text` in the shorthand.
  - The design tour now covers Gravity and Goals.
- **Verified:**
  - web check, unit tests (36) and build
  - Chromium suite: 27 passed, 5 environment-gated skips
  - design tour with axe on all 12 views, in light and dark, at desktop and phone widths, in Chromium and in WebKit
  - the WebKit sign-in card rendered after its entrance
  - Supabase-backed auth journeys: see the commit
- **Not verified:** Safari on an iPhone, Firefox, and frame-rate measurement on low-end hardware.

## Integrated staging candidate (2026-12-12)

Merged the Gravity and savings-goals history with the Orbital design and hosted staging checkpoints. Work now pairs the employer and pay period on one surface. Goals has a lighter introduction and a distinct empty state. The sign-in field loads only on large screens with motion enabled. At a 1440px viewport and 2× display scale, its buffer width dropped from 1310 to 936 pixels. An instrumented Chromium run observed 504 drawArrays calls over 1.2 seconds before the change and zero over 1.2 seconds after settling. This measures submissions, not GPU time.

Local verification passed types, lint, build, 36 web unit tests, PostgreSQL with RLS and Go race tests, 26 Chromium journeys (five environment-gated skips), six focused WebKit journeys, 76 Swift tests and the Gravity UI test on iPhone 18 Pro Simulator. The eighth migration was applied to the isolated staging project, checked against the SQL text and recorded in the immutable manifest.

## Orbital depth (2026-12-12)

A light, material and motion layer over Orbital on web and iOS. The full description is in [ORBITAL.md](ORBITAL.md#depth).
- **Light and surfaces:** each workspace has its own ambient light (cross-faded on the web, a drifting mesh gradient on iOS 18). Surfaces stay opaque and gain lit edges, layered shadows and a pointer spotlight. Glass is reserved for the rail, top bar, popovers, dialogs and the sign-in card.
- **Heroes:**
  - Today's balance sits on enamel above a lit planet horizon, with an aurora and an orbiting satellite (on web and iOS).
  - Future's deck is deep space.
  - Work carries copper light.
  - Accounts are dimensional cards that tilt on springs.
- **Sign-in:** a React Three Fiber particle field orbits the Orbit mark. It loads only on sign-in and falls back to the CSS field.
- **Motion:**
  - Motion springs drive the rail pill, card tilt and amounts (critically damped, never overshooting).
  - Entrances use transforms without full-panel blur.
  - Trajectories draw in.
  - Dialogs materialize.
  - Where supported, scroll-linked parallax separates the planes.
- **Accessibility:** Reduce Motion, Reduce Transparency and Increase Contrast each have a path. New dependencies: `motion`, `three`, `@react-three/fiber`.
- **Verified:**
  - web check, unit tests (36) and build
  - Chromium suite: 25 passed, 5 environment-gated skips
  - design tour, with axe on every view, in light and dark, at desktop and phone widths
  - the landing and wallet specs (17)
  - Swift unit tests (75)
  - the iOS design tour, including its accessibility audit
- **Not verified:** a physical iPhone, Safari or Firefox rendering of the WebGL scene, and frame-rate measurement on low-end hardware.

## Current checkpoint (2026-12-07)

Barya connects work, pay, cash, plans and decisions in one versioned model. Shifts become paycheques under published CRA rules. Paycheques reconcile with deposits and pay statements. All of these feed a reproducible forecast, and Multiverse scenarios, Decision Lab, Sentinel and Autopilot run on that forecast without touching the ledger. Everything runs on synthetic data locally. Both clients use the Orbital interface (see [ORBITAL.md](ORBITAL.md)). Production, hosted services and physical devices remain unverified.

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
| Auth | Self-service sign-up with email confirmation, password recovery and reset through Supabase Auth, with server-side validation and no account enumeration. Local JWKS verification, PostgreSQL-backed auth limits, signed proxy addresses or verified ingress networks, and active-session checks. Both clients revoke the current session at sign-out, refresh expired access tokens when possible, and disclose unconfirmed server sign-out. |
| Web | The Orbital shell: a navigation rail, keys 1–4, ⌘K and phone tab bars. Today leads with the available-before-payday instrument and its payday band, briefing and Inbox. Money has a keyboard ledger with an inspector, plus Autopilot. Work has the pay-period track, cheque table, Cost in time, paycheques and statements. Future is a flight deck (30D, 90D and 1Y, What changed waterfall, Chronos, Multiverse, Decision Lab). The landing page demonstrates the shift → paycheque → forecast chain, and sign-in has its own states. |
| iOS | Orbital on SwiftUI across Home, Money, Work and Future. Work: several employers, full terms, bonuses, paycheque review, EventKit and statement import (PDFKit, Vision, Share Extension), the pay-period track and Cost in time. Barya Live: work sessions with a Lock Screen and Dynamic Island Live Activity that can hide amounts, home and Lock Screen widgets from an App Group snapshot, and App Intents to log an expense, start or end a session, and show a summary. |

[Feature parity](FEATURE_PARITY.md) maps each capability to its clients and checks.

## Savings goals (2026-12-11)

- **Future → Goals** supports CAD targets, deadlines, five priority levels and weekly or net-pay funding. Weekly funding follows the goal's saved start date. A linked Autopilot envelope can contribute existing virtual allocations. When several goals link the same envelope, higher-priority goals draw first.
- **Projection.** The server evaluates up to 365 days from one wallet revision. It uses the cash forecast's paycheques, entries and scheduled bills, reserves room for higher-priority goals and estimates completion, the weekly amount needed and the deadline shortfall. The full forecast's cash lows constrain contributions, including bills after the deadline. Contributions are virtual estimates. Existing funded progress comes from successful Autopilot allocations that fit the available cash.
- **What-if analysis.** Compare a funding strategy in Multiverse, save it as a scenario and select that strategy in Decision Lab. Scenario and decision branches report goal outcomes. They never post allocations to the ledger. Saved strategies can follow the wallet or be evaluated with a pinned branch.
- **Offline and synchronization.** Both clients display queued goal edits and removals and replay them through the existing wallet mutation queue. Latest matching projections stay available offline with their source revision and calculation date. New projections run on the server once a client reconnects. Older caches refresh their plan snapshot once after the new API is available.
- **Verification.** Web lint, types, unit tests and build, PostgreSQL and Go race tests, and 75 Swift unit tests passed. The paired test covered an offline web creation, cached projections after reload, web-to-iOS and iOS-to-web synchronization, and hypothetical decisions that leave the ledger intact. Desktop, phone and simulator captures are in `.barya-local/goals-verified/`.
- **Deployment order.** Apply the additive savings-goals migration and deploy the API before the clients that depend on it. The local change includes the migration and generated contract. The staging migration manifest still records the previously applied migrations.

## Orbital visual overhaul (2026-12-11)

- **Web and iOS.** The existing Orbit mark sits on forest surfaces with fine orbital curves. Today leads with the payday balance, Money with account position, Work with its pay-period track, Future with the projection, and Settings with account and privacy controls. The account gate, first-run wallet and forecast loading use the same surfaces.
- **Motion and charts.** Web charts draw their range, fill the primary series and show exact tooltip values with keyboard, pointer or touch input. iOS adds Swift Charts fills, a selected-day callout and selection feedback. Figure animation uses the existing amounts. Both appearances respect Reduce Motion.
- **Verification.** Type checking, lint, 36 web unit tests, the production build and the local PostgreSQL and Go race suite passed. The Chromium suite covered offline replay, sign-out and the forecast. A separate design tour captured ten views and Settings at desktop and phone widths in both appearances and passed axe and overflow checks. WebKit passed the chart-scrubbing and workspace axe checks.
- **iOS.** All 75 unit tests passed. The simulator tours covered light and dark on iPhone 18 Pro and accessibility-extra-large text on iPhone 17e. The forecast drag test selected a new day and inspected a statement without posting changes. Xcode's visual audit still flags contrast, text clipping and Dynamic Type on some elements. The before and after captures and audit attachments are in `.barya-local/orbital-overhaul/` on the development machine.
- **Scope.** The changes are client presentation and tests. Ledger, payroll, authentication and sync contracts carry over from the current staging baseline. The mail and authenticator journeys require the Supabase fixture and were skipped in the local demo regression run.
## Hosted staging (2026-12-12)

Staging runs on free plans. Web: https://barya-staging.vercel.app. API: https://barya-api-staging.onrender.com. Supabase project `krkrrfwyklyardzysbwz`. Identifiers, the verification table and the manual steps are in [STAGING.md](STAGING.md). Total cost: $0.

- **Database:**
  - Seven migrations applied as `postgres`; each applied text matches its file (MD5 on the server).
  - `applied.sha256` now lists them, so they are immutable.
  - The runtime login was created from a SCRAM verifier, so its password never left this Mac.
- **Connection:** the direct database host is IPv6-only, so Render connects through the session pooler with `verify-full` against Supabase's root CA. The CA was checked against the published file.
- **Forwarded addresses:** Render delivers requests from `::1` with `X-Forwarded-For: <client>, <Cloudflare edge>, <Render balancer>`. With the default hop count of 0, every direct (iOS) client shared one sign-in budget. Staging now trusts 3 hops through `::1`, Render's `10/8` and Cloudflare's ranges. A forged header cannot move the limit (`401 ×5, 429`).
- **Cold start:** 13.1 s after 17 idle minutes, beyond the iOS 12 s and proxy 8 s timeouts. Both sign-in screens now send one long-timeout health request as they open.
- **Two-step verification:** verifying a factor makes Supabase end the account's lower-assurance sessions, so an open browser session is signed out rather than only stepped down.
- **Verified on staging:**
  - readiness
  - read-only checks: CORS, proxy origin, headers and HSTS
  - smoke test: ES256 sign-in, two-way sync between the web proxy and the direct API, tenant isolation, two-step enforcement on both paths, sign-out and sign-out everywhere
  - rate limits on both paths
  - the iOS simulator build against the hosted HTTPS API, showing a web-created account
  - the disposable test users and their synthetic data were deleted afterwards; staging holds no accounts
- **Not done:**
  - **Auth dashboard settings** (STAGING.md manual steps): Site URL and redirects, branded templates and notifications, the 15-character minimum, the secret key and IP forwarding.
  - **Email:** custom SMTP. The default sender reaches team members only.
  - **Hardware and owner checks:** a physical iPhone, and real email to the owner.
- **Shared working tree:** commit `62ef5ea` also captured eight files of another editor's uncommitted web and iOS design work (`Dashboard.swift`, `Orbital.swift`, `globals.css`, `chart.tsx`, `future.tsx`, `money.tsx`, `today.tsx` and `workspace.tsx`, changed between 20:00 and 20:05). It was pushed and is deployed on staging. Later work happened in an isolated worktree.

## Staging preparation (2026-12-11)

Nothing hosted exists for Barya yet; the read-only inventory and the ordered checklist are in [STAGING.md](STAGING.md). Nothing was created, deployed or migrated.

- **Auth checks without `auth` grants:** a staging rehearsal on a real Supabase stack showed that the migration owner (`postgres`) cannot grant the `auth` schema, so the documented runtime grants could not work. The new `auth_checks` migration adds `barya.session_active` and `barya.has_verified_factor`, security-definer functions that each answer yes or no for one user. The API calls them as `barya_api`. Readiness now probes both, and the schema check requires the new migration.
- **Rehearsal:** `scripts/rehearse-staging.sh` runs a local Supabase stack with ES256 signing keys. It applies migrations as `postgres`, provisions the runtime login exactly as documented, starts the API binary in hosted mode until `/readyz` passes, and runs the Supabase tests in hosted mode. Those tests cover ES256 tokens verified against the published keys, a tampered token refused, no CORS headers, a revoked session refused through the database check, two-step enforcement through the database check, and the shared rate limiter.
- **Emails:** branded Orbital templates for confirmation and reset, plus security notifications for password changes and for authenticators added or removed. They use inline styles, no web fonts or tracking, and a phishing reminder. Verified in Mailpit and rendered at desktop and phone widths.
- **Universal links:**
  - The web serves `/.well-known/apple-app-site-association` from `BARYA_IOS_APP_IDS`. It covers `/auth/confirm` with a token hash, plus `webcredentials` for password AutoFill.
  - iOS accepts only HTTPS links to `BARYA_LINK_DOMAIN`, never the custom scheme. A signup link shows whose account it opened before opening the wallet. A reset link keeps its session in memory, asks for the authenticator code when needed, then sets the password and signs the device out.
  - The associated-domains entitlement is a separate file selected by `BARYA_APP_ENTITLEMENTS`, so Personal Team builds still sign.
- **Device testing against staging:** `scripts/configure-device-staging.sh` writes HTTPS-only settings with no local servers. DEVICE_TESTING.md has the staging table.
- **Checks and runbook:** `scripts/check-staging.sh` runs read-only checks against a deployment (verified locally). [ACCOUNT_RECOVERY.md](ACCOUNT_RECOVERY.md) is the lost-authenticator runbook: identity evidence beyond the mailbox, a 7-day hold with notice, two-person confirmation, and removal plus session revocation. There is no product bypass.
- **Fixes:**
  - The weak-password message from Supabase (leaked-password screening) no longer cites the old 12-character rule.
  - DEPLOYMENT.md no longer lists the old composition rules.
  - The test email helpers on all three platforms now skip security notifications.
- **Verification:**
  - `supabase/tests/local-postgres.sh`: 44 tests, including the new catalog check on the functions' grants
  - rehearsal passes
  - Supabase-backed Go tests, web auth journeys and iOS UI tests pass (account creation, two-step verification and email links)
  - Swift unit tests: 75
  - Chromium suite: 23 passed, 4 environment-gated skips
  - Once, run right after the Go Supabase suite, the web two-step journey failed and Supabase Auth logged a 429. Its local sign-in limit of 30 per five minutes is shared by every test. The journey passed on an isolated rerun.
- **Not verified:** any hosted service, real SMTP delivery, universal-link association on a device, and Render's forwarded-address chain.

## Account security (2026-12-11)

Two-step verification uses Supabase Auth TOTP factors on both clients.
- **Enforcement:** once an account has a verified authenticator, the API admits it only at assurance level 2. Wallet data, enrollment, removal and password changes are refused below that level with 403 `mfa_required`. Sign-in, `/me`, the security summary, code verification, re-authentication and signing out stay open so a session can step up.
- **Where factors are read:** hosted deployments read factors from `auth.mfa_factors` next to the session check, so local token verification makes no provider call. Without the database check, the API asks Supabase.
- **Sign-in and recovery:** after a correct password, sign-in asks for the code. A page reload keeps the web on that step, and the offline wallet stays closed until the code is entered. A password reset also requires the code, because a reset link proves the email but not the authenticator.
- **Recent sign-in:** adding or removing an authenticator, and changing a password while signed in, need a sign-in within 10 minutes. Re-authentication confirms the password (and code), returns a fresh session and ends the previous one. A password change ends every session.
- **Security screens:** web (account menu → Security) and iOS (Settings → Security) cover password change, authenticator setup, backup authenticators, removal, recovery guidance, signing out other devices and signing out everywhere. Setup shows a QR code, a grouped setup key with copy, and an `otpauth` link; iOS draws the QR on the device and opens the link in Passwords. Code fields use one-time-code autofill.
- **Limits:** code attempts are limited to 10 per user in five minutes.
- **Password policy (NIST SP 800-63B rev. 4):** 15–72 characters with no character-class rules. The API rejects repeated or sequential runs, the most common long passwords, the email's name and "Barya", and the clients show the same checklist. Password managers and generated passwords work; iOS strong passwords pass. Hosted leaked-password screening is a DEPLOYMENT step.
- **Autopilot:** the privacy note and the example rule wrap at every text size. The iOS audit no longer reports clipped text on Autopilot in light, dark or accessibility sizes. Two contrast findings remain at the largest size, both on elements under the floating tab bar when the snapshot is taken; other screens show the same pattern.

Verification against a real local Supabase stack:
- **Go:** a two-factor test covers enrollment with wrong and malformed codes, refusal of first-level sessions, a sign-in code step, expiry of a recent sign-in, re-authentication (wrong password, missing code, success) with the old session ended, removal, signing out others and everywhere, and a reset that still requires the code. The account lifecycle test and the race suite pass.
- **Chromium:** the sign-up, reset and two-step journeys pass. The two-step journey covers a wrong code, a reload at the code step, refused wallet access before the code, removal with a wrong and then a right code, and signing out everywhere, with axe and a check that the QR image decodes.
- **iOS:** the account-creation and two-step journeys pass, including a wrong code with its inline message and the Security status. Swift unit tests (74) pass.

Limitations: no backup codes, because Supabase TOTP has none; the guidance recommends a second authenticator, and support handles lost authenticators. No WebAuthn or passkeys. Hosted settings, SMTP, leaked-password protection and the `auth.mfa_factors` grant are not configured, and nothing has been checked on a physical device.

## Design review (2026-12-11)

Both clients were reviewed from rendered screens with repeatable tours. The web tour (`BARYA_TOUR=<dir>`, `tests/tour.spec.ts`) covers every workspace view at desktop and phone widths, in light and dark, with axe. The iOS tour (`testDesignTour` with `BARYA_TOUR`) covers 11 primary screens in light, dark and accessibility-extra-large text, with Xcode's accessibility audit on each.

- **Web:**
  - Chart lines are clipped to the plot, so projections no longer spill past the panel at phone width (Multiverse, Decision Lab).
  - "Data table" under every chart is now a recognizable disclosure with a caret, hover and focus states.
  - Every view stays axe-clean with no horizontal overflow at 390 px.
- **iOS:**
  - Future uses a plain title with a full-width segmented control under the bar on bar material. The four views no longer crowd the navigation bar or collide with its actions.
  - Today's hero replaces the two bordered engineering tags with one quiet provenance line.
  - "Start work session" uses the outlined secondary style with full-contrast text.
  - Money's Autopilot button uses the workflow symbol instead of a second gear.
  - The shared sync status has a real 44-point target and no longer clips.
  - The trajectory legend stacks under its label at large sizes, and Decision Lab's template cards widen with text size instead of truncating.
  - The Decision Lab chart reads its date in the person's format.
- **Authentication hardening:**
  - Email links are now spent only when the person presses **Confirm email address** or **Continue**, because some mail scanners run page scripts.
  - A password reset ends every session of the account, including the recovery session.
  - The Supabase lifecycle test and both browser journeys cover these.

Verification: the full Chromium suite passed 23/23, with the auth journeys run separately against local Supabase. Go race tests and the Supabase lifecycle test passed. 74 Swift unit tests passed, along with the Home, Chronos, Work, work-session and privacy UI tests and all three iOS tours.

Remaining audit findings:
- Most iOS "contrast failed" items sit under the floating tab bar, where the audit reads text through the glass material. Token colours themselves are verified at 4.5:1.
- The audit still predicts Dynamic Type truncation on Work's pay-period track and stats at default size; those layouts reflow at accessibility sizes.
- The Autopilot note is still flagged as clipped, and the system segmented control stays compact at the largest sizes.
- Not done yet: a manual VoiceOver pass and checks on a physical device.

## Self-service authentication (2026-12-11)

People can now create an account, confirm their email, sign in and reset a forgotten password on web and iOS. Every check runs again on the server.

- **API:** `POST /v1/account`, `/account/resend`, `/account/recover`, `/account/verify` and `/account/password` broker Supabase Auth.
  - (Superseded by the NIST policy under Account security.) Passwords need 12 characters with upper- and lower-case letters and a digit, at most 72 bytes, and must not contain the email's name. Email addresses are checked the same way on the server and both clients.
  - Sign-up, resend and recovery answer "check your email" for any address. Supabase's per-address email limit is reported as accepted, because it would otherwise reveal recently emailed accounts.
  - Signing in to an unconfirmed account with the correct password asks for confirmation; a wrong password stays generic.
  - Email links are single-use; an expired or reused link answers 410.
  - A password change ends the account's other sessions.
  - Shared PostgreSQL limits cover email per client address and per recipient, and link checks.
- **Web:**
  - The sign-in screen also creates accounts, recovers passwords and shows a check-email step with a timed resend.
  - Forms have inline validation, a live password checklist, show/hide controls, autofill hints and Safari password rules, and resist double submission.
  - `/auth/confirm` verifies only from its script after load, so link scanners cannot spend the token, and it is rendered per request so it carries the CSP nonce.
  - The page sends no Referer and removes the token from history once the link is checked. A recovery link sets only a reset cookie scoped to the password route, so the workspace opens only after a new password and sign-in.
- **iOS:** the same steps in native SwiftUI.
  - The username and new-password content types let iCloud Keychain fill sign-in and offer strong passwords; generated passwords satisfy the policy.
  - Errors are shown inline instead of in an alert. Focus moves between fields on Return. Haptics and Dynamic Type are supported.
  - A DEBUG demo token that the server refuses no longer raises an alert over sign-in.
- **First run:** a new wallet's Today shows a three-step setup panel on both clients: add an account, add work, see the forecast. It replaces an empty $0.00 instrument.

Local verification runs against a real Supabase stack (`supabase start` with `local_smtp` for Mailpit; `BARYA_LOCAL_AUTH=supabase scripts/with-local-wallet.sh …`):
- The Go lifecycle test passed: validation, sign-up, unconfirmed and wrong-password sign-in, duplicate sign-up, link confirmation and reuse, unknown-address recovery, reset, retired old password and sessions, and the recipient limit.
- Two Chromium journeys passed: sign-up through confirmation, and recovery through new password, with axe checks and desktop, phone and dark captures.
- The native journey passed: it accepted the iOS strong password and ended on the first-run panel.
- The full Chromium suite passed 23/23 in demo mode. Go race tests, 74 Swift unit tests, 35 web unit tests and the Home and Money UI tests passed.

Hosted Supabase settings, SMTP and templates are not configured; see DEPLOYMENT step 6. MFA is not implemented.

## Scenario promotion on iOS (2026-12-11)

Future → Multiverse → a saved scenario → **Promote to plan** opens a confirmation sheet. It lists what Barya will create, what is already in the plan and what stays hypothetical, and asks which account pays new bills. Nothing is written until **Confirm and create** is tapped. Both clients share one rule set, so web and iOS produce the same bills, employments, rates, end dates and shifts with exact amounts. A record that already exists is reported as "Already in your plan" and not created again: promoting twice, on either platform, adds nothing, and promoting after an interrupted promotion creates only what is missing. The web dialog gained the same section.

iOS promotes only from a synced wallet. It recomputes the records from the synced plan at the moment of confirmation and queues them in one encrypted write, chained to that version. A stale write gets the existing conflict review instead of applying. Ledger entries are never produced. Remaining limit: a bill continuation lost to an interrupted promotion after its bill was ended is not recreated (noted in code on both clients).

Also fixed: the scenario editor could open an existing scenario as "New scenario", hiding archive, fork, duplicate and promote. Its saved copy lived in separate view state that SwiftUI could hand the sheet stale. The draft and its saved copy now travel together in the sheet's item.

The paired run (`scripts/verify-cross-device.sh <simulator-udid> promotion` inside `scripts/with-local-wallet.sh`) passed 74/74 native tests. The browser seeded two scenarios and promoted one through its own dialog. iOS promoted the other into exactly one Gym bill ($45.00 monthly) and one Laptop bill ($1,299.00 once), leaving income and a loan hypothetical. Reopening it showed everything already planned with confirm disabled, and the web-promoted scenario showed as already planned on iOS. The browser's dialog found iOS's records already planned and offered nothing to create. Scenarios and ledger stayed unchanged. Web unit tests (33) and Swift unit tests (73) include the same promotion fixture.

## Native Autopilot (2026-12-11)

Money → Autopilot (`barya://money/autopilot`) creates and edits rules in the web's terms: a trigger (with days or a threshold), up to eight conditions, up to eight virtual actions, and whether to include events already in the ledger. Each rule reads as the same sentence the web shows. A rule must be previewed before it is enabled. The preview is a dry run of that rule and writes nothing. "Enable and run" holds foreground runs on the device, syncs the change and runs the rule once. Rules can also be turned off, run with "Run now", and checked against envelopes and history. Like the web, iOS runs enabled rules shortly after each synced revision while it is active.

Rule changes are `automation` mutations on the encrypted offline queue, and queued edits show before they sync. The last dry run is kept in the encrypted wallet cache. Previews and runs need a connection, and rejected changes use the queue review. There is no delete, because the web has none; turning a rule off is the equivalent.

The paired run (`scripts/verify-cross-device.sh <simulator-udid> autopilot` inside `scripts/with-local-wallet.sh`) passed 73/73 native tests.
- iOS built a rule for an income of $1,234.55, previewed one run, and enabled and ran it.
- The browser recomputed the allocation from the ledger entry: 10%, rounded half up, is $123.46. It matched the run record and the Savings envelope.
- Three more real runs, two for all rules and one for the rule alone, added no runs and left the envelope unchanged. Ledger entries and balances never changed.
- The browser then renamed the rule and turned it off, and iOS showed both. The browser's open copy had not yet caught up to the server-authored run revision, so its first save went through the existing conflict review before applying. The server version did not move in between.

The Money ledger UI test also passed with the new toolbar button.

## Native Financial Inbox (2026-12-10)

Today shows an Inbox row with Sentinel's count and summary. It opens the Inbox, which also has a deep link (`barya://today/inbox`). The Inbox groups open findings by severity, and each finding expands to show why it matters, its impact, confidence, limitations and evidence records. Server actions route to Work, Future or Money. Swipe to dismiss or snooze, and to resolve where the finding offers it. Dismissed and snoozed findings can be reopened. Filters select severity, paycheques or bills. Paycheques with candidate deposits reuse the Review paycheques confirm, reject and undo controls. Bills due this week, Autopilot messages and Sentinel settings (rules and the low-cash threshold) complete the screen.

Decisions travel as `alert` and `preferences` mutations through the encrypted offline queue, and they apply on the device before they sync. The last inbox read is kept in the encrypted wallet cache, so findings stay readable offline. Rejected decisions use the existing queue review. On iPhone, findings start collapsed, and bulk dismissal is "Dismiss all" for notes rather than a per-item selection.

The paired run (`scripts/verify-cross-device.sh <simulator-udid> inbox` inside `scripts/with-local-wallet.sh`) passed 70/70 native tests. The browser seeded a weekly employer with two overdue paycheques and a candidate deposit, dated relative to the run. iOS inspected a finding's evidence and dismissed it. The browser saw the dismissal in its own Inbox and snoozed the other finding, and iOS then showed both in "Dismissed and snoozed". Ledger entries and balances were unchanged. The scenarios mode passed again after the pair-script change (71/71). The paycheque review and Home UI tests also passed after the decision buttons were changed to stack instead of truncating.

## Native Decision Lab (2026-12-10)

Future → Decisions (`barya://future/decisions`) runs the six web templates: purchase, job offer, move, vehicle (finance or cash), fewer hours and extra shift. Five call `/v1/decisions/evaluate`, so the server builds the options and measures them. A job offer evaluates as a Multiverse draft, and its difference uses the same measure as the web. Each option shows a chart of the current plan against the option, its impact figures and its assumptions. **Save as scenario** uses the offline scenario queue, so it can then be edited, forked or compared in Multiverse. Offline, queued, error and stale-result states match Multiverse, and nothing reaches the ledger.

The paired run (`scripts/verify-cross-device.sh <simulator-udid> decisions` inside `scripts/with-local-wallet.sh`) passed 68/68 native tests: 67 unit tests, including request building and the job-offer measure, and the Decision Lab round trip. iOS saved the Finance option of a vehicle decision. The browser confirmed that the saved changes match the web request and evaluate to the same 365-day projection and metrics. The browser then saved Pay cash from its own Decision Lab, and iOS received and compared it. Ledger entries and account balances were unchanged.

## Native scenario forks (2026-12-07)

Future → Multiverse now lets you name a fork and see its immediate parent. The child inherits the source assumptions, evaluation mode and base revision. Forks use the same offline mutation queue as other saved scenarios.

The paired iPhone 18 Pro simulator and Chromium test passed. iOS forked a pinned scenario, the browser removed one purchase from the child, and iOS received the edit. The parent, ledger entries and account balances remained unchanged. All 65 native tests in the paired run passed, including an offline queue round trip for a fork of an archived child. Use a fresh local API port for each disposable database when reusing a simulator with a cached wallet.

Re-verified on 2026-12-10 at `f177cc6` with no code changes: the paired run passed (65/65 native tests, browser edit received on iOS, parent and ledger unchanged). Chromium passed 23/23, including the Inbox test on its fixed September 2026 dates, and web check, unit tests and build passed. Native saved scenarios match the web. Promotion remains web-only.

## Saved scenarios on iOS (2026-12-06)

- Future → Multiverse (`barya://future/multiverse`) lists, creates, edits, duplicates, archives and restores scenarios using the encrypted wallet cache and mutation queue. Older caches fetch one full snapshot to recover scenario definitions. A stale editor reports a conflict. Rejected queued edits use the existing review flow.
- Native forms support all eleven change types. Live and pinned branches use the existing API evaluation at a chosen date, currency and horizon. The comparison shows branch revisions, metrics, payroll assumptions and the calculation version. Quick previews remain available.
- Verified on an iPhone 18 Pro simulator and an open Chromium workspace sharing a disposable database. A purchase entered on iOS reached the browser. A recurring expense, rename and pin from the browser reached iOS. The native duplicate and archive reached the browser. Both pinned branches returned identical daily balances and assumptions at the original revision. Ledger entries and account balances stayed unchanged.
- The paired run (`scripts/verify-cross-device.sh <simulator-udid> scenarios` inside `scripts/with-local-wallet.sh`) passed 62 native unit tests and two UI tests. Web checks and 33 unit tests passed, along with PostgreSQL policy checks and focused Go race tests for scenarios and the wallet feed.
- The Inbox browser test now uses three fixed September 2026 pay dates and a matching browser clock. It checks both overdue cheques and a strong deposit candidate. The full Chromium suite passed 23/23.

## Security checkpoint (2026-12-06)

- Completed the existing current-session sign-out slice. The web proxy now requires `signedOut: true` before reporting confirmed revocation, matching iOS. Negative or malformed acknowledgements keep the failure notice; local cookies still clear. Logout and readiness are documented in OpenAPI, and the TypeScript client is regenerated.
- Regression coverage exercises expired access tokens, rejected refresh tokens, account mismatches, provider outages and rate limits. A mock-provider API workflow revokes one session across two instances while another device remains authorized. Native HTTP tests cover ten cases. No live Supabase revocation is claimed.
- Verified: `npm run check`, all 33 web unit tests, production web build, migration immutability, `go vet`, and PostgreSQL policy/Go race and integration tests. All 61 native unit tests pass on the iPhone 18 Pro simulator.
- Chromium: 22/23 journeys pass, including cookie clearing, reload after sign-out, and offline draft preservation followed by exactly one synced entry after same-account sign-in. The existing Inbox test expects two open missing-paycheque findings; today's seed produces one. Reproduced with unchanged commit `fa877b5` in a disposable worktree/database. The saved-scenarios checkpoint above records the fixture repair and passing suite.
- WebKit: both sign-out journeys pass. All test-started services and temporary databases are stopped, no simulators remain running, and the baseline worktree is removed.
- Hosted staging, production and physical-device checks remain outstanding. No publication or production migration was performed.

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
- **Web:** type checking and lint, 20 unit tests, a production build, and 21 Playwright journeys in Chromium, with axe on the landing page and all nine workspace views.
- **Orbital review:** 192 screenshots (12 views × 8 widths from 320 to 1920 × dark and light) went through an independent review on the rendered images, then a refinement pass that addressed its 15 ranked findings. There is no horizontal overflow at any width. On loopback, the workspace LCP median went from 116 ms to 84 ms; JavaScript grew 2.3% (920,895 to 941,846 bytes, counted the same way for both builds).
- **iOS** (Xcode 27.2, iPhone 18 Pro simulator, iOS 27.2): 69 tests pass against a live synthetic API, with 1 opt-in capture test skipped. That is 60 unit tests and 9 UI tests. They cover paycheque confirm and undo, statement import through the App Group, calendar import with a test event source, Home, work sessions and the privacy toggle. The cross-device runner confirmed that a native write reached an open browser through the feed. These are simulator results, not physical-device results.

### Latency

Method: a Node client on loopback, 20 warm-ups, then 120 sequential requests, with the sample wallet plus 261 synthetic shifts. A 60-day forecast had a p95 of 1.83 ms, a 120-day forecast with comparison 3.08 ms, and a wallet snapshot 2.20 ms (measured on 2026-12-04, before scenarios and Sentinel).

## Next implementation

1. Verify on a physical iPhone: Live Activities and the Dynamic Island, widget refresh, App Intents through Siri and Shortcuts, EventKit permissions and the Share Extension.
2. Hosted staging for authentication: Supabase sign-up settings, templates, redirect URLs and SMTP (DEPLOYMENT step 6), then a hosted pass of the auth journeys.
3. Hosted staging: a Supabase project with IP forwarding enabled, Render and Vercel with `BARYA_PROXY_SECRET`, and measured hosted latency.
4. Sentinel alerts for savings-goal delays, transaction categories in the ledger views, and Replay or Wrapped built on verified history.

## Active limits

- **Payroll scope.** Estimates cover Alberta only. They exclude tips, taxable benefits, provinces other than Alberta, and Payments Canada processing calendars beyond weekends and Alberta general holidays. Later-year pay dates use projected rules until CRA publishes them.
- **Statement parser.** It has been tested on synthetic Dayforce-style and generic text, not on real employer statements.
- **Shared state.** Auth limits use PostgreSQL and fail closed on storage errors. Sentinel retains a per-instance optimization cache checked against wallet revisions. Hosted multi-instance behavior remains unverified.
- **Migrations.** The 2026-12-04 and 2026-12-05 migrations were amended in place before being applied anywhere outside disposable databases. Any database that applied an earlier draft must be recreated.
- **Not verified.** The brand reference image has not been supplied. Hosted Supabase, deployment, physical-iPhone behaviour (EventKit permissions, the Share Extension, background refresh), Docker execution and hosted latency remain unverified. No paid service, production migration or publication has been performed.

## Gravity (2026-12-12)

Future → Gravity traces the current forecast, a one-time purchase or income tomorrow, and saved Multiverse scenarios. Both clients also open an evaluated branch directly from Multiverse or Decision Lab. The read-only evaluator supplies up to ten category totals and their direct inputs at the evaluated revision. Pinned comparisons explicitly include wallet changes. Cash excludes virtual savings deductions. Cards are opening balances and loans are remaining scenario principal. The graph has a list equivalent and finite animation, with Reduce Motion support.

Verified locally with synthetic wallets. The Go fixture checks net pay, outflows, cash lows, envelope limits and net worth. The 365-event graph benchmark took 0.74 µs per projection on an M4, excluding forecast computation and transport. Chromium covered comparison, zoom, list, reduced motion, accessibility and ledger invariance. All 76 Swift tests and the iPhone 18 Pro simulator Gravity interaction test passed.
