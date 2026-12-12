# Staging checklist

Ordered steps to bring up hosted staging. **Automated** steps run from this repository and change nothing hosted. **Approval** steps change a hosted account, may incur charges or publish something, and need the owner's explicit go-ahead each time. [DEPLOYMENT.md](DEPLOYMENT.md) explains each setting.

Hosted inventory on 2026-12-11 (read-only): no Barya project exists on Supabase, Render or Vercel. The Supabase organisation has one active and one paused project from other work, and the Render workspace has seven unrelated services.

## 1. Before anything hosted (automated)

| Step | Command | Status |
| --- | --- | --- |
| Web checks, unit tests, build | `npm run check && npm test && npm run build` | Passing |
| Migrations, RLS policy tests, Go race and database suite | `supabase/tests/local-postgres.sh` | Passing |
| Staging rehearsal on local Supabase: migrations as `postgres`, runtime login without `auth` grants, API in hosted mode until `/readyz`, ES256 verification, revocation, two-step enforcement, rate limits | `scripts/rehearse-staging.sh` | Passing |
| Auth journeys on local Supabase (web) | `BARYA_LOCAL_AUTH=supabase scripts/with-local-wallet.sh npx playwright test tests/auth.spec.ts` (from `apps/web`, with `.barya-local/supabase.env` loaded) | Passing |
| Auth and email-link journeys on local Supabase (iOS simulator) | `WalletUITests` account, two-step and email-link tests | Passing |

## 2. Supabase staging project (approval)

1. Create `barya-staging`. The free plan allows two active projects per organisation, one of which is in use. Free projects pause after a week without activity.
2. Auth settings:
   - email sign-up with confirmation required, secure password change and refresh-token rotation
   - minimum password length 15 with no character classes
   - TOTP enrollment and verification
   - asymmetric (ES256) signing keys, the default for new projects
   - IP address forwarding (`security_sb_forwarded_for_enabled`)
3. Leaked-password protection needs the Pro plan or above, which is a charge. Without it, the API still rejects common, sequential and personal passwords.
4. Site URL is the staging web origin, and `<origin>/auth/confirm` goes in the redirect allow list.
5. Email:
   - Install the five templates in `supabase/templates/` with the subjects in `config.toml`, and turn on the password-changed and authenticator added and removed notifications.
   - Configure custom SMTP. This needs a provider account and a sending domain with SPF, DKIM and DMARC.
6. Keep `barya` and `barya_ops` out of the Data API's exposed schemas.
7. Apply the seven migrations in filename order as `postgres`, then record their SHA-256 in `supabase/migrations/applied.sha256` and commit it. After this they are immutable.
8. Create the runtime login with a generated password: `create role barya_runtime login noinherit password '…'; grant barya_api to barya_runtime;`. No `auth` grants are needed.

## 3. API on Render (approval)

1. Create the service from `render.yaml` (free plan, manual deploys). Free instances sleep after 15 minutes idle and take up to a minute to wake.
2. Set the secrets in Render:
   - `DATABASE_URL` (runtime login, `sslmode=verify-full`)
   - `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY` and `SUPABASE_SECRET_KEY`
   - `BARYA_PROXY_SECRET`: 32 or more random characters, shared with Vercel
3. Deploy, then wait for `/readyz`.

## 4. Web on Vercel (approval)

1. Create the project with root `apps/web`, and allow files outside the root. The Hobby plan is for non-commercial use, so production needs Pro.
2. Set `BARYA_API_URL`, `BARYA_PROXY_SECRET` and `BARYA_SITE_URL`.
3. Set `BARYA_IOS_APP_IDS` once a paid developer team signs the iOS build.
4. Deploy, then point the Supabase Site URL at the deployment if it changed.

## 5. Verify staging

| Step | Kind | How |
| --- | --- | --- |
| Readiness, refusal without a session, no CORS, proxy origin check, security headers including HSTS, app-site association | Automated, read-only | `scripts/check-staging.sh https://<api> https://<web>` |
| Sign-up, confirmation, reset, two-step verification and sign-out everywhere in a browser, with real email | Manual | The web auth journeys by hand, with an owner test account |
| Physical iPhone against staging, including email links and AutoFill | Manual | `scripts/configure-device-staging.sh`, then the staging table in [DEVICE_TESTING.md](DEVICE_TESTING.md) |
| Client addresses on Render | Manual | Inspect the forwarded-address chain on staging. Until hops and proxy networks are verified, direct iOS requests share one per-address sign-in budget |
| Restore drill | Approval | [DEPLOYMENT.md](DEPLOYMENT.md#backup-and-recovery) |

## Blockers

- **Accounts and charges:** creating the three hosted projects needs approval. Leaked-password protection needs a paid Supabase plan, and production-grade hosting needs paid Render and Vercel plans.
- **Email:** custom SMTP needs a provider account and a sending domain the owner controls. Without it, Supabase's built-in sender is limited to a few emails an hour, for testing only.
- **Universal links:** these need a paid Apple developer team. A Personal Team cannot use associated domains, so email links then open in Safari.
- **Client addresses:** the Render forwarded-address chain is unverified; see section 5.
- **Physical device:** no physical-device pass has been done yet.
