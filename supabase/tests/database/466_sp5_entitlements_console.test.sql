-- SP5 PR 3 (docs/plans/2026-12-03-sp5-entitlements.md §5, §11): the console's entitlement read and three writes, called as the platform_staff role with a
-- console token. Each write runs app.require_console() first, appends one event row and one platform.audit_event with codes only; refusals write nothing.
-- Also the lead's §11 decisions: the connector booking procedures check reservations, and app.extraction_due() skips a tenant whose extraction is off in
-- enforce. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(63);

insert into auth.users (id, email) values
  ('a9000000-0000-4000-8000-000000000001', 'platform-admin@example.test'),
  ('a9000000-0000-4000-8000-000000000002', 'owner-a@example.test');
insert into public.tenant (id, name, vat_number, timezone) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000', 'Europe/Rome'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000000', 'Europe/Rome');
insert into platform.staff (auth_id, role) values ('a9000000-0000-4000-8000-000000000001', 'platform_admin');
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at, secret)
  values ('f9000000-0000-4000-8000-000000000001', 'a9000000-0000-4000-8000-000000000001', 'Principale', 'totp', 'verified', now(), now(), 'fake-secret-value');
insert into public.app_user (tenant_id, auth_id, role, display_name) values
  ('11111111-1111-4111-8111-111111111111', 'a9000000-0000-4000-8000-000000000002', 'owner', 'Titolare A');
-- Observations: one today, one 29 days ago (in), one 30 days ago (out), one for tenant B.
insert into app.entitlement_observation (tenant_id, feature_key, entry, day, hits) values
  ('11111111-1111-4111-8111-111111111111', 'stock', 'api/stock', (now() at time zone 'Europe/Rome')::date, 3),
  ('11111111-1111-4111-8111-111111111111', 'orders', 'sql', (now() at time zone 'Europe/Rome')::date - 29, 1),
  ('11111111-1111-4111-8111-111111111111', 'orders', 'api/menu', (now() at time zone 'Europe/Rome')::date - 30, 7),
  ('22222222-2222-4222-8222-222222222222', 'stock', 'api/stock', (now() at time zone 'Europe/Rome')::date, 5);

create function pg_temp.token(p_auth uuid, p_role text, p_aal text) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_auth, 'role', p_role, 'aal', p_aal)::text, true)
$$;
create function pg_temp.out(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
create function pg_temp.j(p_sql text) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  execute p_sql into r;
  return r;
end $$;
create function pg_temp.keys(p jsonb) returns setof text language sql immutable as $$
  with recursive walk(v) as (
    select p
    union all
    select c.v from walk w, lateral (
      select e.value as v from jsonb_each(case when jsonb_typeof(w.v) = 'object' then w.v else '{}' end) e
      union all
      select a.value from jsonb_array_elements(case when jsonb_typeof(w.v) = 'array' then w.v else '[]' end) a) c)
  select e.key from walk w, jsonb_each(case when jsonb_typeof(w.v) = 'object' then w.v else '{}' end) e
$$;
create temp table answer (fn text primary key, body jsonb);
grant all on answer to public;
grant usage on schema extensions to platform_staff;

-- 1. Grants: platform_staff only -------------------------------------------------------------------------------------------------------------------------------------------
select is((select count(*)::int from unnest(array[
            'public.platform_tenant_entitlements(uuid)', 'public.platform_set_plan(uuid,text)',
            'public.platform_set_feature_override(uuid,text,boolean,text,timestamp with time zone)', 'public.platform_set_entitlement_mode(uuid,text)']) f,
          unnest(array['anon', 'authenticated', 'service_role']) r
          where has_function_privilege(r, f, 'execute')), 0, 'no API role but platform_staff executes the four console functions');
select is((select count(*)::int from unnest(array[
            'public.platform_tenant_entitlements(uuid)', 'public.platform_set_plan(uuid,text)',
            'public.platform_set_feature_override(uuid,text,boolean,text,timestamp with time zone)', 'public.platform_set_entitlement_mode(uuid,text)']) f
          where has_function_privilege('platform_staff', f, 'execute')), 4, 'platform_staff executes all four');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace
            and p.proname in ('platform_tenant_entitlements', 'platform_set_plan', 'platform_set_feature_override', 'platform_set_entitlement_mode')
            and p.prosecdef and p.proconfig @> array['search_path=""']), 4, 'all four are security definer with an empty search_path');

