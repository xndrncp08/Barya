# Testing on a physical iPhone

Barya builds for a physical iPhone with a free Apple Personal Team or a paid developer team. Development builds reach a synthetic API on your Mac over Wi-Fi. They never connect to real financial accounts.

## One-time setup

1. **Xcode.** In Xcode > Settings > Accounts, sign in with your Apple ID. Note the team ID shown for your team (for example `ZQB363653C`).
2. **iPhone.**
   - Connect it by cable, or pair it over Wi-Fi in Xcode > Window > Devices and Simulators.
   - Enable Settings > Privacy & Security > Developer Mode, and restart when asked.
3. **Network.** Put the iPhone and the Mac on the same Wi-Fi network.

## Run a development build

1. From the repository root, start the synthetic API and write your local iOS settings:

   ```sh
   BARYA_TEAM=<team ID> BARYA_BUNDLE_PREFIX=com.<yourname>.barya scripts/with-device-wallet.sh
   ```

   - The script serves a fictional wallet on your Mac's Wi-Fi address. It writes `apps/ios/Signing.local.xcconfig` (untracked) with your team, bundle prefix, API address and a fresh local token.
   - Leave it running. Stopping it puts back the settings it replaced.
   - Xcode refuses a build for an iPhone while its local server is not running, so an old address cannot reach the phone.
   - The bundle prefix must be unique to your team. A Personal Team cannot register `com.barya.ios`.
2. Open `apps/ios/Barya.xcodeproj`, choose the **Barya** scheme and your iPhone as the destination, and press Run.

   Or, from the terminal:

   ```sh
   xcodebuild -project apps/ios/Barya.xcodeproj -scheme Barya -destination 'id=<device UDID>' -allowProvisioningUpdates -derivedDataPath .barya-local/device-build build
   xcrun devicectl device install app --device <device UDID> .barya-local/device-build/Build/Products/Debug-iphoneos/Barya.app
   ```

   `xcrun devicectl list devices` shows the UDID.
3. On the first install, open Settings > General > VPN & Device Management, choose your developer certificate, and tap **Trust**. The first launch also asks to allow Barya to find devices on your local network; allow it so the app can reach your Mac.

## Test against hosted staging

Once staging is deployed (see [STAGING.md](STAGING.md)), the iPhone talks to it directly. Nothing runs on the Mac and the phone needs no shared Wi-Fi.

1. Write the staging settings, replacing any local ones:

   ```sh
   BARYA_TEAM=<team ID> BARYA_BUNDLE_PREFIX=com.<yourname>.barya \
   BARYA_STAGING_API=https://<staging API host> BARYA_STAGING_WEB=https://<staging web host> \
   BARYA_LINKS=1 scripts/configure-device-staging.sh
   ```

   - Only HTTPS origins are accepted.
   - Leave out `BARYA_LINKS=1` with a Personal Team, which cannot use associated domains. Email links then open the web app in Safari, which works the same way.
2. With `BARYA_LINKS=1`, set `BARYA_IOS_APP_IDS=<team ID>.<bundle prefix>` on the staging web project (the script prints it). Run `BARYA_IOS_APP_IDS=<team ID>.<bundle prefix> scripts/check-staging.sh "$BARYA_STAGING_API" "$BARYA_STAGING_WEB"` with the same values. Normal builds use Apple's CDN. To test the origin directly, also set `BARYA_LINK_DEVELOPER=1` when generating the Debug configuration and enable Settings > Developer > Associated Domains Development on the iPhone. Reinstall after changing entitlements. Verify both mail links from Mail, then confirm an unrelated URL stays in Safari.
3. Build and run as above. Create an account in the app with an address you can read on the phone. Use only synthetic money data.

