# Feature parity

Both clients use the same Go API and contract. Financial results (balances, payroll estimates, forecasts and comparisons) are calculated by the server, so the clients only present them. "Verified" names the automated check that exercises the capability. Simulator results are not physical-device results.

| Capability | Web | iOS | Verified |
| --- | --- | --- | --- |
| Sign-in, session expiry notice | Yes | Yes | Playwright; Swift UI tests |
| Accounts, expenses, income, transfers, reversals | Yes | Yes | Go integration; Playwright; Swift UI tests |
| Offline queue, idempotent replay, conflict review | Yes (IndexedDB, Web Locks) | Yes (encrypted SQLite) | Playwright offline journey; Swift unit tests |
| Incremental feed with resumable pages | Yes | Yes | Playwright interruption and rollback; Swift unit tests; cross-device runner |
| Plan-only feed pages (`planChanges`) | Yes | Yes | Web and Swift unit tests; Go integration |
| Historical cash (Chronos) | Yes, with scrubbing | Yes | Playwright; Swift UI tests |
| Multiverse previews | Yes | Yes | Playwright; Swift UI tests |
| Statement reconciliation preview | Yes | Yes | Playwright; Swift UI tests |
| Employment setup (Alberta, hourly) | Yes | Yes | Playwright (seeded); Swift UI tests |
| Manual shifts, removal | Yes | Yes | Playwright (remote removal); Swift UI tests |
| Calendar import | .ics file | — | Web unit tests |
| Estimated paycheques with deductions | Yes | Yes | Go payroll fixtures; Playwright; Swift UI tests |
| Cost in time | Yes | — | Typed; no dedicated test yet |
| Cash forecast with basis labels | Yes | Yes | Go integration; Playwright; Swift UI tests |
| What changed (forecast comparison) | Yes | Yes | Go integration; Playwright; Swift unit tests |
| Recurring bills | Yes | Yes | Go integration; Swift UI tests |
| Today brief (next paycheque, bills, lowest cash) | Yes | — | Playwright axe audit of Today |
| Device lock (Face ID / passcode) | — | Yes | Swift unit tests (simulator) |

## Open parity gaps

- **iOS:** add calendar import through EventKit, deriving the same identity from the event UID. Also needs Cost in time and the Today brief.
- **Both clients:** Live Activities, widgets and App Intents (iOS), and Sentinel and Financial Inbox, are not built yet.
