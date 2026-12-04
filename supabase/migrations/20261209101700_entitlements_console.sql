-- SP5 PR 3 (docs/plans/2026-12-03-sp5-entitlements.md §5): the console's view of a tenant's entitlements and the three writes that change them.
--   public.platform_tenant_entitlements(t)        plan, mode, every catalogue feature (in the plan, live override, effective), the active plans, the last 30
--                                                  Rome days of observations
--   public.platform_set_plan(t, plan)              one tenant_subscription_event (plan_changed) + tenant.plan_changed; the current plan again changes nothing
--   public.platform_set_feature_override(t, ...)   one tenant_feature_override + tenant.feature_override_set; refuses non-switchable and unknown keys, a past
--                                                  expiry and a reason that is not a code
--   public.platform_set_entitlement_mode(t, mode)  one tenant_entitlement_mode_event + tenant.entitlement_mode_changed; the current mode again changes nothing
-- Each runs app.require_console() first; the writes hold a per-tenant lock so two console tabs cannot write the same change twice. The audit detail is keys,
-- booleans and the reason code only (never a date or free text). The registry and the detail keys grow by the three actions and five keys
-- (PLATFORM_AUDIT_ACTIONS in src/lib/platform/codes.ts grows with them).

create or replace function platform.audit_actions() returns text[]
  language sql immutable
  set search_path = ''
as $$
  select array[
    'platform_admin.bootstrapped', 'platform_admin.factor_enrolled', 'console.entered', 'console.left', 'console.tenant_opened',
    'notice.created', 'notice.tenant_notified', 'script.create_tenant', 'script.mfa_reset', 'script.set_mfa_enforcement', 'script.add_owner',
    'tenant.plan_changed', 'tenant.feature_override_set', 'tenant.entitlement_mode_changed'
  ]::text[]
$$;

create or replace function platform.audit_detail_keys() returns text[]
  language sql immutable
  set search_path = ''
as $$
  select array['tenantId', 'appUserId', 'authId', 'noticeId', 'kind', 'version', 'mode', 'slot', 'changed', 'sessionsRevoked', 'outcome', 'factorId',
               'planKey', 'featureKey', 'enabled', 'reasonCode', 'hasExpiry']::text[]
$$;
revoke all on function platform.audit_actions(), platform.audit_detail_keys() from public, anon, authenticated, service_role;

create function public.platform_tenant_entitlements(p_tenant uuid) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_plan text;
  v_today date := (now() at time zone 'Europe/Rome')::date;
