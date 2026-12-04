-- SP5 PR 1 (docs/plans/2026-12-03-sp5-entitlements.md §2–§4, ADR-039; platform plan §10a SP5 tests 2, 3 and 5; lead notes L1 and L3): the catalogue,
-- the tenant's append-only history, how features resolve, observe versus enforce, feature_check, my_features and the connector switch. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(71);

insert into auth.users (id, email) values
  ('ec000000-0000-4000-8000-000000000001', 'owner-a@example.test'),
  ('ec000000-0000-4000-8000-000000000002', 'waiter-a@example.test'),
  ('ec000000-0000-4000-8000-000000000003', 'owner-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000001');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('ed000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'ec000000-0000-4000-8000-000000000001', 'owner', 'Titolare A'),
  ('ed000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'ec000000-0000-4000-8000-000000000002', 'waiter', 'Cameriere A'),
  ('ed000000-0000-4000-8000-000000000003', '22222222-2222-4222-8222-222222222222', 'ec000000-0000-4000-8000-000000000003', 'owner', 'Titolare B');

create function pg_temp.act(p_user uuid, p_tenant uuid) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_strip_nulls(jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1',
    'tenant_id', p_tenant, 'session_id', 'cb000000-0000-4000-8000-000000000001'))::text, true)
$$;
create function pg_temp.out(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.act(uuid, uuid), pg_temp.out(text) to authenticated;

-- 1. Catalogue and plans ------------------------------------------------------------------------------------------------------------------------------------------
select is((select array_agg(key order by key) from platform.feature),
  array['alerts', 'connector', 'core', 'costing', 'day_close', 'demo_data', 'exports', 'invoices', 'invoices.extraction', 'kitchen', 'multi_venue',
        'offline', 'orders', 'payables', 'production', 'push_forecast', 'reports', 'reservations', 'stock', 'weight_sales'],
  'the catalogue holds today''s twenty feature keys (plan §1)');
select is((select array_agg(key order by key) from platform.feature where not switchable), array['core', 'exports'], 'core and exports are not switchable');
select is((select kind from platform.feature where key = 'invoices.extraction'), 'metered', 'AI extraction is the metered feature');
select is_empty($$ select f.key, r from platform.feature f, unnest(f.requires) r where not exists (select 1 from platform.feature g where g.key = r) $$,
  'every requires key is in the catalogue');
select is((with recursive chain (key, depth) as (
             select f.key, 0 from platform.feature f
             union all
             select r, c.depth + 1 from chain c join platform.feature f on f.key = c.key cross join lateral unnest(f.requires) r where c.depth < 20)
           select max(depth) from chain) <= 3, true,
  'no requires chain is deeper than 3 (feature_enabled follows 8 levels; a deeper catalogue would be checked only in part)');
select throws_ok($$ insert into platform.feature (key, kind) values ('release:new-bill', 'module') $$, '23514', null, 'a release key must have kind release');
select lives_ok($$ insert into platform.feature (key, kind) values ('release:new-bill', 'release') $$, 'the release kind exists (§6.5)');
select is((select count(*)::int from platform.plan_feature where plan_key = 'legacy-full'), (select count(*)::int from platform.feature where kind <> 'release'),
  'legacy-full includes every module and metered feature; a release is never in a plan');
select is((select count(*)::int from platform.plan_feature where plan_key = 'legacy-full' and monthly_limit is not null), 0, 'with no limit');
select is((select array_agg(key order by key) from platform.plan), array['legacy-full', 'tier-1', 'tier-2', 'tier-3'], 'four plans, the tiers placeholders (FD3)');

-- 2. Every tenant gets legacy-full, and the history is append-only ------------------------------------------------------------------------------------------------
select is((select array_agg(plan_key || ' ' || kind order by tenant_id) from public.tenant_subscription_event
            where tenant_id in ('11111111-1111-4111-8111-111111111111', '22222222-2222-4222-8222-222222222222')),
  array['legacy-full provisioned', 'legacy-full provisioned'], 'a new tenant gets one legacy-full event on insert');
select is_empty($$ select t.id from public.tenant t where app.tenant_plan(t.id) is distinct from 'legacy-full' $$,
  'every tenant, tenant #1 included, resolves to legacy-full');
select is_empty($$ select t.id from public.tenant t where app.entitlement_mode(t.id) <> 'observe' $$, 'and to observe: there is no mode row');
select throws_ok($$ update public.tenant_subscription_event set plan_key = 'tier-1' $$, 'P0001', 'append_only', 'subscription events: UPDATE refused');
select throws_ok($$ delete from public.tenant_subscription_event $$, 'P0001', 'append_only', 'subscription events: DELETE refused');
select throws_ok($$ truncate public.tenant_entitlement_mode_event $$, 'P0001', 'append_only', 'mode events: TRUNCATE refused');
select throws_ok($$ insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
                    values ('11111111-1111-4111-8111-111111111111', 'core', false, 'test') $$, '22023', 'feature_not_switchable', 'core cannot be switched off');
select throws_ok($$ insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
                    values ('11111111-1111-4111-8111-111111111111', 'exports', false, 'test') $$, '22023', 'feature_not_switchable', 'nor exports');

-- 3. Resolution: override → plan → off; expiry (SP5 test 2); requires (SP5 test 3) ---------------------------------------------------------------------------------
insert into public.tenant_subscription_event (tenant_id, plan_key, kind) values ('22222222-2222-4222-8222-222222222222', 'tier-1', 'plan_changed');
select is(app.tenant_plan('22222222-2222-4222-8222-222222222222'), 'tier-1', 'B now has tier-1 (the newest event)');
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'reservations'), false, 'tier-1 has no reservations');
select is(app.feature_enabled('11111111-1111-4111-8111-111111111111', 'reservations'), true, 'A (legacy-full) has them');
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'core'), true, 'core is on for B');
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'nope'), false, 'an unknown key is off');
select is(app.feature_enabled(null, 'core'), false, 'a null tenant has nothing');
insert into public.tenant_subscription_event (tenant_id, plan_key, kind, effective_at)
  values ('22222222-2222-4222-8222-222222222222', 'tier-3', 'plan_changed', now() + interval '1 day');
