-- MCP connector PR 3a (docs/plans/2026-11-29-mcp-connector.md §5; ADR-050 addendum 3, lead V5 2026-11-29, decisions a and b).
--   Decision b: the definers keyed on auth.uid() alone refuse a connector token in their first line, behind the pre-request (which already refuses
--   every path but the connector's): public.my_memberships, public.select_tenant, public.select_console and the four public.platform_mfa_* functions.
--   Each is re-created with its latest text unchanged but for that check, with the code it already answers to a caller it refuses (42501); create
--   or replace keeps owner, grants and search_path.
--   Decision a: removing a login's last verified factor revokes its connector grants in the same transaction. A trigger on auth.mfa_factors (after
--   delete, and after an update of status) runs app.connector_factor_removed: when the login has no verified factor left, each unrevoked grant of the
--   login is revoked by its own member row with an audit row connector_grant.revoked {"by": "auth", "reason": "factor_removed"}. This covers a self
--   unenrol and a DigiAlto reset alike, whoever deletes the factor (the Auth server, the admin API). The trigger never stops Auth: a failure is a
--   warning, and the token is refused anyway (app.connector_grant_live needs a verified factor). On hosted, postgres holds TRIGGER on
--   auth.mfa_factors (checked read-only 2026-11-29).

create function app.connector_factor_removed() returns trigger
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  r record;
begin
  if app.mfa_has_verified_factor(old.user_id) then
    return null;
  end if;
  begin
    for r in select g.id, g.tenant_id, g.app_user_id from public.connector_grant g where g.auth_id = old.user_id and g.revoked_at is null for update loop
      update public.connector_grant set revoked_at = clock_timestamp(), revoked_by = r.app_user_id where id = r.id;
      insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
        values (r.tenant_id, 'connector_grant', r.id, 'connector_grant.revoked', jsonb_build_object('by', 'auth', 'reason', 'factor_removed'), r.app_user_id);
    end loop;
  exception when others then
    raise warning 'connector_factor_removed failed: %', sqlstate;
  end;
  return null;
end
$$;
revoke all on function app.connector_factor_removed() from public, anon, authenticated, service_role;

create trigger connector_factor_removed
  after delete or update of status on auth.mfa_factors
  for each row execute function app.connector_factor_removed();

-- From 20261208101100_my_memberships_aal2.sql, unchanged but for the first check.
create or replace function public.my_memberships() returns jsonb
  language plpgsql stable security definer
  set search_path = ''
as $$
begin
  -- MCP connector PR 3a (lead decision b): a connector token never lists, selects or enters anything, nor touches a platform factor.
  if app.is_connector() then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if app.jwt_aal() <> 'aal2'
     and exists (select 1 from platform.staff s where s.auth_id = auth.uid() and s.role = 'platform_admin' and s.is_active) then
    raise exception 'mfa_required' using errcode = 'P0001';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('tenantId', t.id, 'name', t.name, 'role', u.role) order by t.name, t.id), '[]'::jsonb)
      from public.app_user u
      join public.tenant t on t.id = u.tenant_id
     where u.auth_id = auth.uid()
       and u.is_active
  );
end
$$;

-- From 20261208100900_console_session.sql, unchanged but for the first check.
create or replace function public.select_tenant(p_tenant uuid) returns jsonb
  language plpgsql security definer
  set search_path = ''
as $$
declare
  v_auth uuid := auth.uid();
  v_session uuid;
  v_prev_tenant uuid;
  v_prev_at timestamptz;
  v_had_row boolean;
