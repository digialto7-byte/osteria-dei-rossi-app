-- MCP connector step 3 (docs/plans/2026-11-29-mcp-connector.md §6, ADR-050): the venue's switch for the Claude connector.
-- public.tenant_connector_event is append-only and read by owner and admin of the tenant; app.connector_enabled(tenant) is the newest row's
-- value, else false; public.set_connector_enabled(bool) is the only writer (owner or admin, so aal2 for a gated admin), with one audit row per
-- real flip and nothing on a no-op. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(31);

insert into auth.users (id, email) values
  ('ac000000-0000-4000-8000-000000000001', 'owner-a@example.test'),
  ('ac000000-0000-4000-8000-000000000002', 'admin-a@example.test'),
  ('ac000000-0000-4000-8000-000000000003', 'chef-a@example.test'),
  ('ac000000-0000-4000-8000-000000000004', 'waiter-a@example.test'),
  ('ac000000-0000-4000-8000-000000000005', 'owner-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000001');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('ad000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000001', 'owner', 'Titolare A'),
  ('ad000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000002', 'admin', 'Admin A'),
  ('ad000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000003', 'chef', 'Cuoco A'),
  ('ad000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000004', 'waiter', 'Cameriere A'),
  ('ad000000-0000-4000-8000-000000000005', '22222222-2222-4222-8222-222222222222', 'ac000000-0000-4000-8000-000000000005', 'owner', 'Titolare B');
-- The admin has a verified factor, so the gate asks aal2 of them.
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values ('ae000000-0000-4000-8000-000000000002', 'ac000000-0000-4000-8000-000000000002', 'totp', 'totp', 'verified', now(), now());

create function pg_temp.act(p_user uuid, p_tenant uuid, p_aal text) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_strip_nulls(jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal,
    'tenant_id', p_tenant, 'session_id', 'cb000000-0000-4000-8000-000000000001'))::text, true)
