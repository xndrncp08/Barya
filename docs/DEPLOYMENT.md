# Deployment

Nothing in this repository deploys itself. Every step below needs the owner's explicit authorization. Prepare and verify in **staging** first; production uses the same steps with separate projects, keys and secrets.

## Environments

| Environment | Web | API | Database and auth | Data |
| --- | --- | --- | --- | --- |
| Local | `next dev` / `next start` | `scripts/with-local-wallet.sh` | Disposable PostgreSQL, demo token | Synthetic only |
| Staging | Vercel preview project | Render service `barya-api-staging` | Separate Supabase project | Synthetic and owner test accounts |
| Production | Vercel production project | Render service `barya-api` | Separate Supabase project | Real |

Staging and production never share a database, Supabase project, secret key or proxy secret. Demo variables (`BARYA_DEMO_TOKEN`, `BARYA_ENABLE_DEMO`) are never set in hosted environments.

## Supabase

1. Create the project, and enable asymmetric JWT signing keys (the default for new projects). The API verifies access tokens locally against `/auth/v1/.well-known/jwks.json`.
2. Enable IP address forwarding (`security_sb_forwarded_for_enabled`) in Auth settings or through the Management API, and use a server-side `sb_secret_` API key for requests carrying `Sb-Forwarded-For`. [Supabase forwarding requirements](https://supabase.com/docs/guides/auth/rate-limits#ip-address-forwarding)
3. Apply migrations in filename order as the migration owner. Then record each applied file's SHA-256 in `supabase/migrations/applied.sha256` and commit it.
4. Create the runtime login and grants as described in [supabase/README.md](../supabase/README.md), including the `auth.sessions` grant for session checks.
5. Keep the `barya` and `barya_ops` schemas out of the Data API's exposed schemas.
6. Configure self-service accounts to match `supabase/config.toml`:
   - Allow email sign-ups with email confirmation required, and enable secure password change.
   - Set a minimum password length of 12, requiring lower-case, upper-case letters and digits.
   - Enable refresh-token rotation.
   - Set the Site URL to the web origin, and add `<origin>/auth/confirm` to the redirect allow list.
   - Install the confirmation and recovery templates from `supabase/templates/`. They link to `/auth/confirm` with a token hash, so verification runs through the API and never in the email client.
   - Use a custom SMTP provider, because the built-in sender is for testing only.
   - Review the hosted email and verification rate limits alongside the API's own per-address and per-recipient limits.
7. Configure account security to match `supabase/config.toml` and NIST SP 800-63B:
   - Enable TOTP multi-factor enrollment and verification.
   - Set the minimum password length to 15 with no character-class requirements.
   - Turn on leaked-password protection, which screens new passwords against known breaches.
   - Keep secure password change on.
   - Grant the runtime login read access to `auth.mfa_factors` (see `supabase/README.md`), so two-step enforcement reads factors from the database alongside the session check.
   - Decide who handles authenticator-loss requests: support verifies the account email and identity, then removes the factor with the Auth admin API.

## API (Render)

The staging Blueprint `render.yaml` builds `services/api/Dockerfile` with manual deploys. The health check is `/readyz`, which succeeds only when the database is reachable and the schema includes the newest migration's objects. A deploy that is ahead of its migration therefore never receives traffic. `/healthz` reports liveness.

| Variable | Purpose |
| --- | --- |
| `DATABASE_URL` | Runtime login with TLS (`sslmode=verify-full`) |
| `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY` | Auth endpoints and the public API key |
| `SUPABASE_SECRET_KEY` | Used only for token grants carrying `Sb-Forwarded-For` |
| `BARYA_PROXY_SECRET` | At least 32 random characters, shared with Vercel; signs the visitor address the web proxy forwards |
| `BARYA_TRUSTED_PROXY_HOPS` | Leave unset (0) for Render unless the ingress chain and the source networks for its proxies are both verified |
| `BARYA_TRUSTED_PROXY_CIDRS` | With a nonzero hop count, supply comma-separated CIDRs dedicated to trusted ingress. The TCP peer and each intervening proxy must belong to these networks |
| `BARYA_SESSION_CHECK` | `supabase`: reject signed-out sessions immediately (fails closed) |
| `BARYA_LOG_LEVEL` | `info` (default) or `debug` |

The API is stateless apart from PostgreSQL, so several instances can run at once:

- **Writes** serialize on each wallet's row lock and are idempotent by mutation ID.
- **Sign-in and refresh limits** are shared through `barya.take_token`. If storage is unavailable, token grants return HTTP 503 until the shared budget can be checked.
- **Sentinel's per-instance cache** is only an optimisation. Every evaluation checks the mutations since the cached revision, so a stale or missing cache never changes results.
- **Autopilot runs** are written as one idempotent revision and retried on conflict.

Strict session verification requires asymmetric signing keys and read access to the session columns. Readiness checks those grants. Sign-out revokes the current session with Supabase. Requests carrying a revoked session ID are rejected on every instance. Provider inactivity limits apply at refresh and can leave a session row present until then. [Supabase session lifecycle](https://supabase.com/docs/guides/auth/sessions)

There are no background workers: Autopilot and Sentinel run when a client asks.

Logs are JSON on stdout, with a request ID (`X-Request-ID`), route pattern, status and duration. They never include tokens, emails, amounts, descriptions or query strings.

The API is not called from browsers: the web app reaches it server-side through its own proxy, and the iOS app calls it directly. It therefore sends no CORS headers, and browsers cannot call it cross-origin.

## Web (Vercel)

Set the project root to `apps/web` and allow files outside the root directory.

| Variable | Purpose |
| --- | --- |
| `BARYA_API_URL` | The API origin (server-only) |
| `BARYA_PROXY_SECRET` | Same value as the API |
| `BARYA_SITE_URL` | Canonical public URL, if different from the deployment URL |

[Vercel](https://vercel.com/docs/headers/request-headers#x-forwarded-for) overwrites `X-Forwarded-For` and `X-Real-IP` at its edge, which is why the proxy may sign the visitor address it reads from them. On any platform that does not overwrite those headers, leave `BARYA_PROXY_SECRET` unset.

## iOS

Release builds require HTTPS, and read the API origin from the `BARYA_API_URL` build setting. TestFlight and App Store distribution need a paid developer team and separate authorization. Physical-device development builds are covered in [DEVICE_TESTING.md](DEVICE_TESTING.md).

## Releasing

1. Run the full verification in `AGENTS.md`. CI also runs `scripts/check-migrations.sh`.
2. Apply new migrations to staging. They must be additive: new columns nullable or defaulted, nothing dropped that the running API reads.
3. Deploy the API to staging, wait for `/readyz`, then deploy the web app.
4. Run the browser journeys and the device checklist against staging.
5. Repeat for production, in the same order. Native clients tolerate additive API fields, so the API always deploys before clients that depend on it.

## Rollback

- **API or web:** redeploy the previous Render or Vercel deployment. Because migrations are additive, the previous API version still runs against the newer schema.
- **Schema:** never edit or revert an applied migration. Write a new forward migration that restores the previous behaviour, and test it on staging first.
- **Data:** see backup and recovery below. The ledger is append-only, so a mistaken financial change is corrected with a reversal, not a restore.

## Backup and recovery

- **Supabase:** use daily backups, and point-in-time recovery where the plan includes it. Confirm the retention period for staging and production.
- **Off-platform copy:** before each production migration, take a logical backup with `pg_dump --format=custom --schema=barya --schema=barya_ops` as the migration owner. Store it encrypted, outside the repository.
- **Restore drill on staging:**
  1. Restore into a new database.
  2. Point a staging API at it.
  3. Confirm `/readyz` succeeds.
  4. Confirm a sample wallet's version and balances match the source.
- **Client caches after a restore:** a restore that rewinds wallet revisions leaves devices ahead of the server. They pause sync with "cursor ahead" and keep their drafts. Communicate a re-sync before reopening.

## Secret rotation

- **Proxy secret:** set the new `BARYA_PROXY_SECRET` on the API and the web app together. During the brief mismatch, proxied auth requests are limited per proxy address rather than per visitor; this affects no data.
- **Supabase secret key:** create a new secret key, deploy it to the API, then revoke the old key.
- **Database runtime password:** set a new password, update `DATABASE_URL`, redeploy, and confirm `/readyz`.
- **JWT signing keys:** rotate them in Supabase. The API refreshes its key set when it sees an unknown key ID (at most every 30 seconds), and otherwise every 10 minutes. After the local cache expires, verification requires a successful refresh. Allow for the additional 10-minute Supabase edge cache when introducing a standby key. [Supabase signing key caching](https://supabase.com/docs/guides/auth/signing-keys#public-key-discovery-and-caching)

## Known gaps before production

- A physical-device pass of `DEVICE_TESTING.md`.
- A staging restore drill.
- Hosted latency measurement.
- An external security review.
