-- SP5 PR 1 (docs/plans/2026-12-03-sp5-entitlements.md §2, ADR-039; platform plan §4.1): the feature catalogue, plans, and the tenant's
-- append-only entitlement history. Nothing here refuses anything yet: every tenant has the plan legacy-full (every feature) and, with no
-- mode row, runs in observe. PR 2 adds the checks at the entry points.
--   platform.feature                       catalogue: key, kind (module | metered | release), requires, switchable (core and exports are not)
--   platform.plan, platform.plan_feature   tiers (labels are placeholders until FD3) and what each includes; legacy-full = everything
--   public.tenant_subscription_event       append-only; current plan = newest row with effective_at <= now()
--   public.tenant_feature_override         append-only; newest unexpired row per key wins over the plan
--   public.tenant_entitlement_mode_event   append-only; newest row wins; no row = observe (plan §9 choice 1)
--   app.entitlement_observation            one counter row per tenant x feature x entry point x Rome day (plan §9 choice 4)
-- Writers: the console functions (PR 3) and the tenant insert trigger below; nobody else writes these tables.

-- 1. Catalogue (no tenant_id; the platform schema has no usage for any API role) ------------------------------------------------------------------
create table platform.feature (
  key text primary key
    check (key ~ '^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)?$' or key ~ '^release:[a-z0-9][a-z0-9_-]{0,62}$'),
  kind text not null check (kind in ('module', 'metered', 'release')),
  requires text[] not null default '{}',
  switchable boolean not null default true,
  constraint feature_release_kind check ((kind = 'release') = (key like 'release:%')),
  constraint feature_requires_not_self check (not (key = any (requires)))
);

create table platform.plan (
  key text primary key check (key ~ '^[a-z0-9][a-z0-9-]{0,62}$'),
  label text not null check (length(label) between 1 and 80),
  is_active boolean not null default true,
  created_at timestamptz not null default clock_timestamp()
);

create table platform.plan_feature (
  plan_key text not null references platform.plan (key),
  feature_key text not null references platform.feature (key),
  monthly_limit numeric check (monthly_limit is null or monthly_limit >= 0),
  primary key (plan_key, feature_key)
);

alter table platform.feature enable row level security;
alter table platform.plan enable row level security;
alter table platform.plan_feature enable row level security;
revoke all on platform.feature, platform.plan, platform.plan_feature from public, anon, authenticated, service_role, platform_staff;

-- Today's modules (plan §1). requires: what must also be on for the key to resolve on.
insert into platform.feature (key, kind, requires, switchable) values
  ('core', 'module', '{}', false),
  ('invoices', 'module', '{}', true),
  ('invoices.extraction', 'metered', '{invoices}', true),
  ('costing', 'module', '{}', true),
  ('payables', 'module', '{invoices}', true),
  ('stock', 'module', '{}', true),
  ('alerts', 'module', '{}', true),
  ('production', 'module', '{}', true),
  ('orders', 'module', '{}', true),
  ('kitchen', 'module', '{orders}', true),
  ('offline', 'module', '{orders}', true),
  ('day_close', 'module', '{orders}', true),
  ('reports', 'module', '{}', true),
  ('push_forecast', 'module', '{}', true),
  ('exports', 'module', '{}', false),
  ('reservations', 'module', '{}', true),
  ('weight_sales', 'module', '{orders}', true),
  ('connector', 'module', '{}', true),
  ('demo_data', 'module', '{}', true),
  ('multi_venue', 'module', '{}', true);

