-- User decisions about Sentinel findings, Sentinel preferences, Autopilot rules and the virtual records
-- Autopilot runs produce (allocations, categories, inbox items). Versioned like plans so every device
-- converges and earlier states remain inspectable. None of these records move money.

alter table barya.mutations drop constraint mutations_kind_check;
alter table barya.mutations add constraint mutations_kind_check check (
    kind in ('account', 'expense', 'income', 'transfer', 'reverse', 'employment', 'shift', 'obligation', 'earning',
             'reconciliation', 'statement', 'scenario', 'alert', 'preferences', 'automation', 'autopilot', 'retire')
);

create table barya.settings (
    user_id uuid not null,
    id uuid not null,
    valid_from bigint not null,
    valid_to bigint check (valid_to > valid_from),
    kind text not null check (kind in ('alert', 'preferences', 'automation', 'run')),
    definition jsonb not null check (jsonb_typeof(definition) = 'object'),
    primary key (user_id, id, valid_from),
    foreign key (user_id, valid_from) references barya.mutations (user_id, version),
    foreign key (user_id, valid_to) references barya.mutations (user_id, version)
);

create unique index settings_current on barya.settings (user_id, id) where valid_to is null;
create index settings_closed on barya.settings (user_id, valid_to);
alter table barya.settings enable row level security;
alter table barya.settings force row level security;
create policy tenant_scope on barya.settings to barya_api
    using (user_id = (select nullif(current_setting('barya.user_id', true), '')::uuid))
    with check (user_id = (select nullif(current_setting('barya.user_id', true), '')::uuid));
create trigger at_current_revision before insert or update on barya.settings
    for each row execute function barya.at_current_revision();
grant select, insert on barya.settings to barya_api;
grant update (valid_to) on barya.settings to barya_api;