select is(app.tenant_plan('22222222-2222-4222-8222-222222222222'), 'tier-1', 'a plan change dated tomorrow is not in force yet');

insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code, expires_at)
  values ('22222222-2222-4222-8222-222222222222', 'reservations', true, 'trial_extension', now() + interval '1 hour');
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'reservations'), true, 'an unexpired override wins over the plan');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code, expires_at)
  values ('22222222-2222-4222-8222-222222222222', 'reservations', true, 'old_promo', now() - interval '1 second');
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'reservations'), true,
  'a newer but expired override is skipped: the older unexpired one still holds');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code, expires_at)
  values ('22222222-2222-4222-8222-222222222222', 'costing', false, 'test_off', now() - interval '1 minute');
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'costing'), true, 'SP5 test 2: an override expired in the past falls back to the plan');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
  values ('22222222-2222-4222-8222-222222222222', 'costing', false, 'test_off');
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'costing'), false, 'an override with no expiry switches it off');

insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
  values ('22222222-2222-4222-8222-222222222222', 'kitchen', true, 'test_on');
select is(app.feature_direct('22222222-2222-4222-8222-222222222222', 'kitchen'), true, 'kitchen itself is overridden on');
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'kitchen'), false, 'SP5 test 3: kitchen while orders is off resolves to disabled');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
  values ('11111111-1111-4111-8111-111111111111', 'invoices', false, 'test_off');
select is(app.feature_enabled('11111111-1111-4111-8111-111111111111', 'payables'), false, 'payables needs invoices');
select is(app.feature_enabled('11111111-1111-4111-8111-111111111111', 'invoices.extraction'), false, 'and so does the extraction');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
  values ('11111111-1111-4111-8111-111111111111', 'invoices', true, 'test_on');
select is(app.feature_enabled('11111111-1111-4111-8111-111111111111', 'payables'), true, 'turning invoices back on brings payables back');

insert into public.tenant_feature_override (tenant_id, feature_key, enabled, monthly_limit, reason_code)
  values ('22222222-2222-4222-8222-222222222222', 'invoices.extraction', true, 50, 'quota');
