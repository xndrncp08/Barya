-- Paycheque links record a user's decision about which posted deposits pay an estimated paycheque,
-- and pay statements hold reviewed figures from earning statements. Both follow the plan versioning
-- rules: rows open at the revision being written and close once.

alter table barya.mutations drop constraint mutations_kind_check;
alter table barya.mutations add constraint mutations_kind_check check (
    kind in ('account', 'expense', 'income', 'transfer', 'reverse', 'employment', 'shift', 'obligation', 'earning',
             'reconciliation', 'statement', 'retire')
);

create table barya.paycheque_links (
    user_id uuid not null,
    id uuid not null,
    valid_from bigint not null,
    valid_to bigint check (valid_to > valid_from),
    employment_id uuid not null,
    period_end date not null,
    decision text not null check (decision in ('matched', 'rejected')),
    entry_ids uuid[] not null check (cardinality(entry_ids) between 1 and 5),
    primary key (user_id, id, valid_from),
    foreign key (user_id, valid_from) references barya.mutations (user_id, version),
    foreign key (user_id, valid_to) references barya.mutations (user_id, version)
);

create table barya.pay_statements (
    user_id uuid not null,
    id uuid not null,
    valid_from bigint not null,
    valid_to bigint check (valid_to > valid_from),
    employment_id uuid not null,
    pay_date date not null,
    document_hash text check (document_hash ~ '^[0-9a-f]{64}$'),
    -- Validated by the API: period, gross, net, deductions, hours and year-to-date figures.
    figures jsonb not null check (jsonb_typeof(figures) = 'object'),
    primary key (user_id, id, valid_from),
    foreign key (user_id, valid_from) references barya.mutations (user_id, version),
    foreign key (user_id, valid_to) references barya.mutations (user_id, version)
);

do $$
declare
    relation text;
begin
    foreach relation in array array['paycheque_links', 'pay_statements']
    loop
        execute format('create unique index %I on barya.%I (user_id, id) where valid_to is null',
            relation || '_current', relation);
        execute format('create index %I on barya.%I (user_id, valid_to)', relation || '_closed', relation);
        execute format('alter table barya.%I enable row level security', relation);
        execute format('alter table barya.%I force row level security', relation);
        execute format(
            'create policy tenant_scope on barya.%I to barya_api
             using (user_id = (select nullif(current_setting(%L, true), %L)::uuid))
             with check (user_id = (select nullif(current_setting(%L, true), %L)::uuid))',
            relation, 'barya.user_id', '', 'barya.user_id', ''
        );
        execute format('create trigger at_current_revision before insert or update on barya.%I
            for each row execute function barya.at_current_revision()', relation);
        execute format('grant select, insert on barya.%I to barya_api', relation);
        execute format('grant update (valid_to) on barya.%I to barya_api', relation);
    end loop;
end;
$$;