begin
  perform app.require_console();
  if p_tenant is null or not exists (select 1 from public.tenant t where t.id = p_tenant) then
    raise exception 'tenant_not_found' using errcode = 'P0002';
  end if;
  v_plan := app.tenant_plan(p_tenant);
  return jsonb_build_object(
    'tenantId', p_tenant,
    'plan', (select jsonb_build_object('key', p.key, 'label', p.label) from platform.plan p where p.key = v_plan),
    'plans', coalesce((select jsonb_agg(jsonb_build_object('key', p.key, 'label', p.label) order by p.key) from platform.plan p where p.is_active), '[]'::jsonb),
    'mode', app.entitlement_mode(p_tenant),
    'features', coalesce((
      select jsonb_agg(jsonb_build_object(
               'key', f.key,
               'kind', f.kind,
               'switchable', f.switchable,
               'inPlan', exists (select 1 from platform.plan_feature pf where pf.plan_key = v_plan and pf.feature_key = f.key),
               'override', (select jsonb_build_object('enabled', o.enabled, 'reasonCode', o.reason_code,
                                                      'expiresAt', to_char(o.expires_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'))
                              from public.tenant_feature_override o
                             where o.tenant_id = p_tenant and o.feature_key = f.key and (o.expires_at is null or o.expires_at > now())
                             order by o.id desc limit 1),
               'enabled', app.feature_enabled(p_tenant, f.key))
             order by f.key)
        from platform.feature f), '[]'::jsonb),
    'observations', coalesce((
      select jsonb_agg(jsonb_build_object(
               'day', o.day, 'featureKey', o.feature_key, 'entry', o.entry, 'hits', o.hits,
               'lastAt', to_char(o.last_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'))
             order by o.day desc, o.hits desc, o.feature_key, o.entry)
        from (select * from app.entitlement_observation x
               where x.tenant_id = p_tenant and x.day > v_today - 30
               order by x.day desc, x.hits desc, x.feature_key, x.entry
               limit 200) o), '[]'::jsonb));
end
$$;

create function public.platform_set_plan(p_tenant uuid, p_plan text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_console();
  if p_tenant is null or not exists (select 1 from public.tenant t where t.id = p_tenant) then
    raise exception 'tenant_not_found' using errcode = 'P0002';
  end if;
  if p_plan is null or not exists (select 1 from platform.plan p where p.key = p_plan and p.is_active) then
    raise exception 'plan_unknown' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('platform-entitlements:' || p_tenant::text, 0));
  if app.tenant_plan(p_tenant) is not distinct from p_plan then
    return jsonb_build_object('changed', false, 'planKey', p_plan);
  end if;
  insert into public.tenant_subscription_event (tenant_id, plan_key, kind, created_by_staff) values (p_tenant, p_plan, 'plan_changed', auth.uid());
  perform platform.audit_write('console', 'tenant.plan_changed', p_tenant, jsonb_build_object('tenantId', p_tenant, 'planKey', p_plan));
  return jsonb_build_object('changed', true, 'planKey', p_plan);
end
$$;

create function public.platform_set_feature_override(p_tenant uuid, p_feature text, p_enabled boolean, p_reason text, p_expires_at timestamptz)
  returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_console();
  if p_tenant is null or not exists (select 1 from public.tenant t where t.id = p_tenant) then
    raise exception 'tenant_not_found' using errcode = 'P0002';
  end if;
  if p_feature is null or not exists (select 1 from platform.feature f where f.key = p_feature) then
    raise exception 'feature_unknown' using errcode = '22023';
  end if;
  if exists (select 1 from platform.feature f where f.key = p_feature and not f.switchable) then
    raise exception 'feature_not_switchable' using errcode = '22023';
  end if;
  if p_enabled is null then
    raise exception 'enabled_required' using errcode = '22023';
  end if;
  if p_reason is null or p_reason !~ '^[a-z][a-z0-9_]{0,63}$' then
    raise exception 'reason_code_invalid' using errcode = '22023';
  end if;
  if p_expires_at is not null and p_expires_at <= now() then
    raise exception 'expires_at_past' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('platform-entitlements:' || p_tenant::text, 0));
  insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code, expires_at, created_by_staff)
    values (p_tenant, p_feature, p_enabled, p_reason, p_expires_at, auth.uid());
  perform platform.audit_write('console', 'tenant.feature_override_set', p_tenant, jsonb_build_object(
    'tenantId', p_tenant, 'featureKey', p_feature, 'enabled', p_enabled, 'reasonCode', p_reason, 'hasExpiry', p_expires_at is not null));
  return jsonb_build_object('featureKey', p_feature, 'enabled', p_enabled,
                            'expiresAt', to_char(p_expires_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
end
$$;

create function public.platform_set_entitlement_mode(p_tenant uuid, p_mode text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_console();
  if p_tenant is null or not exists (select 1 from public.tenant t where t.id = p_tenant) then
    raise exception 'tenant_not_found' using errcode = 'P0002';
  end if;
  if p_mode is null or p_mode not in ('observe', 'enforce') then
    raise exception 'mode_invalid' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('platform-entitlements:' || p_tenant::text, 0));
  if app.entitlement_mode(p_tenant) = p_mode then
    return jsonb_build_object('changed', false, 'mode', p_mode);
  end if;
  insert into public.tenant_entitlement_mode_event (tenant_id, mode, created_by_staff) values (p_tenant, p_mode, auth.uid());
  perform platform.audit_write('console', 'tenant.entitlement_mode_changed', p_tenant, jsonb_build_object('tenantId', p_tenant, 'mode', p_mode));
  return jsonb_build_object('changed', true, 'mode', p_mode);
end
$$;

revoke all on function public.platform_tenant_entitlements(uuid), public.platform_set_plan(uuid, text),
  public.platform_set_feature_override(uuid, text, boolean, text, timestamptz), public.platform_set_entitlement_mode(uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.platform_tenant_entitlements(uuid), public.platform_set_plan(uuid, text),
  public.platform_set_feature_override(uuid, text, boolean, text, timestamptz), public.platform_set_entitlement_mode(uuid, text)
  to platform_staff;
