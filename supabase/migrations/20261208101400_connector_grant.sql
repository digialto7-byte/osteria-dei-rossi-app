-- MCP connector step 4 (docs/plans/2026-11-29-mcp-connector.md §2.2, §5.3, §5.4; ADR-050; lead decision L1; founder decisions F2, F6): the consent grant.
-- The tenant of a connector token comes from the grant the person made on our consent page, never from the browser session (plan §2.2):
--   public.connector_grant                       one row per consent. It changes only once, by revocation (revoked_at and revoked_by, from null to a
--                                                value); it is never deleted. No API role reads it directly: connector_grants() is the read, and PR 2
--                                                gives the access-token hook (supabase_auth_admin) its select.
--   app.connector_roles()                        {owner, admin}: the one place that says who may use the connector (chef and waiter later, plan §4.3).
--   app.connector_grant_days()                   30 (F2). app.connector_grant_hourly_cap(): 10 grants an hour per login (plan §5.4).
--   public.connector_grant(tenant, client, name) the consent route's write: an aal2 session; an active e-mail membership of that tenant whose role is
--                                                in connector_roles(); the switch on; under the cap. Writes connector_grant.created
--                                                after {"client": name, "expires_at": …}. The tenant is a parameter because the consent session may
--                                                have no tenant claim (a login with several venues).
--   public.connector_revoke(id)                  owner or admin of the grant's tenant (app.role()); after {"by": self | owner | admin, "reason": "manual"};
--                                                another tenant's grant is not found; an already revoked grant is a no-op. It answers whether the
--                                                grant was the caller's own and its client id, so the route can also end that login's Supabase grant.
--   public.connector_grants()                    owner or admin: the tenant's grants, newest first (who, the client, mine, the status).

create function app.connector_roles() returns public.app_role[] language sql immutable set search_path = '' as $$ select array['owner', 'admin']::public.app_role[] $$;
create function app.connector_grant_days() returns integer language sql immutable set search_path = '' as $$ select 30 $$;
create function app.connector_grant_hourly_cap() returns integer language sql immutable set search_path = '' as $$ select 10 $$;
revoke all on function app.connector_roles(), app.connector_grant_days(), app.connector_grant_hourly_cap() from public, anon, authenticated, service_role;

create table public.connector_grant (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenant (id),
  auth_id uuid not null references auth.users (id),
  app_user_id uuid not null references public.app_user (id),
  client_id text not null constraint connector_grant_client_id_check check (length(btrim(client_id)) between 1 and 200),
  client_name text not null constraint connector_grant_client_name_check check (length(btrim(client_name)) between 1 and 100),
  granted_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null,
  revoked_at timestamptz,
  revoked_by uuid references public.app_user (id),
  constraint connector_grant_expiry_check check (expires_at > granted_at),
  constraint connector_grant_revoked_check check ((revoked_at is null) = (revoked_by is null))
);
-- The hook's lookup (PR 2): the newest unrevoked grant per login and client.
create index connector_grant_login_idx on public.connector_grant (auth_id, client_id, granted_at desc);
create index connector_grant_tenant_idx on public.connector_grant (tenant_id, granted_at desc);

create function app.connector_grant_guard() returns trigger
  language plpgsql
  set search_path = ''
as $$
begin
  -- The one sanctioned change: a revocation, once, with every other column unchanged.
  if old.revoked_at is null and new.revoked_at is not null and new.revoked_by is not null
     and (to_jsonb(new) - 'revoked_at' - 'revoked_by') = (to_jsonb(old) - 'revoked_at' - 'revoked_by') then
    return new;
  end if;
  raise exception 'connector_grant_immutable' using errcode = 'P0001';
end
$$;
revoke all on function app.connector_grant_guard() from public, anon, authenticated, service_role;
create trigger connector_grant_guard
  before update on public.connector_grant
  for each row execute function app.connector_grant_guard();
create trigger connector_grant_no_delete
  before delete on public.connector_grant
  for each row execute function app.append_only();
create trigger connector_grant_no_truncate
  before truncate on public.connector_grant
  for each statement execute function app.append_only_truncate();

alter table public.connector_grant enable row level security;
revoke all on public.connector_grant from anon, authenticated, service_role;

