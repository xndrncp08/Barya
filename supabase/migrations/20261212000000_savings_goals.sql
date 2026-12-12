alter table barya.mutations drop constraint mutations_kind_check;
alter table barya.mutations add constraint mutations_kind_check check (
    kind in ('account', 'expense', 'income', 'transfer', 'reverse', 'employment', 'shift', 'obligation', 'earning',
             'reconciliation', 'statement', 'scenario', 'alert', 'preferences', 'automation', 'autopilot', 'goal', 'retire')
);

create table barya.savings_goals (
    user_id uuid not null,
    id uuid not null,
    valid_from bigint not null,
    valid_to bigint check (valid_to > valid_from),
    definition jsonb not null check (jsonb_typeof(definition) = 'object'),
    primary key (user_id, id, valid_from),
    foreign key (user_id, valid_from) references barya.mutations (user_id, version),
    foreign key (user_id, valid_to) references barya.mutations (user_id, version)
);

create unique index savings_goals_current on barya.savings_goals (user_id, id) where valid_to is null;
create index savings_goals_closed on barya.savings_goals (user_id, valid_to);
alter table barya.savings_goals enable row level security;
alter table barya.savings_goals force row level security;
create policy tenant_scope on barya.savings_goals to barya_api
    using (user_id = (select nullif(current_setting('barya.user_id', true), '')::uuid))
    with check (user_id = (select nullif(current_setting('barya.user_id', true), '')::uuid));
create trigger at_current_revision before insert or update on barya.savings_goals
    for each row execute function barya.at_current_revision();
grant select, insert on barya.savings_goals to barya_api;
grant update (valid_to) on barya.savings_goals to barya_api;
