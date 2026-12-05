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

The app checks the incremental wallet feed every two seconds while active and unlocked and offers pull-to-refresh. It saves each accepted page with the current draft queue, so catch-up can resume after an interruption. A server revision behind the device pauses replay and shows a review status while preserving cached records and drafts. The device lock uses Face ID, Touch ID or device passcode. Device-only Keychain protects credentials and the per-user encryption key, and cached wallet files are excluded from backups. App sign-out removes local credentials. The encrypted queue resumes on the same device when the same account signs in.

## Build and test

```sh
xcodebuild -project apps/ios/Barya.xcodeproj -scheme Barya \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

Leave simulator signing enabled for Keychain tests. To regenerate the committed Xcode project after changing target membership, run `xcodegen generate --spec apps/ios/project.yml` with XcodeGen 2.49 or later.

Work manages several employers and edits their full terms (rates by effective date, pay-date rule, vacation, holiday eligibility, TD1 claims including claim code 0 for a second job, and deductions), records shifts and bonuses through the offline queue, and opens each estimated paycheque with every server line. Review paycheques lists deposit candidates with their confidence and reasons; matches are confirmed, ruled out or undone by the person, never automatically. Statement import reads PDFs with PDFKit and scanned pages or images with on-device Vision, sends only the extracted text to the API, and queues the reviewed figures. The Barya Share Extension accepts a PDF and hands it to the app through the `group.com.barya.ios` App Group without credentials. Import from Calendar reads selected EventKit calendars (for example a subscribed Dayforce schedule), previews changes, and only removes an imported shift when full access is granted and its calendar was read for the window without it. Linked calendars sync when Barya becomes active and through an opportunistic `BGAppRefreshTask` whose timing iOS decides. Home shows the next paycheque, bills due in 14 days, the lowest projected cash, and the cost of a purchase in working time. Chronos switches between recorded daily cash (History) and the server forecast (Future), which includes recurring bills and explains changes since the last revision this device reviewed. Chronos graphs recorded daily cash. Multiverse compares a baseline and a proposed purchase or deposit using the Go scenario endpoint. Selecting an account in Wallet opens a historical statement comparison. The two previews leave financial records unchanged and require an API connection.

UI tests set `BARYA_FAKE_CALENDAR=1` to read synthetic events, because the simulator's calendar permission cannot be granted reliably, and `BARYA_SHARED_STATEMENT` to place a synthetic PDF in the App Group inbox as the Share Extension would. Both seams exist only in Debug builds.

The checkout's [cross-device runner](../../README.md#start-with-synthetic-data) supplies a private synthetic API to the Simulator and keeps a web workspace open while the native UI test makes an account. The optional UI suite skips when that isolated API is absent.
