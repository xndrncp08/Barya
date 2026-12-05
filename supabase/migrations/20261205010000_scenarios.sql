-- Saved Multiverse scenarios. Each revision of a scenario is kept, so a branch can be evaluated
-- exactly as it was defined at any wallet version. Scenarios never write to the ledger.

alter table barya.mutations drop constraint mutations_kind_check;
alter table barya.mutations add constraint mutations_kind_check check (
    kind in ('account', 'expense', 'income', 'transfer', 'reverse', 'employment', 'shift', 'obligation', 'earning',
             'reconciliation', 'statement', 'scenario', 'retire')
);

create table barya.scenarios (
    user_id uuid not null,
    id uuid not null,
    valid_from bigint not null,
    valid_to bigint check (valid_to > valid_from),
    -- Validated by the API: name, parent, base version, refresh policy, archive flag and changes.
    definition jsonb not null check (jsonb_typeof(definition) = 'object' and jsonb_typeof(definition -> 'changes') = 'array'),
    primary key (user_id, id, valid_from),
    foreign key (user_id, valid_from) references barya.mutations (user_id, version),
    foreign key (user_id, valid_to) references barya.mutations (user_id, version)
);

create unique index scenarios_current on barya.scenarios (user_id, id) where valid_to is null;
create index scenarios_closed on barya.scenarios (user_id, valid_to);
alter table barya.scenarios enable row level security;
alter table barya.scenarios force row level security;
create policy tenant_scope on barya.scenarios to barya_api
    using (user_id = (select nullif(current_setting('barya.user_id', true), '')::uuid))
    with check (user_id = (select nullif(current_setting('barya.user_id', true), '')::uuid));
create trigger at_current_revision before insert or update on barya.scenarios
    for each row execute function barya.at_current_revision();
grant select, insert on barya.scenarios to barya_api;
grant update (valid_to) on barya.scenarios to barya_api;
