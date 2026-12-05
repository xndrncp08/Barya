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

Work sets up an Alberta hourly job, records and removes shifts through the offline queue, and lists estimated paycheques calculated by the API. Chronos switches between recorded daily cash (History) and the server forecast (Future), which includes recurring bills and explains changes since the last revision this device reviewed. Chronos graphs recorded daily cash. Multiverse compares a baseline and a proposed purchase or deposit using the Go scenario endpoint. Selecting an account in Wallet opens a historical statement comparison. The two previews leave financial records unchanged and require an API connection.

The checkout's [cross-device runner](../../README.md#start-with-synthetic-data) supplies a private synthetic API to the Simulator and keeps a web workspace open while the native UI test makes an account. The optional UI suite skips when that isolated API is absent.
