# Wallet database

The Go API reads and writes the private `barya` schema using a dedicated PostgreSQL login. The migration creates the `barya_api` permission role. Provision the runtime login with a unique password in your database console and grant it `barya_api`. Keep the runtime login separate from the migration owner and avoid superuser, bypass-RLS and service-role privileges.

```sql
create role barya_runtime login noinherit;
grant barya_api to barya_runtime;
```

To reject signed-out or revoked sessions before their access tokens expire, set `BARYA_SESSION_CHECK=supabase` on the API. The runtime then asks the database whether each session still exists and whether the account has a verified authenticator. It uses `barya.session_active` and `barya.has_verified_factor` from the `auth_checks` migration, which each answer yes or no for one user. These security-definer functions belong to the migration owner, who can read `auth.sessions` and `auth.mfa_factors` on Supabase but cannot grant the `auth` schema to another role. The runtime login therefore needs no grants on `auth`, and `/readyz` fails until both checks answer. With the check enabled, a session that cannot be confirmed is refused (the API fails closed). Without it, each request from a session below assurance level 2 asks Supabase Auth for the account's factors.

Use your provider's secure credential configuration to set the runtime password and provide that connection string as `DATABASE_URL`. Use TLS with certificate verification for hosted connections. The migration owner must have permission to create roles.

The runtime attaches the verified Supabase user UUID to each database transaction using `SET LOCAL ROLE` and a transaction-local setting. Forced row policies enforce user scope. Composite foreign keys prevent a journal from referring to another user's accounts, even if account IDs match across tenants. Browser and native clients use the Go API for ledger access.

Each journal record stores its debit and credit legs at the same absolute minor-unit amount. The signed display amount preserves opening-balance direction. All supported currencies use cents. The runtime role can append accounts, mutation receipts and journal entries. A reversal adds a journal entry with the original debit and credit accounts exchanged. The per-wallet version orders accepted mutations, including entries sharing a civil date.

Run `supabase/tests/local-postgres.sh` from the repository root to initialize a disposable PostgreSQL instance, run the tenant policy assertions and exercise the API integration suite. The script needs PostgreSQL client and server tools plus Go on `PATH`.

The migration is provider-independent and the isolated tests use stock PostgreSQL. A hosted Supabase project still needs staging verification of role provisioning, connectivity and Auth before production use.

The scenario preview reads a repeatable wallet snapshot. Its opening balance sums posted cash, chequing and savings effects in the requested currency through the anchor date or UTC today, whichever is earlier. Credit accounts and later real transactions are excluded. Each hypothetical branch starts from the same opening balance and produces points from the next date through the horizon. Shortfalls and minimum balances describe those projected days. Preview requests never write accounts, journal entries, versions or assumptions.

The reconciliation preview compares an account's signed statement balance with posted debit and credit effects through the statement date, including both sides of transfers and any reversals effective on that date. The difference is the statement balance minus the ledger balance, so negative credit balances represent debt. The API rejects future statement dates and includes the wallet version from the same read-only snapshot. Previewing a statement leaves no ledger or reconciliation record.

The wallet feed reads a bounded mutation range in one read-only repeatable snapshot. Existing journal debit and credit indexes support account balance lookups at the page revision. New accounts with zero opening balances come from account-creation mutations. The feed uses existing private records and requires no migration.

## Migration policy

Apply migrations in filename order. A migration applied to any persistent environment (staging or production) is immutable. Record its SHA-256 in `migrations/applied.sha256` when it is applied; `scripts/check-migrations.sh` (run in CI) then fails if it changes. Schema changes after that point go in new migrations. Until a persistent environment exists, migrations have run only in disposable databases. The 2026-12-04 and 2026-12-05 migrations were amended in that period.
