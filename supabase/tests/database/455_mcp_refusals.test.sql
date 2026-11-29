-- MCP connector PR 3a (ADR-050 addendum 3, lead V5 2026-11-29): decisions a and b.
--   b. my_memberships, select_tenant, select_console and the four platform_mfa_* functions refuse a connector token first (42501), and still answer a
--      browser token as before;
--   a. removing a login's last verified factor revokes its connector grants in the same transaction (audit reason factor_removed); a login that keeps a
--      verified factor keeps them; the trigger never stops Auth.
-- Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(23);

insert into auth.users (id, email) values
  ('bb000000-0000-4000-8000-000000000001', 'owner-a@example.test'),
  ('bb000000-0000-4000-8000-000000000002', 'chef-a@example.test'),
  ('bb000000-0000-4000-8000-000000000003', 'owner-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000001');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('bd000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'bb000000-0000-4000-8000-000000000001', 'owner', 'Titolare A'),
  ('bd000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'bb000000-0000-4000-8000-000000000002', 'chef', 'Cuoco A'),
  ('bd000000-0000-4000-8000-000000000003', '22222222-2222-4222-8222-222222222222', 'bb000000-0000-4000-8000-000000000003', 'owner', 'Titolare B');
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values ('be000000-0000-4000-8000-000000000001', 'bb000000-0000-4000-8000-000000000001', 'totp', 'totp', 'verified', now(), now());
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values
  ('11111111-1111-4111-8111-111111111111', true, 'bd000000-0000-4000-8000-000000000001');
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('bf000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'bb000000-0000-4000-8000-000000000001',
   'bd000000-0000-4000-8000-000000000001', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');

-- A connector token of a login (as the hook makes it: client_id and connector, no tenant), or a browser token with a tenant.
create function pg_temp.conn(p_user uuid, p_extra jsonb default '{}') returns void language sql as $$
  select set_config('request.jwt.claims', (jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'client_id', 'client-claude',
    'connector', true, 'session_id', 'cf000000-0000-4000-8000-000000000001') || p_extra)::text, true)
$$;
create function pg_temp.browser(p_user uuid, p_tenant uuid, p_aal text default 'aal2') returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal, 'tenant_id', p_tenant,
    'session_id', 'cf000000-0000-4000-8000-000000000002')::text, true)