begin
  -- MCP connector PR 3a (lead decision b): a connector token never lists, selects or enters anything, nor touches a platform factor.
  if app.is_connector() then
    raise exception 'not_a_member' using errcode = '42501';
  end if;
  -- The caller and its session first.
  if v_auth is null then
    raise exception 'not_a_member' using errcode = '42501';
  end if;
  begin
    v_session := (auth.jwt() ->> 'session_id')::uuid;
  exception when others then
    v_session := null;
  end;
  if v_session is null then
    raise exception 'session_missing' using errcode = 'P0001';
  end if;
  -- SP3 step 13: choosing a venue ends this session's console mode. A refusal below rolls this back with the rest.
  delete from platform.console_session c where c.session_id = v_session;
  -- A PIN login is bound to one tenant and one device (ADR-010): it never selects.
  if auth.jwt() ->> 'login' = 'pin'
     or exists (select 1 from public.app_user u where u.auth_id = v_auth and u.login_method = 'pin') then
    raise exception 'not_a_member' using errcode = '42501';
  end if;
  -- The same answer for an unknown tenant, a tenant without a membership and an inactive membership.
  if not exists (select 1 from public.app_user u where u.auth_id = v_auth and u.tenant_id = p_tenant and u.is_active) then
    raise exception 'not_a_member' using errcode = '42501';
  end if;

  select s.tenant_id, s.selected_at into v_prev_tenant, v_prev_at
    from app.session_tenant s
   where s.session_id = v_session
     for update;
  v_had_row := found;
  if v_had_row and v_prev_tenant = p_tenant then
    return jsonb_build_object('tenantId', p_tenant, 'changed', false);
  end if;
  if v_had_row and v_prev_at > now() - app.tenant_switch_min_interval() then
    raise exception 'tenant_switch_too_soon' using errcode = 'P0001';
  end if;

  insert into app.session_tenant (session_id, auth_id, tenant_id, selected_at)
    values (v_session, v_auth, p_tenant, now())
    on conflict (session_id) do update
      set auth_id = excluded.auth_id, tenant_id = excluded.tenant_id, selected_at = excluded.selected_at;
  return jsonb_build_object('tenantId', p_tenant, 'changed', true);
end
$$;

-- From 20261208100900_console_session.sql, unchanged but for the first check.
create or replace function public.select_console() returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_auth uuid := auth.uid();
  v_session uuid;
  v_added integer;
begin
  -- MCP connector PR 3a (lead decision b): a connector token never lists, selects or enters anything, nor touches a platform factor.
  if app.is_connector() then
    raise exception 'not_platform_staff' using errcode = '42501';
  end if;
  if v_auth is null then
    raise exception 'not_platform_staff' using errcode = '42501';
  end if;
  begin
    v_session := (auth.jwt() ->> 'session_id')::uuid;
  exception when others then
    v_session := null;
  end;
  if v_session is null then
    raise exception 'session_missing' using errcode = 'P0001';
  end if;
  if not exists (select 1 from platform.staff s where s.auth_id = v_auth and s.role = 'platform_admin' and s.is_active) then
    raise exception 'not_platform_staff' using errcode = '42501';
  end if;
  if not app.mfa_has_verified_factor(v_auth) then
    raise exception 'mfa_factor_required' using errcode = 'P0001';
  end if;
  if app.jwt_aal() <> 'aal2' then
    raise exception 'mfa_required' using errcode = 'P0001';
  end if;

  delete from app.session_tenant s where s.session_id = v_session;
  insert into platform.console_session (session_id, auth_id) values (v_session, v_auth)
    on conflict (session_id) do nothing;
  get diagnostics v_added = row_count;
  if v_added > 0 then
    perform platform.audit_write('console', 'console.entered', null, '{}'::jsonb);
  end if;
  return jsonb_build_object('changed', v_added > 0);
end
$$;

-- From 20261208100500_platform_mfa.sql, unchanged but for the first check.
create or replace function public.platform_mfa_attempt_allowed() returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_auth uuid := auth.uid();
  v_n integer;
  v_at timestamptz;
  v_window interval := make_interval(mins => app.mfa_lock_minutes());
  v_retry integer;
begin
  -- MCP connector PR 3a (lead decision b): a connector token never lists, selects or enters anything, nor touches a platform factor.
  if app.is_connector() then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if v_auth is null or not exists (select 1 from platform.staff s where s.auth_id = v_auth and s.is_active) then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  select count(*) into v_n from platform.mfa_failure f where f.auth_id = v_auth and f.at > clock_timestamp() - v_window;
  if v_n < app.mfa_lock_failures() then
    return jsonb_build_object('allowed', true, 'retryAfterSeconds', 0);
  end if;
  -- The lock lifts when the failures in the window drop below the limit: the (n - limit + 1)th oldest has to age out.
  select f.at into v_at from platform.mfa_failure f
   where f.auth_id = v_auth and f.at > clock_timestamp() - v_window
   order by f.at, f.id offset v_n - app.mfa_lock_failures() limit 1;
  v_retry := greatest(1, ceil(extract(epoch from (v_at + v_window - clock_timestamp())))::integer);
  return jsonb_build_object('allowed', false, 'retryAfterSeconds', v_retry);