-- 2. require_console first: an owner, an aal1 console token and no token are refused, and nothing is written ------------------------------------------------------------
select pg_temp.token('a9000000-0000-4000-8000-000000000002', 'authenticated', 'aal2');
select is(pg_temp.out($$select public.platform_set_entitlement_mode('11111111-1111-4111-8111-111111111111', 'enforce')$$), '42501 console_required',
  'an owner token is refused 42501 (as postgres, so the grant does not hide it)');
select is(pg_temp.out($$select public.platform_tenant_entitlements('11111111-1111-4111-8111-111111111111')$$), '42501 console_required', 'the read too');
select pg_temp.token('a9000000-0000-4000-8000-000000000001', 'platform_staff', 'aal1');
select is(pg_temp.out($$select public.platform_set_plan('11111111-1111-4111-8111-111111111111', 'tier-1')$$), 'P0001 mfa_required', 'an aal1 console token is refused');
select is(pg_temp.out($$select public.platform_set_feature_override('11111111-1111-4111-8111-111111111111', 'stock', false, 'trial', null)$$), 'P0001 mfa_required',
  'the override too');
select is((select count(*)::int from public.tenant_entitlement_mode_event) + (select count(*)::int from public.tenant_feature_override)
          + (select count(*)::int from public.tenant_subscription_event where kind = 'plan_changed') + (select count(*)::int from platform.audit_event), 0,
  'the refused calls wrote nothing');

-- 3. The read ------------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.token('a9000000-0000-4000-8000-000000000001', 'platform_staff', 'aal2');
set local role platform_staff;
insert into answer values ('read0', public.platform_tenant_entitlements('11111111-1111-4111-8111-111111111111'));
reset role;
select is((select array_agg(distinct k order by k) from answer, pg_temp.keys(body) k where fn = 'read0'),
  array['day', 'enabled', 'entry', 'featureKey', 'features', 'hits', 'inPlan', 'key', 'kind', 'label', 'lastAt', 'mode', 'observations', 'override',
        'plan', 'plans', 'switchable', 'tenantId'],
  'the read has exactly the TenantEntitlements keys (no cost, no person; a live override''s three keys are checked below)');
