# Barya for iOS

Open `Barya.xcodeproj` in Xcode 26 or later. The app targets iOS 17 and uses SwiftUI, Swift Charts, LocalAuthentication, Keychain, CryptoKit and the system SQLite library. The shared Orbit asset catalog and design tokens are part of the repository.

## Connect to a server

Set `BARYA_API_URL` for the Barya target to your HTTPS Go API origin. Choose a team and bundle identifier for device installation. The same Go API and Supabase users power the web and native wallets. Sign in with an existing Supabase user. To use this app with development accounts, configure the authentication server to accept password sign-in.

For a simulator using the local synthetic demo API, install the Debug simulator build and set launch environment values. The simulator allows loopback HTTP in Debug; regular builds require HTTPS.

```sh
xcrun simctl install booted /path/to/Barya.app
SIMCTL_CHILD_BARYA_API_URL=http://127.0.0.1:8080 \
SIMCTL_CHILD_BARYA_DEMO_TOKEN="$BARYA_DEMO_TOKEN" \
  xcrun simctl launch booted com.barya.ios
```

## Wallet behavior

Confirmed balances come from the API and display by currency. Drafts are stored in a device-key-encrypted SQLite row before sending. Requests retain their IDs and expected revisions through retries. When the server rejects a conflicted draft, review the current wallet before applying it under a fresh ID and revision. Later dependent drafts also require review after an earlier draft is discarded. Entries can be reversed without erasing their history.

The app checks the incremental wallet feed every two seconds while active and unlocked and offers pull-to-refresh. It saves each accepted page with the current draft queue, so catch-up can resume after an interruption. A server revision behind the device pauses replay and shows a review status while preserving cached records and drafts. Face ID (or Touch ID) is offered after sign-in and lives in Settings → Security, with auto-lock from immediately to 15 minutes. It never falls back to the device passcode. Device-only Keychain protects credentials and the per-user encryption key, and cached wallet files are excluded from backups. App sign-out removes local credentials. The encrypted queue resumes on the same device when the same account signs in.

## Build and test

```sh
xcodebuild -project apps/ios/Barya.xcodeproj -scheme Barya \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

Leave simulator signing enabled for Keychain tests. To regenerate the committed Xcode project after changing target membership, run `xcodegen generate --spec apps/ios/project.yml` with XcodeGen 2.49 or later.

Work manages several employers and edits their full terms (rates by effective date, pay-date rule, vacation, holiday eligibility, TD1 claims including claim code 0 for a second job, and deductions), records shifts and bonuses through the offline queue, and opens each estimated paycheque with every server line. Review paycheques lists deposit candidates with their confidence and reasons; matches are confirmed, ruled out or undone by the person, never automatically. Statement import reads PDFs with PDFKit and scanned pages or images with on-device Vision, sends only the extracted text to the API, and queues the reviewed figures. The Barya Share Extension accepts a PDF and hands it to the app through the `group.com.barya.ios` App Group without credentials. Import from Calendar reads selected EventKit calendars (for example a subscribed Dayforce schedule), previews changes, and only removes an imported shift when full access is granted and its calendar was read for the window without it. Linked calendars sync when Barya becomes active and through an opportunistic `BGAppRefreshTask` whose timing iOS decides. The app follows the Orbital design system (`docs/ORBITAL.md`) with four workspaces. Today leads with Available before payday: the lowest projected balance until the next estimated paycheque, with its horizon, basis, change since the reviewed forecast and provenance, over a trajectory that joins 30 recorded days to the projection. Money holds accounts and the ledger, with swipe-to-reverse. Work shows the pay-period track, the pay readout, the work session and Cost in time. Future switches between the forecast (scrubbable, with events by basis and What changed as contributions), History (Chronos) and Multiverse, which compares a baseline and a proposed purchase or deposit using the Go scenario endpoint. Selecting an account in Money opens a historical statement comparison. The previews leave financial records unchanged and require an API connection. Money is formatted and plotted from exact minor units.

## Barya Live

A work session times paid minutes on the device for an hourly employment, started from Work, from a recorded shift starting within the hour, or with the Start Work Session intent. Breaks pause paid time. Estimated gross is paid minutes × rate in exact cents, labelled "est. gross". The session is saved in the App Group, so it survives termination; on the next launch the app refreshes, restarts or ends its Live Activity, and closes a session left running four hours past its planned end at the time the app last saw it. The Live Activity draws elapsed and remaining time with system timers and is updated only on state changes or at most every five minutes; its estimate is marked stale after fifteen minutes or at the planned end. Ending a session offers a shift draft for the worked time, queued only after confirmation.

The `BaryaWidgets` extension holds the Live Activity and widgets (upcoming shifts, next paycheque, available before payday, next payday, and Lock Screen accessories for next payday and next shift). Widgets read a snapshot the app writes to the App Group after it syncs and reload only when it changes; the extension holds no credentials and makes no network requests. Settings › Lock Screen and widgets hides amounts: the activity then carries no amounts and the snapshot is saved without them. App Intents log an expense (after confirmation), start and end a session, and read a summary from the cached snapshot; each requires an unlocked device.

Simulator checks cannot confirm Dynamic Island behaviour on hardware, background or push update timing, or widget refresh timing. `BARYA_RESET_LIVE`, `BARYA_SESSION_BACKDATE_MINUTES` and `BARYA_INITIAL_TAB` are Debug-only test seams; `BARYA_CAPTURE_LIVE` opts into a UI test that captures the system Lock Screen and Dynamic Island presentations.

UI tests set `BARYA_FAKE_CALENDAR=1` to read synthetic events, because the simulator's calendar permission cannot be granted reliably, and `BARYA_SHARED_STATEMENT` to place a synthetic PDF in the App Group inbox as the Share Extension would. Both seams exist only in Debug builds.

The checkout's [cross-device runner](../../README.md#start-with-synthetic-data) supplies a private synthetic API to the Simulator and keeps a web workspace open while the native UI test makes an account. The optional UI suite skips when that isolated API is absent.
