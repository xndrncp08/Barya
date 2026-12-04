begin;

set local role barya_api;
select set_config('barya.user_id', 'c78fff0d-8687-4895-b2d3-495655e556fc', true);
insert into barya.wallet_state (user_id) values ('c78fff0d-8687-4895-b2d3-495655e556fc');
insert into barya.mutations (user_id, id, version, request_digest, kind) values
    ('c78fff0d-8687-4895-b2d3-495655e556fc', '8f771029-7790-4f2f-95c1-320037b3a1ca', 1, decode(repeat('00', 32), 'hex'), 'account'),
    ('c78fff0d-8687-4895-b2d3-495655e556fc', '0d6b8e0e-34a4-4fa4-9f53-2c0aa2d5e7b1', 2, decode(repeat('01', 32), 'hex'), 'shift');
insert into barya.shifts (user_id, id, valid_from, employment_id, work_date, starts_at, ends_at, break_minutes, source)
values ('c78fff0d-8687-4895-b2d3-495655e556fc', '2a2f7d55-3c39-4d0e-9b55-0f1d2c3b4a59', 2,
    'aa0c2e5c-8d2b-4f0a-93a2-1b4c5d6e7f80', date '2026-12-10', time '09:00', time '17:00', 30, 'manual');

do $$
begin
    begin
        update barya.shifts set break_minutes = 0;
        raise exception 'The runtime role can rewrite shift history';
    exception when insufficient_privilege then
        null;
    end;
    begin
        delete from barya.shifts;
        raise exception 'The runtime role can delete shift history';
    exception when insufficient_privilege then
        null;
    end;
    begin
        insert into barya.shifts (user_id, id, valid_from, employment_id, work_date, starts_at, ends_at, break_minutes, source)
        values ('c78fff0d-8687-4895-b2d3-495655e556fc', '9e8f1a2b-3c4d-4e5f-8a6b-7c8d9e0f1a2b', 1,
            'aa0c2e5c-8d2b-4f0a-93a2-1b4c5d6e7f80', date '2026-12-12', time '09:00', time '17:00', 0, 'manual');
        raise exception 'A plan row was backdated to an earlier revision';
    exception when object_not_in_prerequisite_state then
        null;
    end;
    insert into barya.mutations (user_id, id, version, request_digest, kind) values
        ('c78fff0d-8687-4895-b2d3-495655e556fc', '5d1f7f61-5f43-4b5e-8a39-7f3e4c3f9a10', 3, decode(repeat('02', 32), 'hex'), 'retire');
    update barya.shifts set valid_to = 3;
    begin
        update barya.shifts set valid_to = 2;
        raise exception 'A closed shift version was reopened or moved';
    exception when object_not_in_prerequisite_state then
        null;
    end;
end;
$$;

select set_config('barya.user_id', 'df667d00-56c0-4349-95fe-4c74ed167cf0', true);
do $$
begin
    if exists (select 1 from barya.shifts) then
        raise exception 'RLS exposed another tenant''s shifts';
    end if;
    begin
        insert into barya.shifts (user_id, id, valid_from, employment_id, work_date, starts_at, ends_at, break_minutes, source)
        values ('c78fff0d-8687-4895-b2d3-495655e556fc', '7b1c5b52-0a8e-4bb5-a8f2-6e9d0c1b2a33', 1,
            'aa0c2e5c-8d2b-4f0a-93a2-1b4c5d6e7f80', date '2026-12-11', time '09:00', time '17:00', 0, 'manual');
        raise exception 'RLS allowed a shift insertion across tenants';
    exception when insufficient_privilege or object_not_in_prerequisite_state then
        null;
    end;
end;
$$;

rollback;
