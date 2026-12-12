-- Session and authenticator checks for the runtime role. On Supabase the migration owner (`postgres`) may read
-- auth.sessions and auth.mfa_factors but cannot grant the auth schema to another role, so the runtime reaches
-- them only through these functions: each answers yes or no for one user and exposes nothing else.
-- PL/pgSQL resolves the auth tables when called, so the migration also applies where no auth schema exists.

-- Whether a session exists for its user and has not passed its hard expiry.
create function barya.session_active(session_id uuid, owner_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
    return exists (
        select 1 from auth.sessions s
        where s.id = session_id and s.user_id = owner_id and (s.not_after is null or s.not_after > pg_catalog.now())
    );
end;
$$;

-- Whether the user has a verified authenticator, which makes a second factor mandatory for their sessions.
create function barya.has_verified_factor(owner_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
    return exists (select 1 from auth.mfa_factors f where f.user_id = owner_id and f.status = 'verified');
end;
$$;

revoke all on function barya.session_active(uuid, uuid) from public;
revoke all on function barya.has_verified_factor(uuid) from public;
grant execute on function barya.session_active(uuid, uuid) to barya_api;
grant execute on function barya.has_verified_factor(uuid) to barya_api;
