-- Operational state shared by every API instance. Rate-limit buckets are keyed by a SHA-256 digest
-- computed by the API, so no email address or IP address is stored. The runtime role reaches this
-- schema only through take_token.

create schema barya_ops;
revoke all on schema barya_ops from public;

create table barya_ops.rate_buckets (
    key bytea primary key check (octet_length(key) = 32),
    tokens double precision not null,
    updated_at timestamptz not null
);

create index rate_buckets_updated on barya_ops.rate_buckets (updated_at);

-- Atomically refills and takes one token. Concurrent callers on any instance serialize on the row.
create function barya.take_token(bucket bytea, capacity integer, period_seconds integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    now_at timestamptz := clock_timestamp();
    refill double precision := capacity::double precision / period_seconds;
    available double precision;
begin
    if octet_length(bucket) <> 32 or capacity < 1 or period_seconds < 1 then
        raise exception 'invalid rate limit request' using errcode = '22023';
    end if;
    insert into barya_ops.rate_buckets as b (key, tokens, updated_at)
    values (bucket, capacity, now_at)
    on conflict (key) do update
        set tokens = least(capacity::double precision,
                b.tokens + extract(epoch from (now_at - b.updated_at)) * refill),
            updated_at = now_at
    returning tokens into available;
    if available < 1 then
        return false;
    end if;
    update barya_ops.rate_buckets set tokens = tokens - 1 where key = bucket;
    -- Occasionally forget buckets idle for a day; a refilled bucket carries no state worth keeping.
    if random() < 0.01 then
        delete from barya_ops.rate_buckets where updated_at < now_at - interval '1 day';
    end if;
    return true;
end;
$$;

revoke all on function barya.take_token(bytea, integer, integer) from public;
grant execute on function barya.take_token(bytea, integer, integer) to barya_api;
