-- MCP connector PR 2, step 6 (docs/plans/2026-11-29-mcp-connector.md §2.4; ADR-050 addendum "L2 revised", lead V5 2026-11-29): the hook's connector
-- branch. An event for a token issued to an OAuth client (client_id inside claims, as the local run found, or at the top level) returns the incoming
-- claims, stripped as always, plus connector = true, and NEVER a tenant, role or login claim: a connector token gets its venue only inside the
-- connector RPCs, from the grant. The branch comes before the PIN branch, so a PIN account never gets PIN claims on an OAuth token; it reads no
-- table, so it needs no grant for supabase_auth_admin. Events without client_id get exactly what they got before (003, 085, 340, 431, 441 §4 and 445
-- unchanged). Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(20);

insert into auth.users (id, email) values
  ('ba000000-0000-4000-8000-000000000001', 'owner-a@example.test'),
  ('ba000000-0000-4000-8000-000000000002', 'platform-admin@example.test'),
  ('9a000000-0000-4000-8000-000000000001', null);
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000');
insert into public.app_user (tenant_id, auth_id, role, display_name) values
  ('11111111-1111-4111-8111-111111111111', 'ba000000-0000-4000-8000-000000000001', 'owner', 'Titolare A'),
  ('11111111-1111-4111-8111-111111111111', 'ba000000-0000-4000-8000-000000000002', 'admin', 'DigiAlto');
insert into public.app_user (tenant_id, auth_id, role, display_name, login_method) values
  ('11111111-1111-4111-8111-111111111111', '9a000000-0000-4000-8000-000000000001', 'waiter', 'Cameriere PIN', 'pin');
insert into platform.staff (auth_id, role) values ('ba000000-0000-4000-8000-000000000002', 'platform_admin');
insert into platform.console_session (session_id, auth_id) values ('cc000000-0000-4000-8000-000000000002', 'ba000000-0000-4000-8000-000000000002');
-- The switch on and a live grant: the branch must still give no tenant (the grant is read only inside the connector RPCs).
insert into public.tenant_connector_event (tenant_id, enabled, created_by)
  select '11111111-1111-4111-8111-111111111111', true, id from public.app_user where auth_id = 'ba000000-0000-4000-8000-000000000001';
insert into public.connector_grant (tenant_id, auth_id, app_user_id, client_id, client_name, expires_at)
  select '11111111-1111-4111-8111-111111111111', auth_id, id, 'client-claude', 'Claude', clock_timestamp() + interval '30 days'
    from public.app_user where auth_id = 'ba000000-0000-4000-8000-000000000001';

-- The hook's claims for an event: the method, extra incoming claims, and an optional top-level client_id.
create function pg_temp.hook(p_user uuid, p_method text, p_extra jsonb, p_top_client text default null) returns jsonb language sql as $$
  select app.custom_access_token_hook(jsonb_strip_nulls(jsonb_build_object('user_id', p_user, 'authentication_method', p_method, 'client_id', p_top_client,
    'claims', jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'session_id', 'cc000000-0000-4000-8000-000000000001') || p_extra))) -> 'claims'
$$;
create function pg_temp.restricted(p jsonb) returns text language sql as $$
  select coalesce(p ->> 'connector', '-') || ' tenant=' || coalesce(p ->> 'tenant_id', '-') || ' app_role=' || coalesce(p ->> 'app_role', '-')
         || ' login=' || coalesce(p ->> 'login', '-') || ' role=' || coalesce(p ->> 'role', '-')
$$;

-- 1. The browser session is unchanged -----------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.restricted(pg_temp.hook('ba000000-0000-4000-8000-000000000001', 'password', '{}')),
  '- tenant=11111111-1111-4111-8111-111111111111 app_role=owner login=- role=authenticated', 'a browser session of the owner still gets its tenant (E3)');

-- 2. Every OAuth token is a connector token with no tenant --------------------------------------------------------------------------------------------------------------
select is(pg_temp.restricted(pg_temp.hook('ba000000-0000-4000-8000-000000000001', 'oauth_provider/authorization_code', '{"client_id": "client-claude"}')),
  'true tenant=- app_role=- login=- role=authenticated', 'on issue: connector = true and no tenant or role, though the owner has a live grant and the switch is on');
select is(pg_temp.restricted(pg_temp.hook('ba000000-0000-4000-8000-000000000001', 'token_refresh', '{"client_id": "client-claude"}')),
  'true tenant=- app_role=- login=- role=authenticated', 'on refresh: the same (review finding 1: a refreshed token never falls through to E1–E4)');
select is(pg_temp.hook('ba000000-0000-4000-8000-000000000001', 'token_refresh', '{"client_id": "client-claude"}') ->> 'client_id', 'client-claude',
  'the client_id claim is kept (the connector RPCs and app.is_connector key on it)');
select is(pg_temp.restricted(pg_temp.hook('ba000000-0000-4000-8000-000000000001', 'oauth_provider/authorization_code', '{}', 'client-claude')),
  'true tenant=- app_role=- login=- role=authenticated', 'a client_id at the top level of the event counts too');
