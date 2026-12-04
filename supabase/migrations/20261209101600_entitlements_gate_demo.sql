-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1): begin_demo_data (service role, one tenant, no JWT) checks the demo_data feature of the tenant it is
-- asked to load, right after it knows the tenant exists. purge_demo_data stays ungated on purpose, so a tenant can always clean up. Re-created from
-- 20261105100000_demo_data_marker.sql with the one line marked SP5 added; the grant (service_role only) is kept.
create or replace function public.begin_demo_data(
  p_tenant uuid,
  p_owner_auth uuid,
  p_owner_name text,
  p_admin_auth uuid,
  p_admin_name text
) returns uuid
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_marker timestamptz;
  v_settings jsonb;
  v_owner uuid;
  v_admin uuid;
begin
  select t.demo_data_since, t.settings into v_marker, v_settings from public.tenant t where t.id = p_tenant for update;
  if not found then
    raise exception 'tenant_not_found' using errcode = 'P0001';
  end if;
  perform app.require_feature_for(p_tenant, 'demo_data', 'begin_demo_data'); -- SP5
  if v_marker is not null then
    raise exception 'demo_data_exists' using errcode = 'P0001';
  end if;
  if app.tenant_has_operational_data(p_tenant) then
    raise exception 'tenant_has_operational_data' using errcode = 'P0001';
  end if;

  -- now() is the transaction start, so the users and the audit row written below are at or after the marker.
  perform set_config('app.demo_marker_write', p_tenant::text, true);
  update public.tenant set demo_data_since = now() where id = p_tenant;
  perform set_config('app.demo_marker_write', '', true);

  insert into public.app_user (tenant_id, auth_id, role, display_name, login_method)
    values (p_tenant, p_owner_auth, 'owner', p_owner_name, 'email')
    returning id into v_owner;
  update public.app_user set created_by = v_owner where id = v_owner;
  insert into public.app_user (tenant_id, auth_id, role, display_name, login_method, created_by)
    values (p_tenant, p_admin_auth, 'admin', p_admin_name, 'email', v_owner)
    returning id into v_admin;

  insert into app.demo_state (tenant_id, owner_user, admin_user, settings_before)
    values (p_tenant, v_owner, v_admin, v_settings);
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, created_by)
    values (p_tenant, 'tenant', p_tenant, 'tenant.demo_data_loaded', v_owner);
  return p_tenant;
end
$$;
