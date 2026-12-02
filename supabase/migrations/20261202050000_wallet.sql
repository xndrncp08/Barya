do $$
begin
    if not exists (select from pg_catalog.pg_roles where rolname = 'barya_api') then
        create role barya_api nologin noinherit;
    end if;
end;
$$;

create schema barya;
revoke all on schema barya from public;
grant usage on schema barya to barya_api;

create table barya.wallet_state (
    user_id uuid primary key,
    version bigint not null default 0 check (version between 0 and 9007199254740991)
);

create table barya.accounts (
    user_id uuid not null references barya.wallet_state (user_id),
    id uuid not null default gen_random_uuid(),
    name text not null check (char_length(name) between 1 and 80),
    kind text not null check (
        kind in ('cash', 'chequing', 'savings', 'credit', 'income', 'expense', 'equity')
    ),
    currency text not null check (currency in ('CAD', 'USD', 'EUR', 'GBP', 'PHP')),
    created_at timestamptz not null default transaction_timestamp(),
    primary key (user_id, id),
    unique (user_id, id, currency)
);

create unique index accounts_offset_key on barya.accounts (user_id, kind, currency)
where kind in ('income', 'expense', 'equity');

create table barya.mutations (
    user_id uuid not null references barya.wallet_state (user_id),
    id uuid not null,
    version bigint not null check (version between 1 and 9007199254740991),
    request_digest bytea not null check (octet_length(request_digest) = 32),
    kind text not null check (kind in ('account', 'expense', 'income', 'transfer', 'reverse')),
    submitted_at timestamptz not null default transaction_timestamp(),
    primary key (user_id, id),
    unique (user_id, version)
);

-- A journal row represents two equal and opposite postings by construction.
create table barya.journal (
    user_id uuid not null,
    id uuid not null,
    kind text not null check (kind in ('opening', 'expense', 'income', 'transfer', 'reversal')),
    description text not null check (char_length(description) between 1 and 160),
    effective_on date not null check (effective_on between date '0001-01-01' and date '9999-12-31'),
    currency text not null,
    amount_minor bigint not null check (amount_minor between -99999999999999 and 99999999999999 and amount_minor <> 0),
    debit_id uuid not null,
    credit_id uuid not null,
    display_account_id uuid not null,
    reversal_of uuid,
    rule_version smallint not null default 1 check (rule_version = 1),
    primary key (user_id, id),
    foreign key (user_id, id) references barya.mutations (user_id, id),
    foreign key (user_id, debit_id, currency) references barya.accounts (user_id, id, currency),
    foreign key (user_id, credit_id, currency) references barya.accounts (user_id, id, currency),
    foreign key (user_id, reversal_of) references barya.journal (user_id, id),
    unique (user_id, reversal_of),
    check (debit_id <> credit_id),
    check (display_account_id in (debit_id, credit_id)),
    check ((kind = 'reversal') = (reversal_of is not null)),
    check (reversal_of is distinct from id),
    check (kind in ('opening', 'reversal') or amount_minor > 0)
);

create index journal_debit on barya.journal (user_id, debit_id, currency);
create index journal_credit on barya.journal (user_id, credit_id, currency);
create index journal_effective on barya.journal (user_id, effective_on desc);

do $$
declare
    relation text;
begin
    foreach relation in array array['wallet_state', 'accounts', 'mutations', 'journal']
    loop
        execute format('alter table barya.%I enable row level security', relation);
        execute format('alter table barya.%I force row level security', relation);
        execute format(
            'create policy tenant_scope on barya.%I to barya_api
             using (user_id = (select nullif(current_setting(%L, true), %L)::uuid))
             with check (user_id = (select nullif(current_setting(%L, true), %L)::uuid))',
            relation, 'barya.user_id', '', 'barya.user_id', ''
        );
    end loop;
end;
$$;

grant select on all tables in schema barya to barya_api;
grant insert (user_id), update (version) on barya.wallet_state to barya_api;
grant insert (user_id, id, kind, currency, name) on barya.accounts to barya_api;
grant insert (user_id, id, version, request_digest, kind) on barya.mutations to barya_api;
grant insert (user_id, id, kind, description, effective_on, currency, amount_minor,
              debit_id, credit_id, display_account_id, reversal_of) on barya.journal to barya_api;