select is(pg_temp.restricted(app.custom_access_token_hook(jsonb_build_object('user_id', 'ba000000-0000-4000-8000-000000000001', 'authentication_method', 'password', 'client_id', null,
            'claims', jsonb_build_object('sub', 'ba000000-0000-4000-8000-000000000001', 'role', 'authenticated', 'aal', 'aal1', 'session_id', 'cc000000-0000-4000-8000-000000000001'))) -> 'claims'),
  '- tenant=11111111-1111-4111-8111-111111111111 app_role=owner login=- role=authenticated', 'a null or empty top-level client_id of a normal sign-in is not a connector token (review of PR 2)');
select is(pg_temp.restricted(pg_temp.hook('ba000000-0000-4000-8000-000000000001', 'oauth_provider/authorization_code', '{"client_id": ""}')),
  'true tenant=- app_role=- login=- role=authenticated', 'an empty client_id counts (fail closed: the key is enough)');
select is(pg_temp.restricted(pg_temp.hook('ba000000-0000-4000-8000-000000000001', 'oauth_provider/authorization_code',
            '{"client_id": "client-claude", "tenant_id": "11111111-1111-4111-8111-111111111111", "app_role": "owner", "login": "pin"}')),
  'true tenant=- app_role=- login=- role=authenticated', 'incoming tenant, role and login claims are stripped (M11''s strip)');
select is(pg_temp.hook('ba000000-0000-4000-8000-000000000001', 'oauth_provider/authorization_code', '{"client_id": "client-claude", "connector": false}') ->> 'connector',
  'true', 'an incoming connector = false is overwritten');
select is(pg_temp.restricted(pg_temp.hook('9a000000-0000-4000-8000-000000000001', 'oauth_provider/authorization_code', '{"client_id": "client-claude"}')),
  'true tenant=- app_role=- login=- role=authenticated', 'a PIN account never gets PIN claims on an OAuth token (the branch comes first)');
select is(pg_temp.restricted(pg_temp.hook('ba000000-0000-4000-8000-000000000001', 'oauth_provider/authorization_code',
            '{"client_id": "client-claude", "role": "platform_staff"}')), 'true tenant=- app_role=- login=- role=authenticated',
  'a stale platform_staff role is set back to authenticated');
select is(pg_temp.restricted(app.custom_access_token_hook(jsonb_build_object('user_id', 'ba000000-0000-4000-8000-000000000002', 'authentication_method', 'token_refresh',
            'claims', jsonb_build_object('sub', 'ba000000-0000-4000-8000-000000000002', 'role', 'authenticated', 'aal', 'aal2', 'client_id', 'client-claude',
                                         'session_id', 'cc000000-0000-4000-8000-000000000002'))) -> 'claims'),
  'true tenant=- app_role=- login=- role=authenticated', 'a session with a console row never gets console mode on an OAuth token');
select is(pg_temp.hook('ba000000-0000-4000-8000-000000000001', 'oauth_provider/authorization_code', '{"client_id": "client-claude"}') - 'client_id' - 'connector',
  '{"aal": "aal1", "sub": "ba000000-0000-4000-8000-000000000001", "role": "authenticated", "session_id": "cc000000-0000-4000-8000-000000000001"}'::jsonb,
  'nothing else is added');

-- 3. Events without client_id are untouched ------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.restricted(pg_temp.hook('9a000000-0000-4000-8000-000000000001', 'password', '{}')), '- tenant=- app_role=- login=- role=authenticated',
  'a PIN password sign-in outside the PIN rules is still ended by the PIN branch (no claims)');
select is(pg_temp.hook('9a000000-0000-4000-8000-000000000001', 'password', '{}') ->> 'session_state', 'ended', 'with session_state ended, as before');
select is(pg_temp.restricted(app.custom_access_token_hook(jsonb_build_object('user_id', 'ba000000-0000-4000-8000-000000000002', 'authentication_method', 'token_refresh',
            'claims', jsonb_build_object('sub', 'ba000000-0000-4000-8000-000000000002', 'role', 'authenticated', 'aal', 'aal2',
                                         'session_id', 'cc000000-0000-4000-8000-000000000002'))) -> 'claims'),
  '- tenant=- app_role=- login=- role=platform_staff', 'and console mode still works for a session without client_id');

-- 4. Shape -----------------------------------------------------------------------------------------------------------------------------------------------------------------
select is((select p.proconfig = array['search_path=""'] and p.provolatile = 's' and not p.prosecdef from pg_proc p
            where p.oid = 'app.custom_access_token_hook(jsonb)'::regprocedure), true, 'the hook is still stable, invoker, with search_path = ""');
select is((select string_agg(r, ',' order by r) from unnest(array['anon', 'authenticated', 'service_role', 'supabase_auth_admin']) r
            where has_function_privilege(r, 'app.custom_access_token_hook(jsonb)', 'execute')), 'supabase_auth_admin', 'only supabase_auth_admin may run it');
select ok((select position('MCP connector' in prosrc) < position('from public.app_user u' in prosrc) from pg_proc
            where oid = 'app.custom_access_token_hook(jsonb)'::regprocedure), 'the connector branch comes before the PIN lookup');
select is((select prosrc ~ 'connector_grant|tenant_connector_event' from pg_proc where oid = 'app.custom_access_token_hook(jsonb)'::regprocedure), false,
  'the hook reads no connector table (the grant is checked inside the connector RPCs)');

select * from finish();
rollback;