select is(app.feature_limit('22222222-2222-4222-8222-222222222222', 'invoices.extraction'), 50::numeric, 'feature_limit reads the override''s limit');
select is(app.feature_limit('11111111-1111-4111-8111-111111111111', 'invoices.extraction'), null, 'legacy-full has no limit');

-- 4. Observe versus enforce (SP5 test 5, SQL half); the checked mark (L1) ------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.act('ec000000-0000-4000-8000-000000000003', '22222222-2222-4222-8222-222222222222');
select is(pg_temp.out($$ select app.require_feature('reservations') $$), '42501 permission denied for function require_feature', 'no API role runs require_feature');
select is(public.feature_check('costing', 'api/costs'), 'observed', 'observe: a disabled feature is allowed and answers observed');
select is(public.feature_check('costing', 'api/costs'), 'observed', 'a second call too');
select is(public.feature_check('stock', 'api/stock'), 'allowed', 'an enabled feature answers allowed');
reset role;
select is((select array_agg(feature_key || ' ' || entry || ' ' || hits order by feature_key) from app.entitlement_observation
            where tenant_id = '22222222-2222-4222-8222-222222222222'),
  array['costing api/costs 2'], 'one observation row for the disabled feature, counting both calls; nothing for the enabled one');
select is(app.feature_checked('costing'), true, 'the key is marked as checked for this transaction (L1)');
select is(app.feature_checked('orders'), false, 'a key not checked is not marked');

insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('22222222-2222-4222-8222-222222222222', 'enforce');
set local role authenticated;
select pg_temp.act('ec000000-0000-4000-8000-000000000003', '22222222-2222-4222-8222-222222222222');
select is(pg_temp.out($$ select public.feature_check('costing', 'api/costs') $$), 'P0001 feature_disabled', 'enforce: the same call is refused with P0001 feature_disabled');
select is(public.feature_check('stock', 'api/stock'), 'allowed', 'an enabled feature is still allowed');
select is(pg_temp.out($$ select public.feature_check('costing', 'Bad Entry') $$), '22023 invalid_request', 'an entry that is not a route code is refused');
select is(pg_temp.out($$ select public.feature_check('nope', 'api/x') $$), '22023 unknown_feature', 'an unknown key is refused');
reset role;
select is((select hits from app.entitlement_observation where tenant_id = '22222222-2222-4222-8222-222222222222' and feature_key = 'costing'), 2::bigint,
  'enforce writes no observation');

-- 5. feature_check and my_features: the tenant from the JWT only; no connector token (L3) ------------------------------------------------------------------------
set local role authenticated;
select pg_temp.act('ec000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111');
select is(pg_temp.out($$ select public.feature_check('costing', 'api/costs') $$), '42501 insufficient_privilege',
  'B''s owner with A''s tenant claim has no role there and is refused');
select pg_temp.act('ec000000-0000-4000-8000-000000000001', null);
select is(pg_temp.out($$ select public.my_features() $$), '42501 insufficient_privilege', 'a login with no tenant claim is refused');
select set_config('request.jwt.claims', jsonb_build_object('sub', 'ec000000-0000-4000-8000-000000000001', 'role', 'authenticated', 'aal', 'aal2',
  'tenant_id', '11111111-1111-4111-8111-111111111111', 'client_id', 'client-claude')::text, true);
select is(pg_temp.out($$ select public.feature_check('connector', 'api/mcp') $$), '42501 insufficient_privilege', 'a connector token gets no feature answer');
select is(pg_temp.out($$ select public.my_features() $$), '42501 insufficient_privilege', 'nor the feature list');
select pg_temp.act('ec000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111');
select is(public.my_features(), array['alerts', 'connector', 'core', 'costing', 'day_close', 'demo_data', 'exports', 'invoices', 'invoices.extraction', 'kitchen',
  'multi_venue', 'offline', 'orders', 'payables', 'production', 'push_forecast', 'reports', 'reservations', 'stock', 'weight_sales'],
  'the waiter of A (legacy-full, observe) gets every module key and no release key: keys only');
select pg_temp.act('ec000000-0000-4000-8000-000000000003', '22222222-2222-4222-8222-222222222222');
select ok(not ('costing' = any (public.my_features())) and not ('kitchen' = any (public.my_features())) and 'stock' = any (public.my_features()),
  'B in enforce: costing (overridden off) and kitchen (requires orders) are not listed, stock is');