-- legacy-full: every module and metered feature (a later module adds itself here; release keys are set per tenant, never in a plan), no limits (tenant #1 and every tenant until SP7). The tiers are placeholders (FD3): labels, contents and limits
-- are the founder's; the contents follow plan §4.2 as a starting point, and no limit is set.
insert into platform.plan (key, label) values
  ('legacy-full', 'Completo (storico)'),
  ('tier-1', 'Piano 1 (provvisorio)'),
  ('tier-2', 'Piano 2 (provvisorio)'),
  ('tier-3', 'Piano 3 (provvisorio)');
insert into platform.plan_feature (plan_key, feature_key) select 'legacy-full', f.key from platform.feature f where f.kind <> 'release';
insert into platform.plan_feature (plan_key, feature_key)
  select p.plan_key, k.key
    from (values ('tier-1'), ('tier-2'), ('tier-3')) p (plan_key)
    cross join unnest(array['core', 'invoices', 'invoices.extraction', 'costing', 'payables', 'stock', 'alerts', 'reports', 'exports',
                            'connector']) k (key);
insert into platform.plan_feature (plan_key, feature_key)
  select p.plan_key, k.key
    from (values ('tier-2'), ('tier-3')) p (plan_key)
    cross join unnest(array['production', 'orders', 'kitchen', 'offline', 'day_close', 'push_forecast', 'reservations', 'weight_sales']) k (key);
insert into platform.plan_feature (plan_key, feature_key) values ('tier-3', 'multi_venue');

-- 2. The tenant's history (public, tenant_id + RLS; read by owner and admin of the tenant; no API role writes) ------------------------------------
create table public.tenant_subscription_event (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenant (id),
  plan_key text not null references platform.plan (key),
  kind text not null check (kind in ('migrated', 'provisioned', 'trial_started', 'plan_changed')),
  trial_ends_at timestamptz,
  -- now() (the transaction's start), so a tenant created and checked in one transaction already has its plan.
  effective_at timestamptz not null default now(),
  created_by_staff uuid,
  created_at timestamptz not null default clock_timestamp()
);
create index tenant_subscription_event_tenant_idx on public.tenant_subscription_event (tenant_id, effective_at desc, id desc);

create table public.tenant_feature_override (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenant (id),
  feature_key text not null references platform.feature (key),
  enabled boolean not null,
  monthly_limit numeric check (monthly_limit is null or monthly_limit >= 0),
  reason_code text not null check (reason_code ~ '^[a-z][a-z0-9_]{0,63}$'),
  expires_at timestamptz,
  created_by_staff uuid,
  created_at timestamptz not null default clock_timestamp()
);
create index tenant_feature_override_tenant_idx on public.tenant_feature_override (tenant_id, feature_key, id desc);

create table public.tenant_entitlement_mode_event (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenant (id),
  mode text not null check (mode in ('observe', 'enforce')),
  created_by_staff uuid,
  created_at timestamptz not null default clock_timestamp()
);
create index tenant_entitlement_mode_event_tenant_idx on public.tenant_entitlement_mode_event (tenant_id, id desc);

do $$
declare
  v_table text;
begin
  foreach v_table in array array['tenant_subscription_event', 'tenant_feature_override', 'tenant_entitlement_mode_event'] loop
    execute format('create trigger %1$s_append_only before update or delete on public.%1$s for each row execute function app.append_only()', v_table);
    execute format('create trigger %1$s_no_truncate before truncate on public.%1$s for each statement execute function app.append_only_truncate()', v_table);
    execute format('alter table public.%s enable row level security', v_table);
    execute format('revoke all on public.%s from anon, authenticated, service_role', v_table);
    execute format('grant select on public.%s to authenticated', v_table);
    execute format('create policy %1$s_select on public.%1$s for select to authenticated using (tenant_id = (select app.tenant_id()) and (select app.role()) in (''owner'', ''admin''))', v_table);
  end loop;
end
$$;

-- core and exports can never be switched off (plan §9 choice 2): an override to false is refused for every writer.
create function app.feature_override_guard() returns trigger
  language plpgsql
  set search_path = ''
as $$
begin
  if not new.enabled and exists (select 1 from platform.feature f where f.key = new.feature_key and not f.switchable) then
    raise exception 'feature_not_switchable' using errcode = '22023';
  end if;
  return new;
end
$$;
revoke all on function app.feature_override_guard() from public, anon, authenticated, service_role;
create trigger tenant_feature_override_guard before insert on public.tenant_feature_override
  for each row execute function app.feature_override_guard();

-- Every tenant gets legacy-full: existing ones now (kind migrated), new ones on insert (kind provisioned) until SP7's trial (plan §9 choice 3).
insert into public.tenant_subscription_event (tenant_id, plan_key, kind) select t.id, 'legacy-full', 'migrated' from public.tenant t order by t.created_at, t.id;

create function app.tenant_provision_plan() returns trigger
  language plpgsql
  security definer
  set search_path = ''
as $$
begin
  insert into public.tenant_subscription_event (tenant_id, plan_key, kind) values (new.id, 'legacy-full', 'provisioned');
  return null;
end
$$;
revoke all on function app.tenant_provision_plan() from public, anon, authenticated, service_role;
create trigger tenant_provision_plan after insert on public.tenant for each row execute function app.tenant_provision_plan();

-- 3. The observation log (schema app; SP5 test 8 lists it in the non-public catalogue) ------------------------------------------------------------
create table app.entitlement_observation (
  tenant_id uuid not null references public.tenant (id),
  feature_key text not null references platform.feature (key),
  entry text not null check (entry ~ '^[a-z0-9][a-z0-9_./:\[\]-]{0,119}$'),
  day date not null,
  hits bigint not null default 1 check (hits > 0),
  first_at timestamptz not null default clock_timestamp(),
  last_at timestamptz not null default clock_timestamp(),
  primary key (tenant_id, feature_key, entry, day)
);
alter table app.entitlement_observation enable row level security;
revoke all on app.entitlement_observation from public, anon, authenticated, service_role;
