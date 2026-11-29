-- MCP connector PR 2, step 7 (docs/plans/2026-11-29-mcp-connector.md §5.1 and §13.2; ADR-050 addendum "L2 revised"): connector_guard.pre_request, PostgREST's
-- db_pre_request. A non-connector request returns at once. A connector request may POST /rpc/connector_call_begin (it checks and logs itself); every other
-- request needs a live grant (switch on, active e-mail membership with an allowed role, a verified factor), then one of the two writable paths, or a read path
-- of app.connector_paths() (run read-only); anything else is 42501 connector_forbidden. PostgREST's request.method and request.path are set by hand here. Fake data only.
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
create function pg_temp.req(p_method text, p_path text) returns void language sql as $$
  select set_config('request.method', p_method, true), set_config('request.path', p_path, true)
$$;
grant execute on function pg_temp.req(text, text) to authenticated, anon;

-- 1. Non-connector requests are untouched ---------------------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.browser('bb000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111');
select pg_temp.req('PATCH', '/tenant');
select is(pg_temp.out($$select connector_guard.pre_request()$$), 'ok', 'a browser token on any path passes');
select is(current_setting('transaction_read_only'), 'off', 'and stays writable');
reset role;
set local role anon;
select set_config('request.jwt.claims', '{"role": "anon"}', true);
select is(pg_temp.out($$select connector_guard.pre_request()$$), 'ok', 'anon passes (the public booking page)');
reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', true);
select is(pg_temp.out($$select connector_guard.pre_request()$$), 'ok', 'service_role passes');
select is((select string_agg(r, ',' order by r) from unnest(array['anon', 'authenticated', 'platform_staff', 'service_role']) r
            where has_function_privilege(r, 'connector_guard.pre_request()', 'execute') and has_schema_privilege(r, 'connector_guard', 'usage')),
  'anon,authenticated,platform_staff,service_role', 'every PostgREST role can run it (review finding 2)');
select is((select string_agg(r, ',' order by r) from unnest(array['anon', 'platform_staff']) r where has_schema_privilege(r, 'app', 'usage')), null,
  'while app stays closed to anon and platform_staff (hence the own schema)');

-- 2. A connector token with a live grant ----------------------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select pg_temp.req('POST', '/rpc/connector_call_begin');
select is(pg_temp.out($$select connector_guard.pre_request()$$), 'ok', 'POST /rpc/connector_call_begin passes');
select pg_temp.req('POST', '/rpc/connector_booking_commit');
select is(pg_temp.out($$select connector_guard.pre_request()$$), 'ok', 'POST /rpc/connector_booking_commit passes (the one booking write, plan §13.2)');
select is(current_setting('transaction_read_only'), 'off', 'and both stay writable');
select pg_temp.req('GET', '/invoice');
select is(pg_temp.out($$select connector_guard.pre_request()$$), '42501 connector_forbidden', 'a table read is forbidden');
select pg_temp.req('GET', '/invoice?select=*,app_user(*)');
select is(pg_temp.out($$select connector_guard.pre_request()$$), '42501 connector_forbidden', 'and an embed');
select pg_temp.req('PATCH', '/tenant');
select is(pg_temp.out($$select connector_guard.pre_request()$$), '42501 connector_forbidden', 'a table write is forbidden');
select pg_temp.req('POST', '/rpc/reservation_detail');
select is(pg_temp.out($$select connector_guard.pre_request()$$), '42501 connector_forbidden', 'a definer read of guest data is forbidden');
select pg_temp.req('POST', '/rpc/set_connector_enabled');
select is(pg_temp.out($$select connector_guard.pre_request()$$), '42501 connector_forbidden', 'a write procedure is forbidden');
select pg_temp.req('GET', '/rpc/connector_call_begin');
select is(pg_temp.out($$select connector_guard.pre_request()$$), '42501 connector_forbidden', 'a writable path by GET is forbidden');
select pg_temp.req('POST', '/rpc/graphql');
select is(pg_temp.out($$select connector_guard.pre_request()$$), '42501 connector_forbidden', 'GraphQL (POST /rpc/graphql as PostgREST sees it) is forbidden');
reset role;

-- 3. A read path runs read-only: an insert in the same transaction is 25006 --------------------------------------------------------------------------------------------
create or replace function app.connector_paths() returns text[] language sql immutable set search_path = '' as $$ select array['POST /rpc/connector_test_read'] $$;
create function pg_temp.read_then_write() returns text language plpgsql as $$
begin
  perform connector_guard.pre_request();
  insert into public.tenant_connector_event (tenant_id, enabled, created_by) values ('11111111-1111-4111-8111-111111111111', false, 'bd000000-0000-4000-8000-000000000001');
  return 'inserted';
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select pg_temp.req('POST', '/rpc/connector_test_read');
select is(pg_temp.read_then_write(), '25006 cannot execute INSERT in a read-only transaction', 'after a read path, even a definer write fails (AT4)');

-- 4. No live grant: every path but connector_call_begin is refused -----------------------------------------------------------------------------------------------------
select pg_temp.conn('bb000000-0000-4000-8000-000000000003');
select pg_temp.req('POST', '/rpc/connector_booking_commit');
select is(pg_temp.out($$select connector_guard.pre_request()$$),
  '42501 connector_not_granted', 'a login with no grant is refused');
select pg_temp.req('POST', '/rpc/connector_call_begin');
select is(pg_temp.out($$select connector_guard.pre_request()$$), 'ok', 'but may still reach connector_call_begin, which answers with its own code');
select pg_temp.conn('bb000000-0000-4000-8000-000000000001', '{"client_id": "other-client"}');
select pg_temp.req('POST', '/rpc/connector_booking_commit');
select is(pg_temp.out($$select connector_guard.pre_request()$$),
  '42501 connector_not_granted', 'a grant of another client does not count');
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
delete from auth.mfa_factors where id = 'be000000-0000-4000-8000-000000000001';
select pg_temp.req('POST', '/rpc/connector_booking_commit');
select is(pg_temp.out($$select connector_guard.pre_request()$$),
  '42501 connector_not_granted', 'without a verified factor the grant is not live (C6 residual, lead V5)');
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values ('be000000-0000-4000-8000-000000000001', 'bb000000-0000-4000-8000-000000000001', 'totp', 'totp', 'verified', now(), now());
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values ('11111111-1111-4111-8111-111111111111', false, 'bd000000-0000-4000-8000-000000000001');
select pg_temp.req('POST', '/rpc/connector_booking_commit');
select is(pg_temp.out($$select connector_guard.pre_request()$$),
  '42501 connector_not_granted', 'with the switch off the next request is refused (AT7)');

-- 5. The setting --------------------------------------------------------------------------------------------------------------------------------------------------------
select is((select count(*)::int from pg_db_role_setting d join pg_roles r on r.oid = d.setrole, unnest(d.setconfig) s
            where r.rolname = 'authenticator' and s = 'pgrst.db_pre_request=connector_guard.pre_request'), 1, 'authenticator runs connector_guard.pre_request before each request');

select * from finish();
rollback;