$$;
create function pg_temp.out(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.conn(uuid, jsonb), pg_temp.browser(uuid, uuid, text), pg_temp.out(text) to authenticated, anon;
-- A DigiAlto platform admin (an admin member of venue A) with a verified factor.
insert into auth.users (id, email) values ('bb000000-0000-4000-8000-000000000004', 'platform-admin@example.test');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('bd000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', 'bb000000-0000-4000-8000-000000000004', 'admin', 'DigiAlto');
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values ('be000000-0000-4000-8000-000000000004', 'bb000000-0000-4000-8000-000000000004', 'Principale', 'totp', 'verified', now(), now());
insert into platform.staff (auth_id, role) values ('bb000000-0000-4000-8000-000000000004', 'platform_admin');

-- 1. Decision b: each function refuses a connector token --------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000004', '{"aal": "aal2"}');
select is(pg_temp.out('select public.my_memberships()'), '42501 insufficient_privilege', 'my_memberships refuses a connector token');
select is(pg_temp.out($$select public.select_tenant('11111111-1111-4111-8111-111111111111')$$), '42501 not_a_member', 'select_tenant refuses it');
select is(pg_temp.out('select public.select_console()'), '42501 not_platform_staff', 'select_console refuses it');
select is(pg_temp.out('select public.platform_mfa_attempt_allowed()'), '42501 insufficient_privilege', 'platform_mfa_attempt_allowed refuses it');
select is(pg_temp.out($$select public.platform_mfa_record_failure('login')$$), '42501 insufficient_privilege', 'platform_mfa_record_failure refuses it');
select is(pg_temp.out($$select public.platform_mfa_record_enrolled('be000000-0000-4000-8000-000000000001')$$), '42501 insufficient_privilege',
  'platform_mfa_record_enrolled refuses it');
select is(pg_temp.out($$select public.platform_mfa_enrol_check('riserva')$$), '42501 insufficient_privilege', 'platform_mfa_enrol_check refuses it');
select pg_temp.conn('bb000000-0000-4000-8000-000000000004', '{"client_id": "", "connector": false}');
select is(pg_temp.out('select public.my_memberships()'), '42501 insufficient_privilege', 'a token with an empty client_id is refused too (the key is enough)');

-- The same calls with a browser token still answer as before.
select pg_temp.browser('bb000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111');
select is(jsonb_array_length(public.my_memberships()), 1, 'a browser token still lists its venue');
select pg_temp.browser('bb000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111');
select is(public.platform_mfa_attempt_allowed() ->> 'allowed', 'true', 'and platform_mfa_attempt_allowed still answers the platform admin');
select is(public.platform_mfa_enrol_check('riserva') ->> 'friendlyName', 'Riserva', 'and platform_mfa_enrol_check still answers');
reset role;

-- Shape: the seven are still definers with search_path = "" and the grants of before (authenticated only).
select is((select count(*)::int from pg_proc p where p.oid in ('public.my_memberships()'::regprocedure, 'public.select_tenant(uuid)'::regprocedure,
             'public.select_console()'::regprocedure, 'public.platform_mfa_attempt_allowed()'::regprocedure, 'public.platform_mfa_record_failure(text)'::regprocedure,
             'public.platform_mfa_record_enrolled(uuid)'::regprocedure, 'public.platform_mfa_enrol_check(text)'::regprocedure)
            and p.prosecdef and p.proconfig = array['search_path=""'] and position('app.is_connector()' in p.prosrc) > 0
            and has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
            and not has_function_privilege('service_role', p.oid, 'execute')), 7, 'all seven: definer, search_path "", the connector check, execute to authenticated only');

-- 2. Decision a: the last factor removed revokes the grants -----------------------------------------------------------------------------------------------------------
-- A second, verified factor first: removing one of two keeps the grant.
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values ('be000000-0000-4000-8000-000000000002', 'bb000000-0000-4000-8000-000000000001', 'Riserva', 'totp', 'verified', now(), now());
delete from auth.mfa_factors where id = 'be000000-0000-4000-8000-000000000002';
reset role;
select is((select revoked_at is null from public.connector_grant where id = 'bf000000-0000-4000-8000-000000000001'), true,
  'one of two factors removed: the grant stays live (the trigger''s function is a definer, so the Auth server''s role needs no grant)');
-- An expired, unrevoked grant of the same login (another client) is revoked too; another login's grant is not touched.
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('bf000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222', 'bb000000-0000-4000-8000-000000000003',
   'bd000000-0000-4000-8000-000000000003', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');
delete from auth.mfa_factors where id = 'be000000-0000-4000-8000-000000000001';
reset role;
select is((select revoked_at is not null and revoked_by = 'bd000000-0000-4000-8000-000000000001' from public.connector_grant
            where id = 'bf000000-0000-4000-8000-000000000001'), true, 'the last factor removed: the grant is revoked, by its own member row, in the same transaction');
select is((select after from public.audit_event where entity_id = 'bf000000-0000-4000-8000-000000000001' and action = 'connector_grant.revoked'),
  '{"by": "auth", "reason": "factor_removed"}'::jsonb, 'with its audit row, reason factor_removed');
select is((select count(*)::int from public.audit_event where entity_id = 'bf000000-0000-4000-8000-000000000001' and action = 'connector_grant.revoked'), 1, 'exactly one');
select is((select revoked_at is null from public.connector_grant where id = 'bf000000-0000-4000-8000-000000000002'), true, 'another login''s grant is not touched');
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select isnt(public.connector_call_begin('costi_contesto') ->> 'ok', 'true', 'and the connector token is refused');
reset role;

-- A factor that turns unverified counts as a removal; a factor that turns verified does nothing.
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values ('be000000-0000-4000-8000-000000000003', 'bb000000-0000-4000-8000-000000000003', 'totp', 'totp', 'unverified', now(), now());
update auth.mfa_factors set status = 'verified' where id = 'be000000-0000-4000-8000-000000000003';
reset role;
select is((select revoked_at is null from public.connector_grant where id = 'bf000000-0000-4000-8000-000000000002'), true, 'a factor turning verified revokes nothing');
update auth.mfa_factors set status = 'unverified' where id = 'be000000-0000-4000-8000-000000000003';
reset role;
select is((select revoked_at is not null from public.connector_grant where id = 'bf000000-0000-4000-8000-000000000002'), true,
  'the last verified factor turning unverified revokes the grant');

-- Shape of the trigger.
select is((select string_agg(t.tgname, ',') from pg_trigger t where t.tgrelid = 'auth.mfa_factors'::regclass and not t.tgisinternal), 'connector_factor_removed',
  'one trigger on auth.mfa_factors: connector_factor_removed');
select is((select p.prosecdef and p.proconfig = array['search_path=""'] from pg_proc p where p.oid = 'app.connector_factor_removed()'::regprocedure), true,
  'its function is a definer with search_path ""');
select is((select count(*)::int from unnest(array['anon', 'authenticated', 'service_role']) r where has_function_privilege(r, 'app.connector_factor_removed()', 'execute')), 0,
  'no API role may run it');

select * from finish();
rollback;
