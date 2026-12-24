-- Every table in the barya schema must force row-level security with the tenant policy, and plan
-- history tables must carry the revision trigger. New tables are covered without editing this file.
do $$
declare
    missing text;
begin
    select string_agg(c.relname, ', ') into missing
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'barya' and c.relkind = 'r'
        and (not c.relrowsecurity or not c.relforcerowsecurity
             or not exists (select 1 from pg_policy p where p.polrelid = c.oid and p.polname = 'tenant_scope'));
    if missing is not null then
        raise exception 'Tables without forced tenant RLS: %', missing;
    end if;

    select string_agg(c.relname, ', ') into missing
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'barya' and c.relkind = 'r'
        and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'valid_to')
        and not exists (select 1 from pg_trigger t where t.tgrelid = c.oid and t.tgname = 'at_current_revision');
    if missing is not null then
        raise exception 'Versioned tables without the revision trigger: %', missing;
    end if;

    -- On every versioned table the runtime role may only insert, read and set valid_to.
    select string_agg(c.relname || '.' || a.attname, ', ') into missing
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
    where n.nspname = 'barya' and c.relkind = 'r'
        and exists (select 1 from pg_attribute v where v.attrelid = c.oid and v.attname = 'valid_to')
        and a.attname <> 'valid_to' and has_column_privilege('barya_api', c.oid, a.attnum, 'update');
    if missing is not null then
        raise exception 'The runtime role can rewrite versioned history: %', missing;
    end if;
    -- Supabase Auth records are reachable only through the yes-or-no checks, and only by the runtime role.
    if has_function_privilege('public', 'barya.session_active(uuid, uuid)', 'execute')
        or has_function_privilege('public', 'barya.has_verified_factor(uuid)', 'execute')
        or not has_function_privilege('barya_api', 'barya.has_verified_factor(uuid)', 'execute') then
        raise exception 'The Supabase Auth checks have the wrong execute grants';
    end if;
    -- Operational state is reachable only through barya.take_token, never directly.
    if has_schema_privilege('barya_api', 'barya_ops', 'usage') then
        raise exception 'The runtime role can read operational state directly';
    end if;
    select string_agg(c.relname, ', ') into missing
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'barya' and c.relkind = 'r' and has_table_privilege('barya_api', c.oid, 'delete');
    if missing is not null then
        raise exception 'The runtime role can delete from: %', missing;
    end if;
    -- Erasure reaches each table through the owner's tenant-scoped policy, and only through barya.erase_wallet().
    select string_agg(c.relname, ', ') into missing
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'barya' and c.relkind = 'r'
        and not exists (select 1 from pg_policy p where p.polrelid = c.oid and p.polname = 'erasure_scope'
                        and p.polroles = array[c.relowner]);
    if missing is not null then
        raise exception 'Tables without the owner erasure policy: %', missing;
    end if;
    if has_function_privilege('public', 'barya.erase_wallet()', 'execute')
        or not has_function_privilege('barya_api', 'barya.erase_wallet()', 'execute')
        or not (select p.prosecdef from pg_proc p where p.oid = 'barya.erase_wallet()'::regprocedure) then
        raise exception 'barya.erase_wallet() has the wrong grants or security';
    end if;
end;
$$;

-- Recovery grants: reachable only through their functions, spent once, for their own address, before expiry.
do $$
declare
    a bytea := sha256('a'); b bytea := sha256('b'); first bytea := sha256('grant-1'); second bytea := sha256('grant-2');
begin
    if not has_function_privilege('barya_api', 'barya.issue_recovery_grant(bytea, bytea, integer)', 'execute')
        or not has_function_privilege('barya_api', 'barya.redeem_recovery_grant(bytea, bytea)', 'execute')
        or has_function_privilege('public', 'barya.redeem_recovery_grant(bytea, bytea)', 'execute') then
        raise exception 'The recovery grant functions have the wrong execute grants';
    end if;
    set local role barya_api;
    perform barya.issue_recovery_grant(first, a, 3600);
    if barya.redeem_recovery_grant(first, b) then raise exception 'A grant was spent for another address'; end if;
    if not barya.redeem_recovery_grant(first, a) then raise exception 'A grant was not spent for its address'; end if;
    if barya.redeem_recovery_grant(first, a) then raise exception 'A grant was spent twice'; end if;
    perform barya.issue_recovery_grant(first, a, 3600);
    perform barya.issue_recovery_grant(second, a, 3600);
    if not barya.redeem_recovery_grant(first, a) then raise exception 'An earlier grant was not spent'; end if;
    if barya.redeem_recovery_grant(second, a) then raise exception 'A reset left another grant for the address'; end if;
    begin
        perform barya.issue_recovery_grant(first, a, 0);
        raise exception 'A grant without a lifetime was accepted';
    exception when sqlstate '22023' then null;
    end;
    reset role;
end;
$$;
