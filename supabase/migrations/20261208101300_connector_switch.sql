-- MCP connector step 3 (docs/plans/2026-11-29-mcp-connector.md §6, ADR-050; lead decision L1): the venue's switch for the Claude connector.
--   public.tenant_connector_event        append-only; one row per real flip; read by owner and admin of the tenant; nobody writes it directly.
--   app.connector_enabled(tenant)        the newest row's value, else false (off by default, tenant #1 included). Every caller goes through it:
--                                        SP5 later redefines it as feature_enabled(t, 'connector') and <the newest event> (plan §6).
--   public.set_connector_enabled(bool)   owner or admin (app.role(), so aal2 for a gated admin); a no-op flip writes nothing; a real flip writes
--                                        one event and one audit row tenant.connector_enabled or tenant.connector_disabled, after {"enabled": bool}.
-- Turning it off deletes nothing: the grants stay and their calls are refused (plan §6).

create table public.tenant_connector_event (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenant (id),
  enabled boolean not null,
  created_by uuid not null references public.app_user (id),
  created_at timestamptz not null default clock_timestamp()
);
create index tenant_connector_event_tenant_idx on public.tenant_connector_event (tenant_id, id desc);

create trigger tenant_connector_event_append_only
  before update or delete on public.tenant_connector_event
  for each row execute function app.append_only();
create trigger tenant_connector_event_no_truncate
  before truncate on public.tenant_connector_event
  for each statement execute function app.append_only_truncate();

alter table public.tenant_connector_event enable row level security;
revoke all on public.tenant_connector_event from anon, authenticated, service_role;
grant select on public.tenant_connector_event to authenticated;
create policy tenant_connector_event_select on public.tenant_connector_event for select to authenticated
  using (tenant_id = (select app.tenant_id()) and (select app.role()) in ('owner', 'admin'));

create function app.connector_enabled(p_tenant uuid) returns boolean
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select coalesce((select e.enabled from public.tenant_connector_event e where e.tenant_id = p_tenant order by e.id desc limit 1), false)
$$;
revoke all on function app.connector_enabled(uuid) from public, anon, authenticated, service_role;

create function public.set_connector_enabled(p_enabled boolean) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_actor uuid;
begin
  if coalesce((select app.role())::text, '') not in ('owner', 'admin') then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if p_enabled is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_tenant := app.tenant_id();
  v_actor := app.app_user_id();
  perform pg_advisory_xact_lock(hashtextextended('connector-switch:' || v_tenant::text, 0));
  if app.connector_enabled(v_tenant) = p_enabled then
    return jsonb_build_object('changed', false, 'enabled', p_enabled);
  end if;
  insert into public.tenant_connector_event (tenant_id, enabled, created_by) values (v_tenant, p_enabled, v_actor);
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'tenant', v_tenant, case when p_enabled then 'tenant.connector_enabled' else 'tenant.connector_disabled' end,
            jsonb_build_object('enabled', p_enabled), v_actor);
  return jsonb_build_object('changed', true, 'enabled', p_enabled);
end
$$;
revoke all on function public.set_connector_enabled(boolean) from public, anon, authenticated, service_role;
grant execute on function public.set_connector_enabled(boolean) to authenticated;

-- The audit check: the union of every value on main (20261206210200) plus the two switch actions. The entity type tenant exists already.
alter table public.audit_event drop constraint audit_event_action_check;
alter table public.audit_event
  add constraint audit_event_action_check
    check (action in ('invoice.approved', 'invoice.rejected', 'invoice.duplicate_cleared',
                      'ingredient.allergens_confirmed', 'recipe.deactivated', 'recipe.reactivated',
                      'tenant.settings_changed', 'payable.status_changed', 'payable.payment_reversed',
                      'app_user.created', 'app_user.updated', 'app_user.deactivated',
                      'app_user.reactivated', 'app_user.pin_set', 'device_enrolment.created',
                      'venue_device.enrolled', 'venue_device.revoked', 'venue_device.unlocked',
                      'count_session.closed', 'count_session.cancelled', 'ingredient.critical_changed',
                      'staff_meal_rule.created', 'staff_meal_rule.updated',
                      'ingredient.rules_changed', 'supplier.delivery_changed', 'recipe.rules_changed',
                      'menu_item.created', 'menu_item.updated', 'dining_table.created',
                      'dining_table.updated', 'table_session.covers_changed', 'sale_settings.changed',
                      'tenant.demo_data_loaded', 'tenant.demo_data_removed', 'reservation_settings.changed',
                      'app_user.mfa_enrolled', 'app_user.mfa_unenrolled', 'app_user.mfa_reset',
                      'app_user.mfa_reset_failed', 'app_user.pin_set_failed', 'tenant.mfa_enforcement_changed',
                      'app_user.mfa_locked', 'invoice.imported_xml', 'invoice.replaced_by_xml',
                      'stock.opening_posted', 'stock.opening_reversed',
                      'tenant.connector_enabled', 'tenant.connector_disabled'));
