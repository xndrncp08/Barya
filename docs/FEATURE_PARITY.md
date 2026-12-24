# Feature parity

Both clients use the same Go API and contract. Every financial result is calculated by the server; clients present results and queue changes. "Verified" names the automated check. Simulator results are not physical-device results.

| Capability | Web | iOS | Verified |
| --- | --- | --- | --- |
| Accounts, entries, transfers, reversals, offline queue, feed sync | Yes | Yes | Go integration; Playwright; Swift unit and UI; cross-device runner |
| Several employers, full employment terms, bonuses | Yes | Yes | Go payroll and integration; Playwright; Swift UI |
| Paycheque breakdown (holiday, vacation, bonus, deductions, adjusted pay date) | Yes | Yes | Go; Playwright; Swift UI |
| Paycheque reconciliation (confirm, reject, undo) | Yes | Yes | Go integration; Playwright; Swift UI |
| Pay statement import | PDF.js or pasted text | PDFKit, Vision, Share Extension | Go parser; Playwright (pasted text, PDF); Swift UI (App Group PDF) |
| Calendar import | .ics file | EventKit with an authorized full-scope cancellation rule | Web unit; Swift unit (calendar diff) and UI (test event source) |
| Forecast with basis labels, What changed | Yes | Yes | Go integration; Playwright; Swift unit |
| Savings goals | CAD goals, offline edits, funding trajectories and what-if strategies in Future | Same, with chart selection and haptics | Go projection and mutation tests, paired Playwright and simulator sync |
| Future navigation | Three primary views, grouped All tools, forecast and Black Box links | Same with native menus and selection feedback | Keyboard, axe, WebKit, simulator |
| Replay | Future timeline, UTC date seek, playback speed, historical evidence, reconstructed 30-day estimate vs recorded outcome and offline page | Same with Swift Charts, selection feedback and encrypted cache | Go date and tenant tests, Chromium, WebKit and iPhone simulator |
| Pulse | Future instruments, revision scrubbing, thresholds, linked diagnostics and saved readings | Same, with Swift Charts, adjustable selection and haptics | Go thresholds and RLS, Chromium and WebKit offline replay, iPhone simulator |
| Black Box | Future timeline, cash waterfall, evidence, Gravity links and cached replay | Same, with Swift Charts and haptics | Go replay and tenant tests, Chromium, WebKit and simulator UI |
| Flight Plan | Future timeline, cash scrubbing, linked tools, offline cache and confirmed goal deadlines | Same, with native selection feedback | Go revision and tenant tests, Chromium and WebKit offline replay, iPhone simulator |
| Gravity | Future map and list, zoom, directed paths, scenario and decision comparisons | Same, with native feedback | Go branch fixture, Playwright, Swift path and simulator UI tests |
| Today brief: available before payday, next pay, bills | Yes | Yes | Web unit and Playwright; Swift unit and UI |
| Cost in time | Yes | Yes | Web unit; Swift unit |
| Chronos timeline (history plus projection, zoom, scrub) | Yes | History and future views. Tap or hold and slide to select a day; a swipe scrolls the page | Playwright; Swift UI (swipe, tap, hold and slide) |
| Multiverse saved scenarios | Create, edit, fork, duplicate, archive, compare | Create, edit, fork, duplicate, archive, restore, compare up to four against the current plan | Go integration, Swift cache/queue tests, paired browser and simulator |
| Promote a scenario to planned records | Yes (shared duplicate check) | Yes (confirmation sheet, synced wallet only) | Web and Swift unit (same fixture), paired browser and simulator |
| Decision Lab | Yes | Yes (all six templates; save as scenario) | Go integration; Playwright; Swift unit; paired browser and simulator |
| Inbox and Sentinel findings | Yes | Yes (filters, evidence, dismiss, snooze, resolve, reopen, paycheque decisions, settings; readable offline) | Go integration; Playwright; Swift unit; paired browser and simulator |
| Autopilot rules, dry run, history, envelopes | Yes | Yes (create, edit, preview, enable and run, turn off, run now; readable offline) | Go integration; Playwright; Swift unit; paired browser and simulator |
| Accounts: sign-up, email confirmation, password reset, two-step verification, Security settings | Yes (email links open `/auth/confirm`; Supabase's default links arrive on the home page and move there) | Yes (Barya's email links open the app as universal links on the configured host; default links finish in the browser, then the app asks for the new password) | Go, Playwright and Swift UI against local Supabase Auth; hosted-mode rehearsal (`scripts/rehearse-staging.sh`); universal-link association on a device not verified |
| Data export and account deletion | Yes (Security: download a JSON file; delete after confirming the password and code) | Yes (Security: save the JSON file; delete after confirming the password and code, which also erases the encrypted offline wallet) | Go database, deletion-order and hosted Supabase tests; Playwright and Swift UI against local Supabase Auth; Swift unit (offline wallet erase) |
| Face ID lock, auto-lock and app-switcher privacy | — | Yes | Swift unit; simulator UI with simulated Face ID |
| Work sessions, Live Activity (privacy setting), widgets, App Intents | — | Yes | Swift unit (earnings, recovery, snapshots) and UI (session, privacy); not verified on a physical device |

## Open parity gaps

- **iOS:** none for the features above.
- **iOS on hardware:** the Dynamic Island, widget refresh and intents through Siri have not been verified on a physical iPhone.
