# Staging

Hosted staging was created on 2026-12-12, on free plans only. **Automated** steps run from this repository. **Manual** steps need a dashboard, credentials or the owner's approval. [DEPLOYMENT.md](DEPLOYMENT.md) explains each setting.

## Live services

| Part | Where | Identifier | Plan |
| --- | --- | --- | --- |
| Web | https://barya-staging.vercel.app | Vercel project `barya-staging` (`prj_JcC9rORUFEBIMLklT5eSeL0XnF5p`), root `apps/web`, function region `iad1` | Hobby, $0 |
| API | https://barya-api-staging.onrender.com | Render service `barya-api-staging` (`srv-dceaoiqfngtc73cernj0`), Docker from `services/api`, branch `feat/barya-foundation`, manual deploys, Virginia | Free, $0 |
| Database and Auth | https://krkrrfwyklyardzysbwz.supabase.co | Supabase project `barya-staging` (`krkrrfwyklyardzysbwz`), `us-east-1`, session pooler `aws-2-us-east-1.pooler.supabase.com:5432` | Free, $0 (the organisation's second active free project) |

Secrets live only in the provider settings and in the untracked `.barya-local/staging/secrets.env` on the owner's Mac. The runtime password reached Supabase only as a SCRAM verifier, and the proxy secret reached Vercel through stdin.

## What was set up (automated)

1. **Migrations:** all nine, applied in order as `postgres`. Each applied text matches its file (MD5 compared on the server), and the SHA-256 values are recorded in `supabase/migrations/applied.sha256`.
2. **Runtime login:** `barya_runtime` (login, noinherit, no superuser or RLS bypass), granted `barya_api`, with no `auth` grants.
3. **Render service:**
   - `DATABASE_URL` points at the session pooler, with `verify-full` against Supabase's root CA (secret file `supabase-ca.crt`).
   - `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` are set.
   - `BARYA_PROXY_SECRET`, `BARYA_SESSION_CHECK=supabase`, and trusted proxy hops 3 with the CIDRs in `render.yaml`.
   - `BARYA_WEB_URL=https://barya-staging.vercel.app`, where reset links return with their single-use grant.
4. **Vercel project:** `BARYA_API_URL` and `BARYA_PROXY_SECRET`, marked sensitive. `BARYA_IOS_APP_IDS` is unset, so email links open in Safari, which works with a free Apple account.

## Current release (2026-12-13)

Commit `ceb4fd0` is live on both services. The API deployed first (Render `dep-dcfebveq1p3s73ddt6ug`), then the web app (Vercel `dpl_AKZimsECVhK4uisTQtoMGkMXQxwn`). It needed no migration: the eight stored SQL texts match the repository files. Later commits that change only documentation are not deployed.

| Check on the public URLs | Result |
| --- | --- |
| `scripts/check-staging.sh` | Pass |
| `scripts/smoke-staging.mjs`: ES256 sign-in, two-way sync, tenant isolation (cross-tenant write gets 404), two-step enforcement, sign-out and sign-out everywhere | Pass |
| `scripts/smoke-staging.mjs --rate-limit` | Pass. Direct `401 401 429`, proxy `401 429`. Earlier sign-ins had used part of the shared per-address budget |
| Chromium, signed in with a synthetic wallet: Goals, Gravity (a $123.45 what-if), Flight Plan ($50.00 deadline gap), Black Box, Pulse and Replay (exact $81.43 and $208.17 changes) | Pass, with the wallet version unchanged |
| iOS simulator build using the hosted API over HTTPS: sign in and see a web-created account | Pass (`testHostedStagingSignInSeesWebChanges`) |

Liftoff recheck on 2026-12-13 confirmed the live Render commit, the Vercel alias, API readiness, unauthenticated Replay rejection (401) and the authenticated sync, isolation, MFA and revocation checks. At 390 × 844 with Reduce Motion, WebKit saved and reloaded a $100 goal. Gravity showed $48.77 available after a hypothetical $201.23 purchase against $250 cash. All tools reached Pulse, Flight Plan, Black Box and Replay. Replay labelled the 30-day value as a reconstructed estimate. Both disposable users, their wallets and journal entries were removed and checked for absence.

To roll back, redeploy `df3fe9f` on Render and promote Vercel `dpl_BC7G88Zii2GmM1bd7vSWKTQCeXR9`. Both releases use the same schema.

## Integrated release (2026-12-12)

Commit `df3fe9f` deployed to Render (`dep-dcee75k9v7es73apdacg`) and the dedicated Vercel staging project (`dpl_BC7G88Zii2GmM1bd7vSWKTQCeXR9`). Supabase recorded `savings_goals` as version `20261212060204`. All eight stored SQL texts match the local files after trimming trailing whitespace. The goals table forces tenant isolation. The API role can close revisions but cannot update definitions or delete rows.

Readiness, origin and header checks, two-way sync, isolation, two-step enforcement and session revocation passed on the public staging URLs. Mobile WebKit signed in, saved a $100 goal and loaded its projection after refresh. Against $250 cash, a hypothetical $201.23 purchase left $48.77 available for the goal. There was no purchase mutation. The two disposable users and their synthetic wallets were removed and checked afterwards.

## Verification on staging (2026-12-12)

