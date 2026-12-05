-- Employment, shifts and obligations are versioned with the wallet revision, so any forecast can be
-- recomputed exactly as it was at an earlier revision. Rows are never deleted: a change closes the
-- current row by setting valid_to and inserts its replacement at the same revision.

alter table barya.mutations drop constraint mutations_kind_check;
alter table barya.mutations add constraint mutations_kind_check check (
    kind in ('account', 'expense', 'income', 'transfer', 'reverse', 'employment', 'shift', 'obligation', 'earning', 'retire')
);

-- Plan rows may only open or close at the revision being written, which the mutation row (inserted
-- first in the same transaction) defines. History at earlier revisions therefore cannot change.
create function barya.at_current_revision() returns trigger
language plpgsql set search_path = '' as $$
declare
    revision bigint := (select max(version) from barya.mutations where user_id = new.user_id);
begin
    if tg_op = 'INSERT' then
        if new.valid_to is not null or new.valid_from is distinct from revision then
            raise exception 'plan rows open at the current revision' using errcode = '55000';
        end if;
    elsif old.valid_to is not null or new.valid_to is distinct from revision then
        raise exception 'plan history is append-only' using errcode = '55000';
    end if;
    return new;
end;
$$;

create table barya.employments (
    user_id uuid not null,
    id uuid not null,
    valid_from bigint not null,
    valid_to bigint check (valid_to > valid_from),
    name text not null check (char_length(name) between 1 and 80),
    account_id uuid not null,
    pay_type text not null check (pay_type in ('hourly', 'salary')),
    -- Validated by the API: rates with effective dates, vacation, holiday, TD1, deductions and YTD terms.
    terms jsonb not null check (jsonb_typeof(terms) = 'object' and jsonb_typeof(terms -> 'rates') = 'array'),
    frequency text not null check (frequency in ('weekly', 'biweekly', 'semimonthly', 'monthly')),
    period_end date not null,
    pay_delay_days smallint not null check (pay_delay_days between 0 and 31),
    province text not null check (province = 'AB'),
    timezone text not null check (char_length(timezone) between 3 and 64),
    primary key (user_id, id, valid_from),
    foreign key (user_id, valid_from) references barya.mutations (user_id, version),
    foreign key (user_id, valid_to) references barya.mutations (user_id, version),
    foreign key (user_id, account_id) references barya.accounts (user_id, id)
);

create table barya.shifts (
    user_id uuid not null,
    id uuid not null,
    valid_from bigint not null,
    valid_to bigint check (valid_to > valid_from),
    employment_id uuid not null,
    work_date date not null,
    starts_at time not null,
    ends_at time not null check (ends_at <> starts_at),
    break_minutes smallint not null check (break_minutes between 0 and 720),
    source text not null check (source in ('manual', 'calendar', 'ics')),
    source_uid text check (char_length(source_uid) between 1 and 255),
    primary key (user_id, id, valid_from),
    foreign key (user_id, valid_from) references barya.mutations (user_id, version),
    foreign key (user_id, valid_to) references barya.mutations (user_id, version),
    check ((source = 'manual') = (source_uid is null))
);

create table barya.obligations (
    user_id uuid not null,
    id uuid not null,
    valid_from bigint not null,
    valid_to bigint check (valid_to > valid_from),
    name text not null check (char_length(name) between 1 and 80),
    account_id uuid not null,
    amount_minor bigint not null check (amount_minor between 1 and 99999999999999),
    cadence text not null check (cadence in ('weekly', 'biweekly', 'monthly')),
    first_due date not null,
    ends_on date check (ends_on >= first_due),
    primary key (user_id, id, valid_from),
    foreign key (user_id, valid_from) references barya.mutations (user_id, version),
    foreign key (user_id, valid_to) references barya.mutations (user_id, version),
    foreign key (user_id, account_id) references barya.accounts (user_id, id)
);

create table barya.earnings (
    user_id uuid not null,
    id uuid not null,
    valid_from bigint not null,
    valid_to bigint check (valid_to > valid_from),
    employment_id uuid not null,
    pay_date date not null,
    kind text not null check (kind in ('bonus', 'commission', 'retroactive', 'other')),
    amount_minor bigint not null check (amount_minor between 1 and 99999999999999),
    description text not null check (char_length(description) <= 80),
    primary key (user_id, id, valid_from),
    foreign key (user_id, valid_from) references barya.mutations (user_id, version),
    foreign key (user_id, valid_to) references barya.mutations (user_id, version)
);

do $$
declare
    relation text;
begin
    foreach relation in array array['employments', 'shifts', 'obligations', 'earnings']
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
