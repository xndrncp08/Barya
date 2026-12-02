# Wallet database

The Go API reads and writes the private `barya` schema using a dedicated PostgreSQL login. The migration creates the `barya_api` permission role. Provision the runtime login with a unique password in your database console and grant it `barya_api`. Keep the runtime login separate from the migration owner and avoid superuser, bypass-RLS and service-role privileges.

```sql
create role barya_runtime login noinherit;
grant barya_api to barya_runtime;
```

Use your provider's secure credential configuration to set the runtime password and provide that connection string as `DATABASE_URL`. Use TLS with certificate verification for hosted connections. The migration owner must have permission to create roles.

The runtime attaches the verified Supabase user UUID to each database transaction using `SET LOCAL ROLE` and a transaction-local setting. Forced row policies enforce user scope. Composite foreign keys prevent a journal from referring to another user's accounts, even if account IDs match across tenants. Browser and native clients use the Go API for ledger access.

Each journal record stores its debit and credit legs at the same absolute minor-unit amount. The signed display amount preserves opening-balance direction. All supported currencies use cents. The runtime role can append accounts, mutation receipts and journal entries. A reversal adds a journal entry with the original debit and credit accounts exchanged. The per-wallet version orders accepted mutations, including entries sharing a civil date.

Run `supabase/tests/local-postgres.sh` from the repository root to initialize a disposable PostgreSQL instance, run the tenant policy assertions and exercise the API integration suite. The script needs PostgreSQL client and server tools plus Go on `PATH`.

The migration is provider-independent and the isolated tests use stock PostgreSQL. A hosted Supabase project still needs staging verification of role provisioning, connectivity and Auth before production use.