| Check | Result |
| --- | --- |
| `/readyz`: database through the pooler with full TLS verification, newest schema, both auth checks as the runtime login | Pass |
| `scripts/check-staging.sh`: refusal without a session, no CORS, proxy origin check, CSP, HSTS and other headers | Pass (association file intentionally absent) |
| `scripts/smoke-staging.mjs`: ES256 sign-in, two-way sync between the web proxy and the direct API, tenant isolation (a cross-tenant write gets 404), two-step enforcement on both paths, sign-out and sign-out everywhere | Pass |
| `scripts/smoke-staging.mjs --rate-limit`: per-client limits with forged `X-Forwarded-For`, through both paths | Pass. Direct: `401 ×5, 429` despite a different forged header on every attempt. Proxy: `401 ×4, 429`, sharing the visitor's per-address budget |
| iOS simulator build using the hosted API over HTTPS: sign in and see a web-created account | Pass (`testHostedStagingSignInSeesWebChanges`) |
| Cold start after 17 idle minutes | 13.1 s for the first request (through the web health route), then 0.28 s. Beyond the iOS 12 s and proxy 8 s timeouts, which is why both sign-in screens wake the API as they open |

Test accounts were disposable `@barya.test` users created directly in `auth.users`, because Supabase's default sender only delivers to team members. They were deleted with their synthetic data afterwards, leaving no users, wallets or journal rows.

## Manual steps

### Supabase Auth settings (dashboard, project `barya-staging`)

1. **Authentication > URL Configuration:**
   - Site URL `https://barya-staging.vercel.app`
   - Redirect URLs: add `https://barya-staging.vercel.app/auth/confirm`
2. **Authentication > Sign In / Providers > Email:**
   - Confirm email: on
   - Secure password change: on
   - Minimum password length: 15
   - Password requirements: none

   Leaked-password protection needs the Pro plan, so leave it off. The API still rejects common, sequential and personal passwords.
3. **Authentication > Multi-Factor:** confirm that TOTP (App Authenticator) is enabled; it is on by default.
4. **Authentication > Emails > Templates** (Supabase allows template edits only once custom SMTP is set up; until then the default templates send `{{ .ConfirmationURL }}` links, which Supabase verifies itself before returning to the Site URL with the session in the address fragment. Barya's home page passes that fragment to `/auth/confirm`, which signs in. A reset Barya requests returns to `/auth/confirm` with a single-use grant; the API accepts the session for a reset only by spending that grant for the same address, then asks for the new password and the authenticator code. Both kinds of link work; the branded ones avoid the extra hop):
   - "Confirm signup": subject `Confirm your Barya account`, body from `supabase/templates/confirmation.html`
   - "Reset password": subject `Reset your Barya password`, body from `supabase/templates/recovery.html`
5. **Authentication > Emails > Security notifications** (if the plan offers them): turn on "password changed", "MFA factor enrolled" and "MFA factor unenrolled", with the matching templates and the subjects in `supabase/config.toml`.
6. **Project Settings > API Keys:**
   - Create a secret key.
   - In Render (`barya-api-staging` > Environment), add `SUPABASE_SECRET_KEY` with that value, then choose **Save, rebuild and deploy**.
   - Then turn on IP forwarding with an access token from https://supabase.com/dashboard/account/tokens:

     ```sh
     curl -X PATCH "https://api.supabase.com/v1/projects/krkrrfwyklyardzysbwz/config/auth" \
       -H "Authorization: Bearer $SUPABASE_ACCESS_TOKEN" -H "Content-Type: application/json" \
       -d '{"security_sb_forwarded_for_enabled": true}'
     ```

   Until then, Supabase rate-limits sign-ins by Render's outbound address rather than by visitor.
7. **Email delivery:** without custom SMTP, only addresses on the Supabase organisation's team receive emails. Real sign-up and reset can be tested with the owner's address. For everyone else, add SMTP (Authentication > Emails > SMTP Settings); that needs a provider account and a sending domain with SPF, DKIM and DMARC.

### Owner's end-to-end check with real email (after the steps above)

1. Open https://barya-staging.vercel.app/workspace#create-account and create an account with your team email address.
2. Confirm from the email, which opens in Safari on an iPhone, then sign in.
3. Turn on two-step verification in Security.
4. Request a password reset and check that the reset asks for the code.

## iPhone (free Apple account, no local servers)

1. From the repository root:

   ```sh
   BARYA_TEAM=<team ID> BARYA_BUNDLE_PREFIX=com.<yourname>.barya \
   BARYA_STAGING_API=https://barya-api-staging.onrender.com BARYA_STAGING_WEB=https://barya-staging.vercel.app \
   scripts/configure-device-staging.sh
   ```

   This replaces `apps/ios/Signing.local.xcconfig`. `scripts/with-device-wallet.sh` switches to the local synthetic API while it runs, then puts these settings back.
2. Connect the iPhone and turn on Developer Mode. In Xcode, open `apps/ios/Barya.xcodeproj`, choose the **Barya** scheme and the iPhone, and press Run.
3. On the first install, trust the certificate in Settings > General > VPN & Device Management.
4. Sign in with an account confirmed through the web. Email links open in Safari; universal links need a paid team and `BARYA_IOS_APP_IDS`.
5. After 15 idle minutes Render needs about 13 seconds to wake. The sign-in screen starts that as it opens, shows "Waking the server", and holds the password until the server answers. A signed-in app shows the same status in place of "Offline" until the server answers.
6. Sign in, then choose **Turn on Face ID**, or use Settings > Security > Face ID later.

Personal Team builds expire after 7 days; run again from Xcode to renew.

## Known limits

- **Render:** free instances sleep after 15 idle minutes. The workspace shares 750 free instance hours a month across all its free services.
- **Supabase:** free projects pause after a week without activity. Restore them from the dashboard.
- **Vercel:** Hobby is for non-commercial use, so production needs Pro.
- **Debug logging:** debug logs record client addresses. Staging ran at debug level only for the forwarded-address investigation and was then returned to `info`.