$$;
create function pg_temp.out(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.act(uuid, uuid, text), pg_temp.out(text) to authenticated;

-- 1. Default off ------------------------------------------------------------------------------------------------------------------------------------------------------
select is(app.connector_enabled('11111111-1111-4111-8111-111111111111'), false, 'the switch is off for a tenant with no event (AT1)');
select is(app.connector_enabled(null), false, 'and off for a null tenant');
select is((select count(*)::int from public.tenant_connector_event), 0, 'no tenant has an event after the migration (tenant #1 included)');

-- 2. Who may flip it --------------------------------------------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.act('ac000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(public.set_connector_enabled(true), '{"changed": true, "enabled": true}'::jsonb, 'the owner turns it on');
select is(public.set_connector_enabled(true), '{"changed": false, "enabled": true}'::jsonb, 'the same value again is a no-op');
select pg_temp.act('ac000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(pg_temp.out($$select public.set_connector_enabled(false)$$), '42501 insufficient_privilege', 'the admin at aal1 is refused (the MFA gate)');
select pg_temp.act('ac000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'aal2');
select is(public.set_connector_enabled(false), '{"changed": true, "enabled": false}'::jsonb, 'the admin at aal2 turns it off');
select pg_temp.act('ac000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(pg_temp.out($$select public.set_connector_enabled(true)$$), '42501 insufficient_privilege', 'the chef is refused');
select pg_temp.act('ac000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(pg_temp.out($$select public.set_connector_enabled(true)$$), '42501 insufficient_privilege', 'the waiter is refused');
select pg_temp.act('ac000000-0000-4000-8000-000000000005', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(pg_temp.out($$select public.set_connector_enabled(true)$$), '42501 insufficient_privilege',
  'the owner of B with A''s tenant claim is refused (no membership in A)');
select pg_temp.act('ac000000-0000-4000-8000-000000000001', null, 'aal1');
select is(pg_temp.out($$select public.set_connector_enabled(true)$$), '42501 insufficient_privilege', 'a login with no tenant claim is refused');
select pg_temp.act('ac000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(pg_temp.out($$select public.set_connector_enabled(null)$$), '22023 invalid_request', 'a null value is refused');
select pg_temp.act('ac000000-0000-4000-8000-000000000005', '22222222-2222-4222-8222-222222222222', 'aal1');
select is(public.set_connector_enabled(true), '{"changed": true, "enabled": true}'::jsonb, 'the owner of B turns B on');
reset role;

-- 3. Events, audit and the newest-row rule ----------------------------------------------------------------------------------------------------------------------------
select is(app.connector_enabled('11111111-1111-4111-8111-111111111111'), false, 'A is off again (the newest row wins)');
select is(app.connector_enabled('22222222-2222-4222-8222-222222222222'), true, 'B is on, and A''s rows do not count for B');
select is((select array_agg(enabled order by id) from public.tenant_connector_event where tenant_id = '11111111-1111-4111-8111-111111111111'),
  array[true, false], 'A has exactly two events: the no-op and the refusals wrote nothing');
select is((select array_agg(created_by order by id) from public.tenant_connector_event where tenant_id = '11111111-1111-4111-8111-111111111111'),
  array['ad000000-0000-4000-8000-000000000001', 'ad000000-0000-4000-8000-000000000002']::uuid[], 'each event names who flipped it');
select is((select array_agg(action || ' ' || after::text || ' ' || created_by::text order by action) from public.audit_event
            where tenant_id = '11111111-1111-4111-8111-111111111111' and entity_type = 'tenant' and entity_id = '11111111-1111-4111-8111-111111111111'),
  array['tenant.connector_disabled {"enabled": false} ad000000-0000-4000-8000-000000000002',
        'tenant.connector_enabled {"enabled": true} ad000000-0000-4000-8000-000000000001'],
  'each real flip writes one audit row with after {"enabled": bool}');

-- 4. Append-only and closed tables --------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.out($$update public.tenant_connector_event set enabled = true$$), 'P0001 append_only', 'events cannot be updated');
select is(pg_temp.out($$delete from public.tenant_connector_event$$), 'P0001 append_only', 'nor deleted');
select is(pg_temp.out($$truncate public.tenant_connector_event$$), 'P0001 append_only', 'nor truncated');
select is((select string_agg(r || ':' || p, ',' order by r, p) from unnest(array['anon', 'authenticated', 'service_role']) r,
            unnest(array['insert', 'update', 'delete', 'truncate']) p where has_table_privilege(r, 'public.tenant_connector_event', p)), null,
  'no API role may write the table directly');
select is((select relrowsecurity from pg_class where oid = 'public.tenant_connector_event'::regclass), true, 'RLS is on');

set local role authenticated;
select pg_temp.act('ac000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'aal1');
select is((select count(*)::int from public.tenant_connector_event), 2, 'the owner of A reads A''s events only');
select is(pg_temp.out($$insert into public.tenant_connector_event (tenant_id, enabled, created_by)
  values ('11111111-1111-4111-8111-111111111111', true, 'ad000000-0000-4000-8000-000000000001')$$), '42501 permission denied for table tenant_connector_event',
  'and cannot insert directly');
select pg_temp.act('ac000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'aal1');
select is((select count(*)::int from public.tenant_connector_event), 0, 'the chef reads none');
select pg_temp.act('ac000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'aal1');
select is((select count(*)::int from public.tenant_connector_event), 0, 'the admin at aal1 reads none (the gate)');
reset role;

-- 5. Shape and grants -----------------------------------------------------------------------------------------------------------------------------------------------------
select is((select p.prosecdef and p.proconfig = array['search_path=""'] and p.proowner = 'postgres'::regrole from pg_proc p
            where p.oid = 'public.set_connector_enabled(boolean)'::regprocedure), true, 'set_connector_enabled is a definer with search_path = "", owned by postgres');
select is((select string_agg(r, ',' order by r) from unnest(array['anon', 'authenticated', 'service_role']) r
            where has_function_privilege(r, 'public.set_connector_enabled(boolean)', 'execute')), 'authenticated', 'only authenticated may call it');
select is((select string_agg(r, ',' order by r) from unnest(array['anon', 'authenticated', 'service_role']) r
            where has_function_privilege(r, 'app.connector_enabled(uuid)', 'execute')), null, 'app.connector_enabled is closed to every API role');
select is((select p.prosecdef and p.proconfig = array['search_path=""'] and p.provolatile = 's' from pg_proc p
            where p.oid = 'app.connector_enabled(uuid)'::regprocedure), true, 'app.connector_enabled is a stable definer with search_path = ""');

select * from finish();
rollback;
