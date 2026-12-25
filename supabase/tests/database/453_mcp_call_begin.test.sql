-- MCP connector PR 2, step 8 (docs/plans/2026-11-29-mcp-connector.md §5.2 and §5.3; founder F3 and F5; lead L5 and L6): public.connector_call_begin and the call log.
-- Every refusal code; the three limits at their edges (20 a minute per grant counting refusals; 300 an hour and 2,000 a day per tenant counting ok calls); refusals
-- logged; no input stored; the log append-only and closed to API roles; the 13-month purge inside auth-purge; connector_calls for owner and admin. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(35);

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
create function pg_temp.call(p_tool text) returns jsonb language sql as $$ select public.connector_call_begin(p_tool) $$;
grant execute on function pg_temp.call(text) to authenticated;
-- Older log rows written as the procedure would (no inputs: only the columns below exist).
create function pg_temp.log(p_grant uuid, p_n integer, p_age interval, p_outcome text default 'ok') returns void language sql as $$
  insert into app.connector_call (tenant_id, auth_id, grant_id, tool, outcome, created_at)
    select g.tenant_id, g.auth_id, g.id, 'oggi_riepilogo', p_outcome, clock_timestamp() - p_age
      from public.connector_grant g, generate_series(1, p_n) where g.id = p_grant
$$;

-- 1. Who may call it ---------------------------------------------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.browser('bb000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111');
select is(pg_temp.out($$select pg_temp.call('oggi_riepilogo')$$), '42501 insufficient_privilege', 'a browser token cannot call it');
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is(pg_temp.call('oggi_riepilogo') - 'expiresAt',
  '{"ok": true, "role": "owner", "grantId": "bf000000-0000-4000-8000-000000000001", "tenantId": "11111111-1111-4111-8111-111111111111"}'::jsonb,
  'a connector token with a live grant: ok, with the tenant and role of the grant (aal1 is enough: the grant was made at aal2)');
select is(pg_temp.call('cancella_tutto'), '{"ok": false, "code": "invalid_request"}'::jsonb, 'an unknown tool is refused');
select is(pg_temp.call(''), '{"ok": false, "code": "invalid_request"}'::jsonb, 'an empty tool name is refused, not raised (review of PR 2)');
reset role;
select is((select array_agg(tool || ' ' || outcome order by id) from app.connector_call),
  array['oggi_riepilogo ok', 'cancella_tutto refused:invalid_request', '(none) refused:invalid_request'], 'every call is logged, each refusal with its code (so it counts for the limit)');
select is((select array_agg(column_name::text order by ordinal_position) from information_schema.columns where table_schema = 'app' and table_name = 'connector_call'),
  array['id', 'tenant_id', 'auth_id', 'grant_id', 'tool', 'outcome', 'created_at'], 'the log has no column for inputs');

