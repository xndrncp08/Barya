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

    if has_table_privilege('barya_api', 'barya.pay_statements', 'delete')
        or has_column_privilege('barya_api', 'barya.pay_statements', 'figures', 'update')
        or has_column_privilege('barya_api', 'barya.paycheque_links', 'entry_ids', 'update') then
        raise exception 'The runtime role can rewrite reconciliation history';
    end if;
end;
$$;