| Area | What to do | Expected |
| --- | --- | --- |
| Email confirmation link | Create an account, open the email in Mail and tap the button | Barya opens to "Confirm your email". After you confirm, it shows the address and opens the wallet. |
| Password reset link | Forgot password, then tap the emailed link | Barya opens to "Reset your password". It asks for the authenticator code when two-step verification is on, then a new password, then signs out every device. |
| Two-step verification | Settings > Security > Set up authenticator app > Add to Passwords | Passwords stores the code. Signing in again asks for it, and AutoFill offers it. |
| Password AutoFill | Sign in, choose to save the password | The password is saved for the staging web host and offered on the web sign-in too. |
| Security notifications | Change the password; add and remove an authenticator | Branded notification emails arrive for each change. |
| Sessions | Security > Sign out everywhere | The web workspace signs out at its next request, and the app returns to sign-in. |
| Cold start | Leave staging idle for 20 minutes, then open the app signed out | "Waking the server" appears after two seconds and clears by itself. Signing in meanwhile waits, then sends the password once. |
| Offline | Airplane Mode, then open the app signed out | "You’re offline" with Try again. No password is sent, and the one typed stays in the form. |

### When the app cannot connect

The sign-in screen names the cause: offline, not secure, too slow, unreachable, or a local test server that is not answering. For detail, start the app with its log in the terminal:

```sh
xcrun devicectl device process launch --console --terminate-existing --environment-variables '{"OS_ACTIVITY_DT_MODE":"YES"}' \
  --device <device UDID> <bundle prefix> | grep '\[network\]'
```

Each line has an endpoint path, a status or system error code, and a duration. Emails, passwords, codes, tokens and response bodies are never logged. `BaryaAPIURL` in the built app's `Info.plist` is the server that build uses.

## Personal Team limits

- Provisioning profiles expire after 7 days. Run again from Xcode to renew.
- A Personal Team can register only a few App IDs per week.
- Push notifications are unavailable, and App Intents run through Shortcuts without the Siri capability.
- App Groups work, which the widgets and the Share Extension require.

## Device checklist

Record each result as passed, failed or not tested, with the iOS version and device model.

| Area | What to do | Expected |
| --- | --- | --- |
| Authentication | Launch with the synthetic API running | Sample wallet opens and Settings shows Synced |
| Face ID | Sign in, choose Turn on Face ID (or Settings > Security > Face ID), leave Barya and return | The lock screen asks for Face ID at once; the app switcher shows only the Orbit. Cancelling keeps the wallet hidden; Sign in with password asks for the code when two-step verification is on |
| Face ID change | Add an alternate appearance in iOS Settings, then open Barya | Barya asks for the password again and offers Face ID after sign-in |
| Calendar permission | Work > Import calendar | System prompt for full calendar access, with Barya's explanation |
| Calendar selection and import | Choose a calendar holding test shifts (for example a calendar subscription fed by your Dayforce schedule), then import | Preview lists the shifts; the import creates them; the web workspace shows them after sync |
| Shift updates | Move or delete one test event in Calendar, then reopen Barya | The changed shift updates. The deleted one is retired only after a complete, authorized read |
| Live Activity | Work > Start session | The Lock Screen activity shows elapsed time, progress and estimated gross |
| Dynamic Island | Start a session, go to the Home Screen | Compact and expanded presentations |
| Lock Screen privacy | Settings > Hide amounts on the Lock Screen | Activity and widgets show time and progress only |
| Widgets | Add Barya widgets; change a shift; reopen the app | Widgets refresh after sync |
| Shortcuts | Shortcuts > Barya actions: log an expense, start or end a session, summary | Each action runs, with a confirmation before writing |
| Share Extension | Share a PDF from Files to Barya | Barya opens the statement review |
| Scanning | Statement import > image or camera | Text is extracted on the device; low-confidence fields are flagged |
| Background refresh | Leave the app in the background for several hours | Calendar refresh runs when iOS allows (timing is not guaranteed) |
| Offline changes | Airplane Mode, add an expense, quit the app, reconnect, relaunch | The change persists, syncs once, and appears on the web |
| Termination | Force-quit during a work session, relaunch | The session resumes or ends correctly |
| Cross-device | Change something on the web workspace | The iPhone shows it after its next foreground sync |

Development builds trust a plain-HTTP API only on loopback or private network addresses. Release builds require HTTPS.
