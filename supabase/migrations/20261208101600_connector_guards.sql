-- MCP connector PR 2, step 7 (docs/plans/2026-11-29-mcp-connector.md §5.1 and §13.2; ADR-050 addendum "L2 revised", lead V5 2026-11-29): the Postgres guards.
--   app.is_connector()                 true for any token that carries client_id or the connector claim, whatever their values (fail closed; same test as
--                                      withApi's refusal, step 9).
--   app.membership_ungated()           the same condition (review of PR 2), so the eight MFA procedures of T-4 see no membership either.
--   app.tenant_id(), app.role(), app.app_user_id()
--                                      re-created with one more condition, `not app.is_connector()`: a connector token has no tenant and no role anywhere,
--                                      at any aal, so every RLS policy and every definer procedure keyed on them denies it (lead V5). The rest of each body
--                                      is 20261201100000's text, byte for byte; create or replace keeps owner, grants and search_path.
--   app.connector_grant_live()         the one place that says a connector token is in use: a live (unrevoked, unexpired) grant for (auth.uid(), the
--                                      token's client_id), the switch on, an active e-mail membership with a role in app.connector_roles(), and a
--                                      verified second factor on the login (the "second factor satisfied" rule lives only here and in its callers).
--   connector_guard.pre_request()      set as PostgREST's db_pre_request. Any non-connector request returns at once. A connector request needs a live
--                                      grant (else 42501 connector_not_granted), then a path of app.connector_paths(); every path runs read-only except the
--                                      two writable ones (connector_call_begin and, from PR 3, the booking commit, plan §13.2); anything else is 42501
--                                      connector_forbidden. Its own schema, so anon, authenticated, platform_staff and service_role can run it while app
--                                      stays closed (review finding 2).
--   app.connector_paths()              the read paths the tools use; PR 3 adds the tool reads. app.connector_write_paths(): the two writable paths.

create function app.is_connector() returns boolean
  language sql
  stable
  set search_path = ''
as $$
  select coalesce(auth.jwt() ?| array['client_id', 'connector'], false)
$$;
revoke all on function app.is_connector() from public, anon, authenticated, service_role;

create or replace function app.tenant_id() returns uuid
  language sql stable security definer
  set search_path = ''
as $$
  select u.tenant_id
    from public.app_user u
   where u.auth_id = auth.uid()
     and u.is_active
     and u.tenant_id = nullif(auth.jwt() ->> 'tenant_id', '')::uuid
     and (not app.mfa_needs_aal2(u.role, u.tenant_id, u.auth_id) or app.jwt_aal() = 'aal2')
     and not app.is_connector()
$$;

create or replace function app.role() returns public.app_role
  language sql stable security definer
  set search_path = ''
as $$
  select u.role
    from public.app_user u
   where u.auth_id = auth.uid()
     and u.is_active
     and u.tenant_id = nullif(auth.jwt() ->> 'tenant_id', '')::uuid
     and (not app.mfa_needs_aal2(u.role, u.tenant_id, u.auth_id) or app.jwt_aal() = 'aal2')
     and not app.is_connector()
$$;

create or replace function app.app_user_id() returns uuid
  language sql stable security definer
  set search_path = ''
as $$
  select u.id
    from public.app_user u
   where u.auth_id = auth.uid()
     and u.is_active
     and u.tenant_id = nullif(auth.jwt() ->> 'tenant_id', '')::uuid
     and (not app.mfa_needs_aal2(u.role, u.tenant_id, u.auth_id) or app.jwt_aal() = 'aal2')
     and not app.is_connector()
$$;

-- The ungated lookup of the eight MFA procedures (T-4) gets the same condition (review of PR 2): defence in depth behind the pre-request.
create or replace function app.membership_ungated()
  returns table (app_user_id uuid, tenant_id uuid, role public.app_role, auth_id uuid)
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select u.id, u.tenant_id, u.role, u.auth_id
    from public.app_user u
   where u.auth_id = auth.uid()
     and u.is_active
     and u.tenant_id = nullif(auth.jwt() ->> 'tenant_id', '')::uuid
     and not app.is_connector()
$$;

-- The live grant of the current connector token, or no row.
create function app.connector_grant_live()
  returns table (grant_id uuid, tenant_id uuid, app_user_id uuid, role public.app_role, expires_at timestamptz)
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select g.id, g.tenant_id, u.id, u.role, g.expires_at
    from public.connector_grant g
    join public.app_user u on u.id = g.app_user_id and u.auth_id = g.auth_id and u.tenant_id = g.tenant_id
   where app.is_connector()
     and g.auth_id = auth.uid()
     and g.client_id = auth.jwt() ->> 'client_id'
     and g.revoked_at is null
     and g.expires_at > clock_timestamp()
     and u.is_active
     and u.login_method = 'email'
     and u.role = any (app.connector_roles())
     and app.connector_enabled(g.tenant_id)
     and app.mfa_has_verified_factor(g.auth_id)
   order by g.granted_at desc
   limit 1
$$;
revoke all on function app.connector_grant_live() from public, anon, authenticated, service_role;

create function app.connector_paths() returns text[] language sql immutable set search_path = '' as $$ select array[]::text[] $$;
create function app.connector_write_paths() returns text[] language sql immutable set search_path = '' as $$
  select array['POST /rpc/connector_call_begin', 'POST /rpc/connector_booking_commit']
$$;
revoke all on function app.connector_paths(), app.connector_write_paths() from public, anon, authenticated, service_role;

create schema connector_guard;
revoke all on schema connector_guard from public;
grant usage on schema connector_guard to anon, authenticated, platform_staff, service_role;

create function connector_guard.pre_request() returns void
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_request text;
begin
  if not app.is_connector() then
    return;
  end if;
  v_request := upper(coalesce(current_setting('request.method', true), '')) || ' ' || coalesce(current_setting('request.path', true), '');
  -- connector_call_begin does every check itself and logs its refusals with their own codes (expired, disabled, …), so it goes through first.
  if v_request = 'POST /rpc/connector_call_begin' then
    return;
  end if;
  if not exists (select 1 from app.connector_grant_live()) then
    raise exception 'connector_not_granted' using errcode = '42501';
  end if;
  if v_request = any (app.connector_write_paths()) then
    return;
  end if;
  if v_request = any (app.connector_paths()) then
    perform set_config('transaction_read_only', 'on', true);
    return;
  end if;
  raise exception 'connector_forbidden' using errcode = '42501';
end
$$;
revoke all on function connector_guard.pre_request() from public;
grant execute on function connector_guard.pre_request() to anon, authenticated, platform_staff, service_role;

alter role authenticator set pgrst.db_pre_request = 'connector_guard.pre_request';
notify pgrst, 'reload config';