create function public.connector_grant(p_tenant uuid, p_client_id text, p_client_name text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_member uuid;
  v_id uuid;
  v_granted timestamptz;
  v_expires timestamptz;
begin
  if p_tenant is null or length(btrim(coalesce(p_client_id, ''))) not between 1 and 200
     or length(btrim(coalesce(p_client_name, ''))) not between 1 and 100 then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  if app.jwt_aal() <> 'aal2' then
    raise exception 'mfa_required' using errcode = 'P0001';
  end if;
  select u.id into v_member from public.app_user u
   where u.auth_id = auth.uid() and u.tenant_id = p_tenant and u.is_active and u.login_method = 'email'
     and u.role = any (app.connector_roles());
  if v_member is null then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if not app.connector_enabled(p_tenant) then
    raise exception 'connector_disabled' using errcode = 'P0001';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('connector-grant:' || auth.uid()::text, 0));
  if (select count(*) from public.connector_grant g where g.auth_id = auth.uid() and g.granted_at > clock_timestamp() - interval '1 hour')
     >= app.connector_grant_hourly_cap() then
    raise exception 'rate_limited' using errcode = 'P0001';
  end if;
  v_granted := clock_timestamp();
  v_expires := v_granted + make_interval(days => app.connector_grant_days());
  insert into public.connector_grant (tenant_id, auth_id, app_user_id, client_id, client_name, granted_at, expires_at)
    values (p_tenant, auth.uid(), v_member, btrim(p_client_id), btrim(p_client_name), v_granted, v_expires)
    returning id into v_id;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (p_tenant, 'connector_grant', v_id, 'connector_grant.created',
            jsonb_build_object('client', btrim(p_client_name), 'expires_at', v_expires), v_member);
  return jsonb_build_object('id', v_id, 'expiresAt', v_expires);
end
$$;

create function public.connector_revoke(p_grant uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_role text;
  v_tenant uuid;
  v_actor uuid;
  g record;
begin
  v_role := coalesce((select app.role())::text, '');
  if v_role not in ('owner', 'admin') then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  v_tenant := app.tenant_id();
  v_actor := app.app_user_id();
  select c.id, c.auth_id, c.client_id, c.revoked_at into g from public.connector_grant c where c.id = p_grant and c.tenant_id = v_tenant for update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if g.revoked_at is not null then
    return jsonb_build_object('changed', false);
  end if;
  update public.connector_grant set revoked_at = clock_timestamp(), revoked_by = v_actor where id = p_grant;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'connector_grant', p_grant, 'connector_grant.revoked',
            jsonb_build_object('by', case when g.auth_id = auth.uid() then 'self' else v_role end, 'reason', 'manual'), v_actor);
  return jsonb_build_object('changed', true, 'self', g.auth_id = auth.uid(), 'clientId', g.client_id);
end
$$;

create function public.connector_grants() returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if coalesce((select app.role())::text, '') not in ('owner', 'admin') then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  v_tenant := app.tenant_id();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', g.id, 'userName', u.display_name, 'clientName', g.client_name, 'mine', g.auth_id = auth.uid(),
             'grantedAt', g.granted_at, 'expiresAt', g.expires_at, 'revokedAt', g.revoked_at,
             'status', case when g.revoked_at is not null then 'revoked' when g.expires_at <= clock_timestamp() then 'expired' else 'active' end)
           order by g.granted_at desc, g.id)
      from public.connector_grant g join public.app_user u on u.id = g.app_user_id
     where g.tenant_id = v_tenant), '[]'::jsonb);
end
$$;

revoke all on function public.connector_grant(uuid, text, text), public.connector_revoke(uuid), public.connector_grants()
  from public, anon, authenticated, service_role;
grant execute on function public.connector_grant(uuid, text, text), public.connector_revoke(uuid), public.connector_grants() to authenticated;

-- The audit checks: connector_grant joins the entity types (the union on main, 20261206210200) and its two actions join the list of 20261208101300.
alter table public.audit_event
  drop constraint audit_event_entity_type_check,
  drop constraint audit_event_action_check;
alter table public.audit_event
  add constraint audit_event_entity_type_check
    check (entity_type in ('invoice', 'ingredient', 'recipe', 'tenant', 'payable', 'app_user',
                           'venue_device', 'device_enrolment', 'count_session', 'staff_meal_rule', 'supplier',
                           'menu_item', 'dining_table', 'table_session', 'sale_settings', 'reservation_settings',
                           'stock_opening', 'connector_grant')),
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
                      'tenant.connector_enabled', 'tenant.connector_disabled',
                      'connector_grant.created', 'connector_grant.revoked'));