select is((select body #>> '{plan,key}' from answer where fn = 'read0'), 'legacy-full', 'the current plan is legacy-full');
select is((select body ->> 'mode' from answer where fn = 'read0'), 'observe', 'no mode row reads observe');
select is((select jsonb_array_length(body -> 'features') from answer where fn = 'read0'), (select count(*)::int from platform.feature), 'one row per catalogue feature');
select is((select count(*)::int from answer, jsonb_array_elements(body -> 'features') f where fn = 'read0' and (f ->> 'enabled')::boolean and (f ->> 'inPlan')::boolean
            and f -> 'override' = 'null'::jsonb), (select count(*)::int from platform.feature where kind <> 'release'), 'legacy-full: every module on, in the plan, no override');
select is((select string_agg(p ->> 'key', ',' order by p ->> 'key') from answer, jsonb_array_elements(body -> 'plans') p where fn = 'read0'),
  'legacy-full,tier-1,tier-2,tier-3', 'the active plans, for the select');
select is((select string_agg((o ->> 'featureKey') || ':' || (o ->> 'entry') || ':' || (o ->> 'hits'), ',' order by o ->> 'day' desc) from answer, jsonb_array_elements(body -> 'observations') o
            where fn = 'read0'), 'stock:api/stock:3,orders:sql:1', 'the last 30 Rome days of this tenant''s observations, newest first (30 days ago and tenant B left out)');
select is(pg_temp.out($$select public.platform_tenant_entitlements('99999999-9999-4999-8999-999999999999')$$), 'P0002 tenant_not_found', 'an unknown tenant is 404');

-- 4. platform_set_plan ---------------------------------------------------------------------------------------------------------------------------------------------------
set local role platform_staff;
insert into answer values ('plan1', public.platform_set_plan('11111111-1111-4111-8111-111111111111', 'tier-1'));
reset role;
select is((select body from answer where fn = 'plan1'), '{"changed": true, "planKey": "tier-1"}'::jsonb, 'the plan changes');
select is((select count(*)::int from public.tenant_subscription_event e where e.tenant_id = '11111111-1111-4111-8111-111111111111' and e.kind = 'plan_changed'
            and e.plan_key = 'tier-1' and e.created_by_staff = 'a9000000-0000-4000-8000-000000000001'), 1, 'one plan_changed event, by the console admin');
select is(app.tenant_plan('11111111-1111-4111-8111-111111111111'), 'tier-1', 'and it is the current plan');
select is((select count(*)::int from platform.audit_event a where a.action = 'tenant.plan_changed' and a.origin = 'console'
            and a.tenant_id = '11111111-1111-4111-8111-111111111111' and a.actor_auth_id = 'a9000000-0000-4000-8000-000000000001'
            and a.detail = '{"tenantId": "11111111-1111-4111-8111-111111111111", "planKey": "tier-1"}'), 1, 'one tenant.plan_changed audit row with keys only');
set local role platform_staff;
insert into answer values ('plan2', public.platform_set_plan('11111111-1111-4111-8111-111111111111', 'tier-1'));
reset role;
select is((select body from answer where fn = 'plan2'), '{"changed": false, "planKey": "tier-1"}'::jsonb, 'the same plan again changes nothing');
select is((select count(*)::int from platform.audit_event where action = 'tenant.plan_changed'), 1, 'and writes no second audit row');
select is(pg_temp.out($$select public.platform_set_plan('11111111-1111-4111-8111-111111111111', 'tier-9')$$), '22023 plan_unknown', 'an unknown plan is refused');
update platform.plan set is_active = false where key = 'tier-3';
select is(pg_temp.out($$select public.platform_set_plan('11111111-1111-4111-8111-111111111111', 'tier-3')$$), '22023 plan_unknown', 'an inactive plan too');
update platform.plan set is_active = true where key = 'tier-3';
select is(pg_temp.out($$select public.platform_set_plan('99999999-9999-4999-8999-999999999999', 'tier-1')$$), 'P0002 tenant_not_found', 'an unknown tenant is refused');

-- 5. platform_set_feature_override ---------------------------------------------------------------------------------------------------------------------------------------
set local role platform_staff;
insert into answer values ('ov1', public.platform_set_feature_override('11111111-1111-4111-8111-111111111111', 'orders', true, 'trial_extension',
  date_trunc('second', now()) + interval '7 days'));
reset role;
select is((select body - 'expiresAt' from answer where fn = 'ov1'), '{"featureKey": "orders", "enabled": true}'::jsonb, 'the override is set');
select is((select count(*)::int from public.tenant_feature_override o where o.tenant_id = '11111111-1111-4111-8111-111111111111' and o.feature_key = 'orders'
            and o.enabled and o.reason_code = 'trial_extension' and o.expires_at is not null and o.monthly_limit is null
            and o.created_by_staff = 'a9000000-0000-4000-8000-000000000001'), 1, 'one override row, by the console admin');
select ok(app.feature_enabled('11111111-1111-4111-8111-111111111111', 'orders'), 'orders is on although tier-1 lacks it');
select is((select a.detail from platform.audit_event a where a.action = 'tenant.feature_override_set'),
  '{"tenantId": "11111111-1111-4111-8111-111111111111", "featureKey": "orders", "enabled": true, "reasonCode": "trial_extension", "hasExpiry": true}'::jsonb,
  'one tenant.feature_override_set audit row: key, boolean, reason code, whether it expires (no date, no free text)');
select is(pg_temp.out($$select public.platform_set_feature_override('11111111-1111-4111-8111-111111111111', 'core', false, 'trial', null)$$),
  '22023 feature_not_switchable', 'core cannot be switched');
select is(pg_temp.out($$select public.platform_set_feature_override('11111111-1111-4111-8111-111111111111', 'exports', true, 'trial', null)$$),
  '22023 feature_not_switchable', 'nor exports, even to on');
select is(pg_temp.out($$select public.platform_set_feature_override('11111111-1111-4111-8111-111111111111', 'nope', true, 'trial', null)$$),
  '22023 feature_unknown', 'an unknown key is refused');
select is(pg_temp.out($$select public.platform_set_feature_override('11111111-1111-4111-8111-111111111111', 'stock', false, 'trial', now() - interval '1 minute')$$),
  '22023 expires_at_past', 'a past expiry is refused');
select is(pg_temp.out($$select public.platform_set_feature_override('11111111-1111-4111-8111-111111111111', 'stock', false, 'Free text!', null)$$),
  '22023 reason_code_invalid', 'a reason that is not a code is refused');
select is(pg_temp.out($$select public.platform_set_feature_override('11111111-1111-4111-8111-111111111111', 'stock', null, 'trial', null)$$),
  '22023 enabled_required', 'enabled must be given');
select is(pg_temp.out($$select public.platform_set_feature_override('99999999-9999-4999-8999-999999999999', 'stock', false, 'trial', null)$$),
  'P0002 tenant_not_found', 'an unknown tenant is refused');
select is((select count(*)::int from public.tenant_feature_override), 1, 'the refused overrides wrote no row');
select is((select count(*)::int from platform.audit_event where action = 'tenant.feature_override_set'), 1, 'and no audit row');
set local role platform_staff;
insert into answer values ('ov2', public.platform_set_feature_override('11111111-1111-4111-8111-111111111111', 'stock', false, 'unpaid', null));
insert into answer values ('read1', public.platform_tenant_entitlements('11111111-1111-4111-8111-111111111111'));
reset role;
select is((select a.detail ->> 'hasExpiry' from platform.audit_event a where a.action = 'tenant.feature_override_set' and a.detail ->> 'featureKey' = 'stock'), 'false',
  'an override without expiry says so');
select is((select f -> 'override' from answer, jsonb_array_elements(body -> 'features') f where fn = 'read1' and f ->> 'key' = 'stock'),
  '{"enabled": false, "reasonCode": "unpaid", "expiresAt": null}'::jsonb, 'the read shows the live override');
select is((select (f ->> 'enabled') || ',' || (f ->> 'inPlan') from answer, jsonb_array_elements(body -> 'features') f where fn = 'read1' and f ->> 'key' = 'stock'),
  'false,true', 'stock: in the plan, off by the override');
select is((select (f ->> 'enabled') || ',' || (f ->> 'inPlan') from answer, jsonb_array_elements(body -> 'features') f where fn = 'read1' and f ->> 'key' = 'production'),
  'false,false', 'production: not in tier-1, no override');
select is((select body #>> '{plan,key}' from answer where fn = 'read1'), 'tier-1', 'the read shows the new plan');
-- An expired override disappears from the read (the history stays).
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code, expires_at)
  values ('11111111-1111-4111-8111-111111111111', 'alerts', false, 'old', now() - interval '1 day');
set local role platform_staff;
insert into answer values ('read2', public.platform_tenant_entitlements('11111111-1111-4111-8111-111111111111'));
reset role;
select is((select f -> 'override' from answer, jsonb_array_elements(body -> 'features') f where fn = 'read2' and f ->> 'key' = 'alerts'), 'null'::jsonb,
  'an expired override is not shown as live');

-- 6. platform_set_entitlement_mode ---------------------------------------------------------------------------------------------------------------------------------------
set local role platform_staff;
insert into answer values ('mode0', public.platform_set_entitlement_mode('11111111-1111-4111-8111-111111111111', 'observe'));
reset role;
select is((select body from answer where fn = 'mode0'), '{"changed": false, "mode": "observe"}'::jsonb, 'observe on a tenant with no row changes nothing');
select is((select count(*)::int from public.tenant_entitlement_mode_event), 0, 'and writes no row');
set local role platform_staff;
insert into answer values ('mode1', public.platform_set_entitlement_mode('11111111-1111-4111-8111-111111111111', 'enforce'));
reset role;
select is((select body from answer where fn = 'mode1'), '{"changed": true, "mode": "enforce"}'::jsonb, 'enforce is set');
select is((select count(*)::int from public.tenant_entitlement_mode_event m where m.tenant_id = '11111111-1111-4111-8111-111111111111' and m.mode = 'enforce'
            and m.created_by_staff = 'a9000000-0000-4000-8000-000000000001'), 1, 'one mode event, by the console admin');
select is(app.entitlement_mode('11111111-1111-4111-8111-111111111111'), 'enforce', 'the tenant now enforces');
select is(app.entitlement_mode('22222222-2222-4222-8222-222222222222'), 'observe', 'tenant B is untouched');
select is((select a.detail from platform.audit_event a where a.action = 'tenant.entitlement_mode_changed'),
  '{"tenantId": "11111111-1111-4111-8111-111111111111", "mode": "enforce"}'::jsonb, 'one tenant.entitlement_mode_changed audit row');
select is(pg_temp.out($$select public.platform_set_entitlement_mode('11111111-1111-4111-8111-111111111111', 'off')$$), '22023 mode_invalid', 'an unknown mode is refused');
select is(pg_temp.out($$select public.platform_set_entitlement_mode('99999999-9999-4999-8999-999999999999', 'enforce')$$), 'P0002 tenant_not_found',
  'an unknown tenant is refused');

-- 7. The audit registry ---------------------------------------------------------------------------------------------------------------------------------------------------
select ok(platform.audit_actions() @> array['tenant.plan_changed', 'tenant.feature_override_set', 'tenant.entitlement_mode_changed'], 'the three actions are registered');
select ok(platform.audit_detail_keys() @> array['planKey', 'featureKey', 'enabled', 'reasonCode', 'hasExpiry'], 'and their detail keys');
select ok(not platform.audit_detail_ok('{"expiresAt": "2099-12-31T00:00:00Z"}'), 'a date is not an audit detail');

-- 8. §11 (a): the connector booking procedures check reservations ----------------------------------------------------------------------------------------------------------
select ok(pg_get_functiondef('public.connector_booking_prepare(jsonb)'::regprocedure) like '%app.require_feature_for(g.tenant_id, ''reservations'', ''connector_booking_prepare'')%',
  'connector_booking_prepare checks reservations for the grant''s tenant');
select ok(pg_get_functiondef('public.connector_booking_commit(text)'::regprocedure) like '%app.require_feature_for(g.tenant_id, ''reservations'', ''connector_booking_commit'')%',
  'connector_booking_commit too');
select ok(strpos(pg_get_functiondef('public.connector_booking_prepare(jsonb)'::regprocedure), 'require_feature_for')
          < strpos(pg_get_functiondef('public.connector_booking_prepare(jsonb)'::regprocedure), 'transaction_read_only'),
  'prepare checks before its read-only dry run, so an observation can be written');
select ok(strpos(pg_get_functiondef('public.connector_booking_commit(text)'::regprocedure), 'connector_grant_live')
          < strpos(pg_get_functiondef('public.connector_booking_commit(text)'::regprocedure), 'require_feature_for'),
  'commit checks after the grant (its existing checks first)');

-- 9. §11 (b): extraction_due skips a tenant whose invoices.extraction is off in enforce ----------------------------------------------------------------------------------
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status)
  values ('00000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', '11111111-1111-4111-8111-111111111111/2026/00000000-0000-4000-8000-000000000001.pdf', 'application/pdf', 100,
          'received');
-- Tenant A enforces (above) on tier-1, which has invoices.extraction.
select is(app.extraction_due(), true, 'a waiting invoice of an enforcing tenant with extraction on is due');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
  values ('11111111-1111-4111-8111-111111111111', 'invoices.extraction', false, 'test');
select is(app.extraction_due(), false, 'with extraction off in enforce it is not');
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('11111111-1111-4111-8111-111111111111', 'observe');
select is(app.extraction_due(), true, 'in observe it is due again (nothing is skipped in observe)');

select * from finish();
rollback;
