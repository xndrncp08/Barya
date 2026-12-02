begin;

set local role barya_api;
select set_config('barya.user_id', 'c78fff0d-8687-4895-b2d3-495655e556fc', true);
insert into barya.wallet_state (user_id) values ('c78fff0d-8687-4895-b2d3-495655e556fc');
insert into barya.accounts (user_id, id, name, kind, currency)
values ('c78fff0d-8687-4895-b2d3-495655e556fc', '8f771029-7790-4f2f-95c1-320037b3a1ca', 'First', 'cash', 'CAD');

select set_config('barya.user_id', '', true);
do $$
begin
    if exists (select 1 from barya.accounts) then
        raise exception 'RLS exposed an account with an empty tenant context';
    end if;
end;
$$;

select set_config('barya.user_id', 'df667d00-56c0-4349-95fe-4c74ed167cf0', true);
insert into barya.wallet_state (user_id) values ('df667d00-56c0-4349-95fe-4c74ed167cf0');
insert into barya.accounts (user_id, id, name, kind, currency)
values ('df667d00-56c0-4349-95fe-4c74ed167cf0', '6a664b75-7351-472f-97ef-5b49b21e003f', 'Second', 'cash', 'CAD');
insert into barya.mutations (user_id, id, version, request_digest, kind)
values (
    'df667d00-56c0-4349-95fe-4c74ed167cf0', '33a3b73f-02de-4cc0-8800-2433bf83998d', 1,
    decode(repeat('00', 32), 'hex'), 'transfer'
);

do $$
begin
    if (select array_agg(name) from barya.accounts) is distinct from array['Second'] then
        raise exception 'RLS exposed accounts from another tenant';
    end if;
    begin
        insert into barya.accounts (user_id, name, kind, currency)
        values ('c78fff0d-8687-4895-b2d3-495655e556fc', 'Incorrect tenant', 'cash', 'CAD');
        raise exception 'RLS allowed an account insertion across tenants';
    exception when insufficient_privilege then
        null;
    end;
    begin
        insert into barya.journal (
            user_id, id, kind, description, effective_on, currency, amount_minor, debit_id, credit_id, display_account_id
        ) values (
            'df667d00-56c0-4349-95fe-4c74ed167cf0', '33a3b73f-02de-4cc0-8800-2433bf83998d', 'transfer',
            'Cross-tenant transaction', date '2026-03-08', 'CAD', 10,
            '8f771029-7790-4f2f-95c1-320037b3a1ca', '6a664b75-7351-472f-97ef-5b49b21e003f', '6a664b75-7351-472f-97ef-5b49b21e003f'
        );
        raise exception 'A journal posting accepted another tenant’s account';
    exception when foreign_key_violation then
        null;
    end;
    begin
        delete from barya.journal;
        raise exception 'The runtime role can delete journal entries';
    exception when insufficient_privilege then
        null;
    end;
    begin
        update barya.journal set amount_minor = 20;
        raise exception 'The runtime role can rewrite journal entries';
    exception when insufficient_privilege then
        null;
    end;
end;
$$;

rollback;