-- 2. Refusals without a live grant (not logged: a row needs its grant) ---------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000003');
select is(pg_temp.call('oggi_riepilogo'), '{"ok": false, "code": "connector_not_granted"}'::jsonb, 'no grant: connector_not_granted');
reset role;
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values ('11111111-1111-4111-8111-111111111111', false, 'bd000000-0000-4000-8000-000000000001');
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is(pg_temp.call('oggi_riepilogo'), '{"ok": false, "code": "connector_disabled"}'::jsonb, 'the switch off: connector_disabled (AT7)');
reset role;
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values ('11111111-1111-4111-8111-111111111111', true, 'bd000000-0000-4000-8000-000000000001');
delete from auth.mfa_factors where id = 'be000000-0000-4000-8000-000000000001';
set local role authenticated;
select is(pg_temp.call('oggi_riepilogo'), '{"ok": false, "code": "connector_not_granted"}'::jsonb, 'no verified factor any more: connector_not_granted (lead V5)');
reset role;
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values ('be000000-0000-4000-8000-000000000001', 'bb000000-0000-4000-8000-000000000001', 'totp', 'totp', 'verified', now(), now());
-- Re-pinned on purpose by the MCP connector (PR 3a, decision a; was: the same grant lived on): removing the last factor revoked grant bf..01 (pgTAP 455),
-- so the owner consents again with a new grant.
select is((select revoked_at is not null from public.connector_grant where id = 'bf000000-0000-4000-8000-000000000001'), true,
  'removing the last factor revoked the grant (decision a)');
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('bf000000-0000-4000-8000-000000000009', '11111111-1111-4111-8111-111111111111', 'bb000000-0000-4000-8000-000000000001',
   'bd000000-0000-4000-8000-000000000001', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');
update public.app_user set role = 'chef' where id = 'bd000000-0000-4000-8000-000000000001';
set local role authenticated;
select is(pg_temp.call('oggi_riepilogo'), '{"ok": false, "code": "connector_not_granted"}'::jsonb, 'a role change to chef ends it on the next call');
reset role;
update public.app_user set role = 'owner' where id = 'bd000000-0000-4000-8000-000000000001';
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, granted_at, expires_at) values
  ('bf000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222', 'bb000000-0000-4000-8000-000000000003', 'bd000000-0000-4000-8000-000000000003',
   'client-claude', 'Claude', clock_timestamp() - interval '31 days', clock_timestamp() - interval '1 day');
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values ('22222222-2222-4222-8222-222222222222', true, 'bd000000-0000-4000-8000-000000000003');
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000003');
select is(pg_temp.call('oggi_riepilogo'), '{"ok": false, "code": "connector_grant_expired"}'::jsonb, 'an expired grant: connector_grant_expired');
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is(pg_temp.call('oggi_riepilogo') ->> 'ok', 'true', 'the owner is back to ok');
reset role;
update public.connector_grant set revoked_at = clock_timestamp(), revoked_by = 'bd000000-0000-4000-8000-000000000001' where id = 'bf000000-0000-4000-8000-000000000009';
set local role authenticated;
select is(pg_temp.call('oggi_riepilogo'), '{"ok": false, "code": "connector_not_granted"}'::jsonb, 'a revoked grant: connector_not_granted on the next call (AT7)');
reset role;

