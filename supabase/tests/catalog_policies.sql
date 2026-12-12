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
end;
$$;
