-- Account erasure. The runtime role cannot delete anything, so the ledger and plan history stay append-only; erasing
-- an account is the one exception. barya.erase_wallet() deletes every row of the owner the transaction is scoped to
-- (barya.user_id, which the API sets for row-level security), so it can never reach another account.
--
-- The function runs as the migration owner. Forced row-level security applies to a table owner too, so each table
-- gains a policy giving the owner the same tenant scope the runtime role has. Where the owner bypasses row-level
-- security (a superuser locally), the explicit owner filter in every statement still applies.

do $$
declare
    relation text;
begin
    for relation in
        select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'barya' and c.relkind = 'r'
    loop
        execute format(
            'create policy erasure_scope on barya.%I to %I
             using (user_id = (select nullif(current_setting(%L, true), %L)::uuid))',
            relation, current_user, 'barya.user_id', ''
        );
    end loop;
end;
$$;

-- Returns the erased wallet's last revision, or 0 when the owner had no wallet.
create function barya.erase_wallet()
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := nullif(pg_catalog.current_setting('barya.user_id', true), '')::uuid;
    relation text;
    erased bigint;
begin
    if owner_id is null then
        raise exception 'erasure needs a scoped owner' using errcode = '42501';
    end if;
    -- Waits for a mutation in flight, which holds this row, so erasure never interleaves with a write.
    perform 1 from barya.wallet_state w where w.user_id = owner_id for update;
    -- Plan, reconciliation, scenario, settings and goal rows reference only the four core tables, so they go first.
    for relation in
        select c.relname from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'barya' and c.relkind = 'r' and c.relname not in ('wallet_state', 'mutations', 'accounts', 'journal')
    loop
        execute pg_catalog.format('delete from barya.%I where user_id = $1', relation) using owner_id;
    end loop;
    delete from barya.journal j where j.user_id = owner_id;
    delete from barya.accounts a where a.user_id = owner_id;
    delete from barya.mutations m where m.user_id = owner_id;
    delete from barya.wallet_state w where w.user_id = owner_id returning w.version into erased;
    return coalesce(erased, 0);
end;
$$;

revoke all on function barya.erase_wallet() from public;
grant execute on function barya.erase_wallet() to barya_api;
