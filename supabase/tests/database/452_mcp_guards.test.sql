-- MCP connector PR 2, step 7 (ADR-050 addendum "L2 revised", lead V5 2026-11-29): a connector token has no tenant and no role anywhere, at any aal. app.tenant_id(),
-- app.role() and app.app_user_id() are null for any token with client_id or the connector claim, even one that (impossibly) carried a tenant claim at aal2,
-- so RLS shows it nothing and the definer procedures refuse it: sampled on guest contacts, app_user, invoices and audit rows, and a direct call of a normal
-- procedure. Storage keys on app.tenant_id() too; Realtime has nothing published. The same login without client_id is unchanged. Fake data only.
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
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, original_filename)
  values ('e1000000-0000-4000-8000-0000000000e1', '11111111-1111-4111-8111-111111111111',
          '11111111-1111-4111-8111-111111111111/2026/e1000000-0000-4000-8000-0000000000e1.pdf', 'application/pdf', 2048, 'fattura.pdf');
insert into public.reservation (id, tenant_id, business_date, service_key, starts_at, ends_at, party, privacy_notice_version, privacy_ack_at)
  values ('e1000000-0000-4000-8000-0000000000e1', '11111111-1111-4111-8111-111111111111', '1998-10-24', 'cena', '1998-10-24 19:00+00', '1998-10-24 21:00+00', 2, 'v1', '1998-10-20 10:00+00');
insert into public.reservation_contact (tenant_id, reservation_id, name, phone, email, locale)
  values ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', 'Cliente Demo', '390000000001', 'cliente.demo@example.com', 'it');
insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
  values ('11111111-1111-4111-8111-111111111111', 'tenant', '11111111-1111-4111-8111-111111111111', 'tenant.connector_enabled', '{"enabled": true}', 'bd000000-0000-4000-8000-000000000001');

create function pg_temp.visible() returns text language sql as $$
  select (select count(*) from public.reservation_contact) || ',' || (select count(*) from public.app_user) || ',' || (select count(*) from public.invoice)
         || ',' || (select count(*) from public.audit_event)
$$;
grant execute on function pg_temp.visible() to authenticated;

-- 1. app.is_connector -------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is(app.is_connector(), true, 'client_id and connector: a connector token');
select set_config('request.jwt.claims', '{"sub": "bb000000-0000-4000-8000-000000000001", "role": "authenticated", "client_id": "x"}', true);
select is(app.is_connector(), true, 'client_id alone (the hook branch skipped): still a connector token (fail closed)');
select set_config('request.jwt.claims', '{"sub": "bb000000-0000-4000-8000-000000000001", "role": "authenticated", "connector": "false"}', true);
select is(app.is_connector(), true, 'a connector claim of any value counts, as in withApi');
select pg_temp.browser('bb000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111');
select is(app.is_connector(), false, 'a browser token is not');
select set_config('request.jwt.claims', '', true);
select is(app.is_connector(), false, 'nor no token at all');

-- 2. The helpers are null for a connector token, at any aal, even with a tenant claim ------------------------------------------------------------------------------------
select pg_temp.browser('bb000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111');
select is(app.role()::text || ' ' || app.tenant_id()::text || ' ' || app.app_user_id()::text,
  'owner 11111111-1111-4111-8111-111111111111 bd000000-0000-4000-8000-000000000001', 'the owner''s browser token at aal2 has its role, tenant and member');
select pg_temp.conn('bb000000-0000-4000-8000-000000000001', '{"aal": "aal2", "tenant_id": "11111111-1111-4111-8111-111111111111", "app_role": "owner"}');
select is(coalesce(app.role()::text, 'null') || ' ' || coalesce(app.tenant_id()::text, 'null') || ' ' || coalesce(app.app_user_id()::text, 'null'),
  'null null null', 'the same login with client_id: null, null, null, though the token is aal2 and carries the tenant');
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is(coalesce(app.role()::text, 'null'), 'null', 'and so as the hook makes it (no tenant claim)');
select pg_temp.conn('bb000000-0000-4000-8000-000000000001', '{"aal": "aal2", "tenant_id": "11111111-1111-4111-8111-111111111111"}');
select is((select count(*)::int from app.membership_ungated()), 0, 'the MFA procedures'' ungated lookup sees no membership for it either (review of PR 2)');

-- 3. RLS shows a connector token nothing; a direct procedure call is refused ---------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.browser('bb000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111');
select isnt(pg_temp.visible(), '0,0,0,0', 'the owner''s browser token sees rows in the sample (the test is not vacuous)');
select pg_temp.conn('bb000000-0000-4000-8000-000000000001', '{"aal": "aal2", "tenant_id": "11111111-1111-4111-8111-111111111111", "app_role": "owner"}');
select is(pg_temp.visible(), '0,0,0,0', 'the connector token sees no guest contact, no app_user, no invoice, no audit row');
select is(pg_temp.out($$select public.reservations_day(null)$$) ~ '^(42501|P0001)', true, 'a direct call of reservations_day is refused');
select is(pg_temp.out($$select public.set_connector_enabled(false)$$), '42501 insufficient_privilege', 'a write procedure is refused');
select is(pg_temp.out($$select public.connector_grants()$$), '42501 insufficient_privilege', 'and so are the connector section''s own reads');
select is(pg_temp.out($$select public.connector_state()$$), '42501 insufficient_privilege', 'all of them');
select is(pg_temp.out($$insert into public.tenant_connector_event (tenant_id, enabled, created_by) values ('11111111-1111-4111-8111-111111111111', false, 'bd000000-0000-4000-8000-000000000001')$$) like '42501%',
  true, 'a direct insert is refused');
reset role;

-- 4. Storage and Realtime ------------------------------------------------------------------------------------------------------------------------------------------------
select is((select count(*)::int from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname like 'invoices_object_%'
            and coalesce(qual, '') || coalesce(with_check, '') !~ 'app\.tenant_id\(\)'), 0,
  'every invoices Storage policy keys on app.tenant_id(), which is null for a connector token');
select is((select count(*)::int from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname like 'invoices_object_%' and cmd in ('UPDATE', 'DELETE')), 0,
  'and there is no update or delete policy');
select is((select count(*)::int from pg_publication_tables where pubname = 'supabase_realtime'), 0, 'Realtime publishes no table (a new one needs a connector decision)');
select is((select count(*)::int from pg_policies where schemaname = 'realtime'), 0, 'and realtime.messages has no policy');

-- 5. Shape -------------------------------------------------------------------------------------------------------------------------------------------------------------
select is((select string_agg(p.proname || ':' || p.prosecdef || ':' || (p.proconfig = array['search_path=""']), ',' order by p.proname) from pg_proc p
            where p.pronamespace = 'app'::regnamespace and p.proname in ('tenant_id', 'role', 'app_user_id')),
  'app_user_id:true:true,role:true:true,tenant_id:true:true', 'the three helpers keep definer and search_path');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'app'::regnamespace and p.proname in ('tenant_id', 'role', 'app_user_id')
            and p.prosrc like '%and not app.is_connector()%'), 3, 'each carries the connector condition');
select is((select string_agg(r, ',' order by r) from unnest(array['anon', 'authenticated', 'service_role']) r
            where has_function_privilege(r, 'app.connector_grant_live()', 'execute') or has_function_privilege(r, 'app.is_connector()', 'execute')), null,
  'app.is_connector and app.connector_grant_live are closed to every API role');

select * from finish();
rollback;