-- 3. The limits, on a fresh live grant (rows written straight into the log; the counters read only the log) --------------------------------------------------------------
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('bf000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'bb000000-0000-4000-8000-000000000001',
   'bd000000-0000-4000-8000-000000000001', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');
select pg_temp.log('bf000000-0000-4000-8000-000000000003', 19, interval '10 seconds', 'refused:invalid_request');
set local role authenticated;
select is(pg_temp.call('oggi_riepilogo') ->> 'ok', 'true', 'the 20th call of the minute is allowed (19 refusals before it)');
select is(pg_temp.call('oggi_riepilogo'), '{"ok": false, "code": "rate_limited"}'::jsonb, 'the 21st is refused: refusals count for the per-grant limit (F3)');
reset role;
select is((select outcome from app.connector_call order by id desc limit 1), 'refused:rate_limited', 'and the refusal is logged');
-- Move the minute's rows out of the window by writing the hour's: a new grant keeps the per-minute counter at zero.
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('bf000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', 'bb000000-0000-4000-8000-000000000001',
   'bd000000-0000-4000-8000-000000000001', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');
-- ok calls of the tenant in the last hour so far: one in section 1, one in section 2, one in section 3; 296 more makes 299.
select pg_temp.log('bf000000-0000-4000-8000-000000000004', 296, interval '30 minutes');
select is((select count(*)::int from app.connector_call where outcome = 'ok' and created_at > clock_timestamp() - interval '1 hour'), 299, 'the tenant has 299 ok calls this hour');
set local role authenticated;
select is(pg_temp.call('oggi_riepilogo') ->> 'ok', 'true', 'the 300th ok call of the hour is allowed');
select is(pg_temp.call('oggi_riepilogo'), '{"ok": false, "code": "rate_limited"}'::jsonb, 'the 301st is refused (300 an hour per tenant)');
reset role;
-- The day's limit, on tenant B (whose hour is empty): a live grant of B's owner, who now has a factor; 1,999 ok calls two hours ago.
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values ('be000000-0000-4000-8000-000000000003', 'bb000000-0000-4000-8000-000000000003', 'totp', 'totp', 'verified', now(), now());
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('bf000000-0000-4000-8000-000000000005', '22222222-2222-4222-8222-222222222222', 'bb000000-0000-4000-8000-000000000003',
   'bd000000-0000-4000-8000-000000000003', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');
select pg_temp.log('bf000000-0000-4000-8000-000000000005', 1999, interval '2 hours');
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000003');
select is(pg_temp.call('oggi_riepilogo') ->> 'ok', 'true', 'B''s 2,000th ok call of the day is allowed (its hour is empty)');
select is(pg_temp.call('oggi_riepilogo'), '{"ok": false, "code": "rate_limited"}'::jsonb, 'the 2,001st is refused (2,000 a day per tenant)');
reset role;
select is((select (app.connector_limits())), '{"grantPerMinute": 20, "tenantPerDay": 2000, "tenantPerHour": 300}'::jsonb, 'the limits are F3''s');

-- 4. The log: append-only, closed, purged after 13 months inside auth-purge ---------------------------------------------------------------------------------------------
select is(pg_temp.out($$update app.connector_call set outcome = 'ok'$$), 'P0001 append_only', 'calls are never changed');
select is(pg_temp.out($$delete from app.connector_call$$), 'P0001 append_only', 'nor deleted outside the purge');
select is(pg_temp.out($$truncate app.connector_call$$), 'P0001 append_only', 'nor truncated');
select is((select string_agg(r || ':' || p, ',' order by r, p) from unnest(array['anon', 'authenticated', 'service_role']) r,
            unnest(array['select', 'insert', 'update', 'delete']) p where has_table_privilege(r, 'app.connector_call', p)), null, 'no API role may touch the log');
select pg_temp.log('bf000000-0000-4000-8000-000000000005', 2, interval '14 months');
select pg_temp.log('bf000000-0000-4000-8000-000000000005', 1, interval '12 months');
select cmp_ok(app.purge_auth_data(), '>=', 2, 'auth-purge runs');
select is((select count(*)::int from app.connector_call where created_at < clock_timestamp() - interval '13 months'), 0, 'it deleted the calls older than 13 months (F5)');
select is((select count(*)::int from app.connector_call where created_at < clock_timestamp() - interval '11 months'), 1, 'and kept the 12-month-old one');

-- 5. connector_calls (Impostazioni) and the tool list -------------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.browser('bb000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111');
select is((select (x - 'at') from jsonb_array_elements(public.connector_calls(1)) x), '{"tool": "oggi_riepilogo", "outcome": "refused:rate_limited", "userName": "Titolare A"}'::jsonb,
  'the owner reads the last call: tool, outcome, time and who');
select pg_temp.browser('bb000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(pg_temp.out($$select public.connector_calls(10)$$), '42501 insufficient_privilege', 'the chef cannot');
reset role;
select is((select string_agg(p.proname || ':' || p.prosecdef || ':' || (p.proconfig = array['search_path=""']), ',' order by p.proname) from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.proname in ('connector_call_begin', 'connector_calls')),
  'connector_call_begin:true:true,connector_calls:true:true', 'both are definers with search_path = ""');
select is((select string_agg(f || '>' || r, ',' order by f, r) from unnest(array['public.connector_call_begin(text)', 'public.connector_calls(integer)']) f,
            unnest(array['anon', 'authenticated', 'service_role']) r where has_function_privilege(r, f, 'execute')),
  'public.connector_call_begin(text)>authenticated,public.connector_calls(integer)>authenticated', 'and executable by authenticated only');
select is(cardinality(app.connector_tools()), 24 /* re-pinned on purpose by the MCP invoice tools (was 20): fattura_dettaglio and the three invoice writes */ /* re-pinned on purpose by the MCP catalogue write tools (was 15): ricette and the four write tools of §14 */,
  'twenty-four tools: the 13 of plan §4.2, the two booking tools of §13.1, ricette and the four write tools of §14, and the four invoice tools');

select * from finish();
rollback;