end
$$;

-- From 20261208100500_platform_mfa.sql, unchanged but for the first check.
create or replace function public.platform_mfa_record_failure(p_stage text) returns void
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_auth uuid := auth.uid();
begin
  -- MCP connector PR 3a (lead decision b): a connector token never lists, selects or enters anything, nor touches a platform factor.
  if app.is_connector() then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if v_auth is null or not exists (select 1 from platform.staff s where s.auth_id = v_auth and s.is_active) then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if p_stage is null or p_stage not in ('login', 'enrol') then
    raise exception 'invalid_stage' using errcode = '22023';
  end if;
  insert into platform.mfa_failure (auth_id, stage) values (v_auth, p_stage);
end
$$;

-- From 20261208100500_platform_mfa.sql, unchanged but for the first check.
create or replace function public.platform_mfa_record_enrolled(p_factor uuid) returns boolean
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_auth uuid := auth.uid();
  v_name text;
begin
  -- MCP connector PR 3a (lead decision b): a connector token never lists, selects or enters anything, nor touches a platform factor.
  if app.is_connector() then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if v_auth is null or not exists (select 1 from platform.staff s where s.auth_id = v_auth and s.is_active) then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  select f.friendly_name into v_name from auth.mfa_factors f
   where f.id = p_factor and f.user_id = v_auth and f.status = 'verified' and f.factor_type = 'totp';
  if not found then
    raise exception 'mfa_factor_not_verified' using errcode = 'P0001';
  end if;
  -- One account, one writer at a time: two calls for the same factor record it once.
  perform pg_advisory_xact_lock(hashtextextended('platform-mfa-audit:' || v_auth::text, 0));
  if exists (select 1 from platform.audit_event a where a.action = 'platform_admin.factor_enrolled' and a.detail ->> 'factorId' = p_factor::text) then
    return false;
  end if;
  perform platform.audit_write('console', 'platform_admin.factor_enrolled', null,
    jsonb_build_object('authId', v_auth, 'factorId', p_factor,
                       'slot', case v_name when 'Principale' then 'principale' when 'Riserva' then 'riserva' else 'altro' end));
  return true;
end
$$;

-- From 20261208100550_platform_mfa_enrol_check.sql, unchanged but for the first check.
create or replace function public.platform_mfa_enrol_check(p_slot text) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_auth uuid := auth.uid();
  v_name text;
begin
  -- MCP connector PR 3a (lead decision b): a connector token never lists, selects or enters anything, nor touches a platform factor.
  if app.is_connector() then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if v_auth is null or not exists (select 1 from platform.staff s where s.auth_id = v_auth and s.is_active) then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  v_name := case p_slot when 'principale' then 'Principale' when 'riserva' then 'Riserva' end;
  if v_name is null then
    raise exception 'invalid_slot' using errcode = '22023';
  end if;
  -- Adding a factor to an account that already has one is a protected act (Supabase asks for aal2 as well).
  if app.mfa_has_verified_factor(v_auth) and app.jwt_aal() <> 'aal2' then
    raise exception 'mfa_required' using errcode = 'P0001';
  end if;
  if (select count(*) from auth.mfa_factors f where f.user_id = v_auth and f.status = 'verified' and f.factor_type = 'totp') >= app.mfa_max_factors() then
    raise exception 'mfa_factor_limit' using errcode = 'P0001';
  end if;
  if exists (select 1 from auth.mfa_factors f where f.user_id = v_auth and f.status = 'verified' and f.factor_type = 'totp' and f.friendly_name = v_name) then
    raise exception 'mfa_slot_taken' using errcode = 'P0001';
  end if;
  return jsonb_build_object('issuer', 'Costì', 'friendlyName', v_name);
end
$$;