reset role;
select is((select count(*)::int from unnest(array['public.feature_check(text, text)', 'public.my_features()']) f
            where has_function_privilege('anon', f, 'execute')), 0, 'anon runs neither');
select is((select count(*)::int from pg_proc p where p.proname in ('feature_check', 'my_features') and p.pronamespace = 'public'::regnamespace
            and p.prosecdef and p.proconfig = array['search_path=""']), 2, 'both are security definer with search_path = ""');

-- 6. The connector switch keeps working (connector plan §6) ------------------------------------------------------------------------------------------------------
insert into public.tenant_connector_event (tenant_id, enabled, created_by)
  values ('11111111-1111-4111-8111-111111111111', true, 'ed000000-0000-4000-8000-000000000001'),
         ('22222222-2222-4222-8222-222222222222', true, 'ed000000-0000-4000-8000-000000000003');
select is(app.connector_enabled('11111111-1111-4111-8111-111111111111'), true, 'A (legacy-full, observe) with its switch on: enabled, as before SP5');
select is(app.connector_enabled('22222222-2222-4222-8222-222222222222'), true, 'B (tier-1 has connector, enforce) with its switch on: enabled');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
  values ('22222222-2222-4222-8222-222222222222', 'connector', false, 'test_off'),
         ('11111111-1111-4111-8111-111111111111', 'connector', false, 'test_off');
select is(app.connector_enabled('22222222-2222-4222-8222-222222222222'), false, 'B in enforce without the feature: off, the switch row kept');
select is(app.connector_enabled('11111111-1111-4111-8111-111111111111'), true, 'A in observe without the feature: still on (observe allows)');


-- 7. The venue's own switch stays the venue's (review of PR 1): in enforce with the feature off, flips are still recorded and compared with the switch.
select is(app.connector_switch('22222222-2222-4222-8222-222222222222'), true, 'B''s own switch still reads on');
set local role authenticated;
select pg_temp.act('ec000000-0000-4000-8000-000000000003', '22222222-2222-4222-8222-222222222222');
select is(public.connector_state() -> 'enabled', 'true'::jsonb, 'connector_state shows the venue''s choice (on), not the plan');
select is(public.set_connector_enabled(true), '{"changed": false, "enabled": true}'::jsonb, 'on after on is a no-op, even while the plan has no connector');
select is(public.set_connector_enabled(false), '{"changed": true, "enabled": false}'::jsonb, 'an off flip is recorded while the plan has no connector');
reset role;
select is((select array_agg(enabled order by id) from public.tenant_connector_event where tenant_id = '22222222-2222-4222-8222-222222222222'),
  array[true, false], 'B has the two real flips only');
select is((select count(*)::int from public.audit_event where tenant_id = '22222222-2222-4222-8222-222222222222' and action like 'tenant.connector_%'), 1,
  'and one audit row, for the off flip');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
  values ('22222222-2222-4222-8222-222222222222', 'connector', true, 'test_on');
select is(app.connector_enabled('22222222-2222-4222-8222-222222222222'), false, 'the feature coming back does not turn the connector on against the owner''s off');

-- 8. The observation log cannot be grown by invented entries: 32 per tenant, key and day, the rest as 'other' (review of PR 1).
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('11111111-1111-4111-8111-111111111111', 'observe');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
  values ('11111111-1111-4111-8111-111111111111', 'stock', false, 'test_off');
set local role authenticated;
select pg_temp.act('ec000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111');
select is((select count(*)::int from generate_series(1, 40) i where public.feature_check('stock', 'api/x' || i) = 'observed'), 40, 'forty invented entries are all observed');
reset role;
select is((select count(*)::int from app.entitlement_observation where tenant_id = '11111111-1111-4111-8111-111111111111' and feature_key = 'stock'), 33,
  'but they make 32 rows plus one other');
select is((select hits from app.entitlement_observation where tenant_id = '11111111-1111-4111-8111-111111111111' and feature_key = 'stock' and entry = 'other'), 8::bigint,
  'the other row counts the eight beyond the cap');
select isnt(app.feature_checked_name('release:a-b'), app.feature_checked_name('release:a_b'), 'two keys never share a checked mark');

select * from finish();
rollback;
