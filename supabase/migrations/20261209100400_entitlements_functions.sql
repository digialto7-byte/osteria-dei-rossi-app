-- SP5 PR 1 (docs/plans/2026-12-03-sp5-entitlements.md §2–§4, ADR-039; lead notes L1–L3): how a tenant's features resolve, and the two entry
-- points that refuse or log.
--   app.tenant_plan(t)                   newest subscription event with effective_at <= now(), else null
--   app.entitlement_mode(t)              newest mode event, else 'observe'
--   app.feature_enabled(t, key)          non-switchable keys: on; else newest unexpired override, else the plan's row, else off; and every key
--                                        in requires (followed recursively) on as well
--   app.feature_limit(t, key)            newest unexpired override's limit, else the plan's, else null (counting is SP11)
--   app.features(t)                      the keys the UI may show: enabled keys, plus every module and metered key while in observe
--   app.require_feature_for(t, key, e)   enabled → ok; enforce → P0001 feature_disabled (DETAIL = key); observe → one idempotent upsert into
--                                        app.entitlement_observation and ok. Either way it marks the key as checked for the transaction
--                                        (app.feature_checked, a GUC named from the key's md5), so PR 2's direct-write trigger never checks a second time (L1).
--   app.require_feature(key, e)          the same for the caller's tenant (app.tenant_id()); no tenant → 42501
--   public.feature_check(key, entry)     withApi's RPC: authenticated with a tenant JWT only, the tenant from the JWT (never a parameter), never
--                                        for a connector token (L3); answers 'allowed' or 'observed', or raises like require_feature
--   public.my_features()                 /api/me's features (keys only, no money)
--   app.connector_switch(t)              the venue's own choice only: its newest switch event, else false (review of PR 1)
--   app.connector_enabled(t)             redefined (connector plan §6): the feature, or observe, and app.connector_switch(t)
--   public.set_connector_enabled, public.connector_state
--                                        re-created to read app.connector_switch: a flip compares with and shows the venue's own choice, never
--                                        the plan, so an off flip is recorded while the plan has no connector, and a plan change never turns the
--                                        connector back on against the owner's last choice. The rest of each body is unchanged.

create function app.tenant_plan(p_tenant uuid) returns text
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select e.plan_key
    from public.tenant_subscription_event e
   where e.tenant_id = p_tenant and e.effective_at <= now()
   order by e.effective_at desc, e.id desc
   limit 1
$$;

create function app.entitlement_mode(p_tenant uuid) returns text
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select coalesce((select m.mode from public.tenant_entitlement_mode_event m where m.tenant_id = p_tenant order by m.id desc limit 1), 'observe')
$$;

-- One key, without its requires.
create function app.feature_direct(p_tenant uuid, p_key text) returns boolean
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select case
    when not exists (select 1 from platform.feature f where f.key = p_key) then false
    when exists (select 1 from platform.feature f where f.key = p_key and not f.switchable) then true
    else coalesce(
      (select o.enabled from public.tenant_feature_override o
        where o.tenant_id = p_tenant and o.feature_key = p_key and (o.expires_at is null or o.expires_at > now())
        order by o.id desc limit 1),
      exists (select 1 from platform.plan_feature pf where pf.plan_key = app.tenant_plan(p_tenant) and pf.feature_key = p_key))
  end
$$;

create function app.feature_enabled(p_tenant uuid, p_key text) returns boolean
  language sql
  stable
  security definer
  set search_path = ''
as $$
  with recursive needed (key, depth) as (
    select p_key, 0
    union
    select r.key, n.depth + 1
      from needed n
      join platform.feature f on f.key = n.key
      cross join lateral unnest(f.requires) r (key)
     where n.depth < 8
  )
  select p_tenant is not null and p_key is not null and coalesce(bool_and(app.feature_direct(p_tenant, n.key)), false)
    from needed n
$$;

create function app.feature_limit(p_tenant uuid, p_key text) returns numeric
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select coalesce(
    (select o.monthly_limit from public.tenant_feature_override o
      where o.tenant_id = p_tenant and o.feature_key = p_key and (o.expires_at is null or o.expires_at > now())
      order by o.id desc limit 1),
    (select pf.monthly_limit from platform.plan_feature pf where pf.plan_key = app.tenant_plan(p_tenant) and pf.feature_key = p_key))
$$;

create function app.features(p_tenant uuid) returns text[]
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select coalesce(array_agg(f.key order by f.key), '{}')
    from platform.feature f
   where p_tenant is not null
     and (app.feature_enabled(p_tenant, f.key) or (f.kind <> 'release' and app.entitlement_mode(p_tenant) = 'observe'))
$$;

-- The transaction-local mark that a key was checked (L1): a GUC per key (md5 of the key, so no two keys share a name), so PR 2's trigger can skip writes made inside a checked procedure.
create function app.feature_checked_name(p_key text) returns text
  language sql
  immutable
  set search_path = ''
as $$
  select 'sp5feature.k' || md5(p_key)
$$;

create function app.feature_checked(p_key text) returns boolean
  language sql
  stable
  set search_path = ''
as $$
  select coalesce(current_setting(app.feature_checked_name(p_key), true), '') = 'on'
$$;

create function app.require_feature_for(p_tenant uuid, p_key text, p_entry text) returns void
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_entry text := coalesce(p_entry, 'sql');
  v_day date := (clock_timestamp() at time zone 'Europe/Rome')::date;
begin
  if p_tenant is null then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if not exists (select 1 from platform.feature f where f.key = p_key) then
    raise exception 'unknown_feature' using errcode = '22023';
  end if;
  if not app.feature_enabled(p_tenant, p_key) then
    if app.entitlement_mode(p_tenant) = 'enforce' then
      raise exception 'feature_disabled' using errcode = 'P0001', detail = p_key;
    end if;
    -- At most 32 entry points per tenant, key and day (review of PR 1): a caller inventing entries cannot grow the log; the rest count as 'other'.
    if not exists (select 1 from app.entitlement_observation o
                    where o.tenant_id = p_tenant and o.feature_key = p_key and o.day = v_day and o.entry = v_entry)
       and (select count(*) from app.entitlement_observation o where o.tenant_id = p_tenant and o.feature_key = p_key and o.day = v_day) >= 32 then
      v_entry := 'other';
    end if;
    insert into app.entitlement_observation as o (tenant_id, feature_key, entry, day)
      values (p_tenant, p_key, v_entry, v_day)
      on conflict (tenant_id, feature_key, entry, day) do update set hits = o.hits + 1, last_at = clock_timestamp();
  end if;
  perform set_config(app.feature_checked_name(p_key), 'on', true);
end
$$;

create function app.require_feature(p_key text, p_entry text default null) returns void
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_feature_for(app.tenant_id(), p_key, p_entry);
end
$$;

revoke all on function app.tenant_plan(uuid), app.entitlement_mode(uuid), app.feature_direct(uuid, text), app.feature_enabled(uuid, text),
  app.feature_limit(uuid, text), app.features(uuid), app.feature_checked_name(text), app.feature_checked(text),
  app.require_feature_for(uuid, text, text), app.require_feature(text, text)
  from public, anon, authenticated, service_role;

create function public.feature_check(p_key text, p_entry text) returns text
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_enabled boolean;
begin
  if app.is_connector() or app.role() is null then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if p_entry is null or p_entry !~ '^[a-z0-9][a-z0-9_./:\[\]-]{0,119}$' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_tenant := app.tenant_id();
  v_enabled := app.feature_enabled(v_tenant, p_key);
  perform app.require_feature_for(v_tenant, p_key, p_entry);
  return case when v_enabled then 'allowed' else 'observed' end;
end
$$;

create function public.my_features() returns text[]
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
begin
  if app.is_connector() or app.role() is null then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  return app.features(app.tenant_id());
end
$$;

revoke all on function public.feature_check(text, text), public.my_features() from public, anon, authenticated, service_role;
grant execute on function public.feature_check(text, text), public.my_features() to authenticated;

-- The connector switch (connector plan §6): the plan or override says what the venue may use, the venue's own switch what it wants. While
-- the tenant is in observe the feature half counts as on (this function is STABLE and cannot log; the API logs through feature_check on the
-- connector routes, PR 2). Every caller (hook, connector_call_begin, consent) already goes through this function.
create function app.connector_switch(p_tenant uuid) returns boolean
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select coalesce((select e.enabled from public.tenant_connector_event e where e.tenant_id = p_tenant order by e.id desc limit 1), false)
$$;
revoke all on function app.connector_switch(uuid) from public, anon, authenticated, service_role;

create or replace function app.connector_enabled(p_tenant uuid) returns boolean
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select p_tenant is not null
     and (app.entitlement_mode(p_tenant) = 'observe' or app.feature_enabled(p_tenant, 'connector'))
     and app.connector_switch(p_tenant)
$$;
revoke all on function app.connector_enabled(uuid) from public, anon, authenticated, service_role;

-- Re-created from 20261208101300_connector_switch.sql with one change: the no-op test reads the venue's switch, not the combined value.
create or replace function public.set_connector_enabled(p_enabled boolean) returns jsonb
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
  if app.connector_switch(v_tenant) = p_enabled then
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

-- Re-created from 20261208101400_connector_grant.sql with one change: `enabled` is the venue's own switch (what the toggle shows).
create or replace function public.connector_state() returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
begin
  if coalesce((select app.role())::text, '') not in ('owner', 'admin') then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  return jsonb_build_object('enabled', app.connector_switch(app.tenant_id()), 'grants', public.connector_grants());
end
$$;
