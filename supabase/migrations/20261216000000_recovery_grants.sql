-- Single-use password reset grants. When Barya asks Supabase to send a reset link it records a grant, and the link
-- returns to Barya carrying it; a reset is accepted only by spending that grant for the same address. The API stores
-- SHA-256 digests of the grant and of the address, so neither can be read back. The runtime role reaches the table
-- only through the two functions below.

create table barya_ops.recovery_grants (
    grant_digest bytea primary key check (octet_length(grant_digest) = 32),
    address_digest bytea not null check (octet_length(address_digest) = 32),
    expires_at timestamptz not null
);

create index recovery_grants_address on barya_ops.recovery_grants (address_digest);
create index recovery_grants_expiry on barya_ops.recovery_grants (expires_at);

-- Records a grant. Earlier grants stay, because Supabase sends at most one email a minute and the link a person
-- holds may be the older one; expired grants are dropped on the way.
create function barya.issue_recovery_grant(grant_digest bytea, address_digest bytea, lifetime_seconds integer)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if octet_length(grant_digest) <> 32 or octet_length(address_digest) <> 32 or lifetime_seconds not between 60 and 86400 then
        raise exception 'invalid recovery grant' using errcode = '22023';
    end if;
    delete from barya_ops.recovery_grants g where g.expires_at <= clock_timestamp();
    insert into barya_ops.recovery_grants (grant_digest, address_digest, expires_at)
    values (issue_recovery_grant.grant_digest, issue_recovery_grant.address_digest,
            clock_timestamp() + make_interval(secs => lifetime_seconds));
end;
$$;

-- Spends a grant: true once for its own address before it expires, false for every other attempt. A reset spends
-- every grant the address holds.
create function barya.redeem_recovery_grant(grant_digest bytea, address_digest bytea)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    spent boolean;
begin
    delete from barya_ops.recovery_grants g
    where g.grant_digest = redeem_recovery_grant.grant_digest
      and g.address_digest = redeem_recovery_grant.address_digest
      and g.expires_at > clock_timestamp()
    returning true into spent;
    if spent then
        delete from barya_ops.recovery_grants g where g.address_digest = redeem_recovery_grant.address_digest;
    end if;
    return coalesce(spent, false);
end;
$$;

revoke all on function barya.issue_recovery_grant(bytea, bytea, integer) from public;
revoke all on function barya.redeem_recovery_grant(bytea, bytea) from public;
grant execute on function barya.issue_recovery_grant(bytea, bytea, integer) to barya_api;
grant execute on function barya.redeem_recovery_grant(bytea, bytea) to barya_api;
