-- MCP connector step 4 (docs/plans/2026-11-29-mcp-connector.md §2.2, §5.3, §5.4; ADR-050; lead decision L1): the consent grant.
-- public.connector_grant is written only by public.connector_grant(tenant, client id, client name) (an aal2 session, an active e-mail membership
-- with a role in app.connector_roles(), the switch on, at most 10 grants an hour per login; 30 days) and changed only by
-- public.connector_revoke(id) (owner or admin of the grant's tenant; by self, owner or admin). public.connector_grants() lists the tenant's
-- grants for owner and admin. Audit codes connector_grant.created and connector_grant.revoked, entity type connector_grant. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(57);

insert into auth.users (id, email) values
  ('ac000000-0000-4000-8000-000000000011', 'owner-a@example.test'),
  ('ac000000-0000-4000-8000-000000000012', 'admin-a@example.test'),
  ('ac000000-0000-4000-8000-000000000013', 'chef-a@example.test'),
  ('ac000000-0000-4000-8000-000000000014', 'waiter-a@example.test'),
  ('ac000000-0000-4000-8000-000000000015', 'owner-b@example.test'),
  ('ac000000-0000-4000-8000-000000000016', 'old-owner-a@example.test'),
  ('ac000000-0000-4000-8000-000000000017', 'group-owner@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000001'),
  ('33333333-3333-4333-8333-333333333333', 'Osteria Demo C', 'IT00000000002');
insert into public.app_user (id, tenant_id, auth_id, role, display_name, login_method, is_active) values
  ('ad000000-0000-4000-8000-000000000011', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000011', 'owner', 'Titolare A', 'email', true),
  ('ad000000-0000-4000-8000-000000000012', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000012', 'admin', 'Admin A', 'email', true),
  ('ad000000-0000-4000-8000-000000000013', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000013', 'chef', 'Cuoco A', 'email', true),
  ('ad000000-0000-4000-8000-000000000014', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000014', 'waiter', 'Cameriere A', 'pin', true),
  ('ad000000-0000-4000-8000-000000000015', '22222222-2222-4222-8222-222222222222', 'ac000000-0000-4000-8000-000000000015', 'owner', 'Titolare B', 'email', true),
  ('ad000000-0000-4000-8000-000000000017', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000017', 'owner', 'Socio A', 'email', true),
  ('ad000000-0000-4000-8000-000000000018', '33333333-3333-4333-8333-333333333333', 'ac000000-0000-4000-8000-000000000017', 'owner', 'Socio C', 'email', true);
insert into public.app_user (id, tenant_id, auth_id, role, display_name, login_method, is_active, deactivated_at) values
  ('ad000000-0000-4000-8000-000000000016', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000016', 'owner', 'Ex titolare A', 'email', false, now());
-- The admin has a verified factor, so the gate asks aal2 of them.
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values ('ae000000-0000-4000-8000-000000000012', 'ac000000-0000-4000-8000-000000000012', 'totp', 'totp', 'verified', now(), now());
-- The switch: A and C on, B off (written as the procedure would, by its owner).
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values
  ('11111111-1111-4111-8111-111111111111', true, 'ad000000-0000-4000-8000-000000000011'),
  ('33333333-3333-4333-8333-333333333333', true, 'ad000000-0000-4000-8000-000000000018');

create function pg_temp.act(p_user uuid, p_tenant uuid, p_aal text) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_strip_nulls(jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal,
    'tenant_id', p_tenant, 'session_id', 'cb000000-0000-4000-8000-000000000011'))::text, true)
$$;
create function pg_temp.out(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
create table pg_temp.ids (k text primary key, id uuid);
grant execute on function pg_temp.act(uuid, uuid, text), pg_temp.out(text) to authenticated;
grant all on pg_temp.ids to authenticated;

-- 1. Constants ------------------------------------------------------------------------------------------------------------------------------------------------------------
select is(app.connector_roles(), array['owner', 'admin']::public.app_role[], 'the connector roles are owner and admin');
select is(app.connector_grant_days(), 30, 'a grant lasts 30 days (F2)');
select is(app.connector_grant_hourly_cap(), 10, 'at most 10 grants an hour per login (plan §5.4)');

-- 2. Creating a grant (the consent session has no tenant claim) -----------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.act('ac000000-0000-4000-8000-000000000011', null, 'aal1');
select is(pg_temp.out($$select public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude')$$), 'P0001 mfa_required',
  'an aal1 session cannot grant');
select pg_temp.act('ac000000-0000-4000-8000-000000000011', null, 'aal2');
insert into pg_temp.ids select 'owner', (public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude') ->> 'id')::uuid;
select isnt((select id from pg_temp.ids where k = 'owner'), null, 'the owner at aal2 grants A to the client');
select pg_temp.act('ac000000-0000-4000-8000-000000000012', null, 'aal2');
insert into pg_temp.ids select 'admin', (public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude') ->> 'id')::uuid;
select isnt((select id from pg_temp.ids where k = 'admin'), null, 'the admin at aal2 grants A');
select pg_temp.act('ac000000-0000-4000-8000-000000000013', null, 'aal2');
select is(pg_temp.out($$select public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude')$$), '42501 insufficient_privilege',
  'the chef cannot grant (AT2)');
select pg_temp.act('ac000000-0000-4000-8000-000000000014', null, 'aal2');
select is(pg_temp.out($$select public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude')$$), '42501 insufficient_privilege',
  'a PIN waiter cannot grant');
select pg_temp.act('ac000000-0000-4000-8000-000000000016', null, 'aal2');
select is(pg_temp.out($$select public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude')$$), '42501 insufficient_privilege',
  'an inactive owner cannot grant');
select pg_temp.act('ac000000-0000-4000-8000-000000000015', null, 'aal2');
select is(pg_temp.out($$select public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude')$$), '42501 insufficient_privilege',
  'the owner of B cannot grant A (no membership)');
select is(pg_temp.out($$select public.connector_grant('22222222-2222-4222-8222-222222222222', 'client-claude', 'Claude')$$), 'P0001 connector_disabled',
  'the owner of B cannot grant B while its switch is off');
select pg_temp.act('ac000000-0000-4000-8000-000000000011', null, 'aal2');
select is(pg_temp.out($$select public.connector_grant('11111111-1111-4111-8111-111111111111', ' ', 'Claude')$$), '22023 invalid_request', 'a blank client id is refused');
select is(pg_temp.out($$select public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', repeat('x', 101))$$), '22023 invalid_request',
  'a client name over 100 characters is refused');
select is(pg_temp.out($$select public.connector_grant(null, 'client-claude', 'Claude')$$), '22023 invalid_request', 'a null tenant is refused');
reset role;

select is((select g.tenant_id::text || ' ' || g.auth_id::text || ' ' || g.app_user_id::text || ' ' || g.client_id || ' ' || g.client_name
             from public.connector_grant g where g.id = (select id from pg_temp.ids where k = 'owner')),
  '11111111-1111-4111-8111-111111111111 ac000000-0000-4000-8000-000000000011 ad000000-0000-4000-8000-000000000011 client-claude Claude',
  'the grant row names the tenant, the login, the member and the client');
select is((select g.expires_at - g.granted_at from public.connector_grant g where g.id = (select id from pg_temp.ids where k = 'owner')), interval '30 days',
  'it expires 30 days after consent');
select is((select g.revoked_at from public.connector_grant g where g.id = (select id from pg_temp.ids where k = 'owner')), null, 'and is not revoked');
select is((select e.after - 'expires_at' from public.audit_event e where e.entity_id = (select id from pg_temp.ids where k = 'owner')
             and e.action = 'connector_grant.created' and e.entity_type = 'connector_grant' and e.created_by = 'ad000000-0000-4000-8000-000000000011'),
  '{"client": "Claude"}'::jsonb, 'the audit row connector_grant.created names the client');
select is((select (e.after ->> 'expires_at')::timestamptz = g.expires_at from public.audit_event e join public.connector_grant g on g.id = e.entity_id
            where e.entity_id = (select id from pg_temp.ids where k = 'owner') and e.action = 'connector_grant.created'), true, 'and the expiry');
select is((select count(*)::int from public.audit_event where action = 'connector_grant.created'), 2, 'the refusals wrote no audit row');

-- 3. The hourly cap per login (older grants do not count; the rows inserted here are already revoked, so they supersede nothing) ----------------
insert into public.connector_grant (tenant_id, auth_id, app_user_id, client_id, client_name, granted_at, expires_at, revoked_at, revoked_by)
  select '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000011', 'ad000000-0000-4000-8000-000000000011', 'client-claude', 'Claude',
         clock_timestamp() - interval '2 hours', clock_timestamp() + interval '28 days', clock_timestamp() - interval '1 hour', 'ad000000-0000-4000-8000-000000000011'
    from generate_series(1, 5);
insert into public.connector_grant (tenant_id, auth_id, app_user_id, client_id, client_name, granted_at, expires_at, revoked_at, revoked_by)
  select '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000011', 'ad000000-0000-4000-8000-000000000011', 'client-claude', 'Claude',
         clock_timestamp() - interval '10 minutes', clock_timestamp() + interval '29 days', clock_timestamp() - interval '5 minutes', 'ad000000-0000-4000-8000-000000000011'
    from generate_series(1, 8);
set local role authenticated;
select pg_temp.act('ac000000-0000-4000-8000-000000000011', null, 'aal2');
insert into pg_temp.ids select 'owner2', (public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude') ->> 'id')::uuid;
select isnt((select id from pg_temp.ids where k = 'owner2'), null, 'the tenth grant of the hour is allowed');
select is(pg_temp.out($$select public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude')$$), 'P0001 rate_limited',
  'the eleventh is refused');
select pg_temp.act('ac000000-0000-4000-8000-000000000012', null, 'aal2');
insert into pg_temp.ids select 'admin2', (public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude') ->> 'id')::uuid;
select isnt((select id from pg_temp.ids where k = 'admin2'), null, 'the cap is per login: the admin still grants');
-- A login with two venues connects to A, then reconnects to C (F6).
select pg_temp.act('ac000000-0000-4000-8000-000000000017', null, 'aal2');
insert into pg_temp.ids select 'groupA', (public.connector_grant('11111111-1111-4111-8111-111111111111', 'client-claude', 'Claude') ->> 'id')::uuid;
insert into pg_temp.ids select 'groupC', (public.connector_grant('33333333-3333-4333-8333-333333333333', 'client-claude', 'Claude') ->> 'id')::uuid;
reset role;

-- 4. A new grant supersedes the login's earlier live grants for the client (at most one live per login and client) -------------------------------------
select is((select revoked_by::text from public.connector_grant where id = (select id from pg_temp.ids where k = 'owner')), 'ad000000-0000-4000-8000-000000000011',
  'the owner''s first grant was revoked by the tenth, by the owner''s own member row');
select is((select revoked_at is not null from public.connector_grant where id = (select id from pg_temp.ids where k = 'admin')), true, 'and the admin''s first by their second');
select is((select revoked_by::text from public.connector_grant where id = (select id from pg_temp.ids where k = 'groupA')), 'ad000000-0000-4000-8000-000000000017',
  'reconnecting to C revoked the grant to A (so revoking C can never fall back to A), by the A member row');
select is((select string_agg(auth_id::text || '=' || n, ',' order by auth_id) from (select auth_id, count(*) n from public.connector_grant
            where revoked_at is null and expires_at > clock_timestamp() group by auth_id) x),
  'ac000000-0000-4000-8000-000000000011=1,ac000000-0000-4000-8000-000000000012=1,ac000000-0000-4000-8000-000000000017=1', 'each login has exactly one live grant');
select is((select array_agg(e.tenant_id::text || ' ' || e.after::text order by e.entity_id) from public.audit_event e
            where e.action = 'connector_grant.revoked' and e.entity_id in (select id from pg_temp.ids where k in ('owner', 'admin', 'groupA'))),
  array_fill('11111111-1111-4111-8111-111111111111 {"by": "self", "reason": "superseded"}'::text, array[3]),
  'each superseded grant writes connector_grant.revoked in its own tenant with after {"by": "self", "reason": "superseded"}');

-- 5. Revoking -------------------------------------------------------------------------------------------------------------------------------------------------------------
insert into public.connector_grant (tenant_id, auth_id, app_user_id, client_id, client_name, granted_at, expires_at) values
  ('11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000011', 'ad000000-0000-4000-8000-000000000011', 'client-claude', 'Claude',
   clock_timestamp() - interval '40 days', clock_timestamp() - interval '10 days');
insert into pg_temp.ids select 'ownerExp', id from public.connector_grant where expires_at < clock_timestamp() and auth_id = 'ac000000-0000-4000-8000-000000000011';
set local role authenticated;
select pg_temp.act('ac000000-0000-4000-8000-000000000013', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(pg_temp.out(format('select public.connector_revoke(%L)', (select id from pg_temp.ids where k = 'owner2'))), '42501 insufficient_privilege', 'the chef cannot revoke');
select pg_temp.act('ac000000-0000-4000-8000-000000000012', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(pg_temp.out(format('select public.connector_revoke(%L)', (select id from pg_temp.ids where k = 'owner2'))), '42501 insufficient_privilege',
  'the admin at aal1 cannot revoke (the gate)');
select pg_temp.act('ac000000-0000-4000-8000-000000000015', '22222222-2222-4222-8222-222222222222', 'aal1');
select is(pg_temp.out(format('select public.connector_revoke(%L)', (select id from pg_temp.ids where k = 'owner2'))), 'P0002 not_found',
  'the owner of B cannot revoke A''s grant, and is not told it exists');
select pg_temp.act('ac000000-0000-4000-8000-000000000011', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(public.connector_revoke((select id from pg_temp.ids where k = 'ownerExp')), '{"self": false, "changed": true, "clientId": "client-claude"}'::jsonb,
  'the owner revokes an expired grant of theirs: not self (not in use), so the live connection is not touched');
select is(public.connector_revoke((select id from pg_temp.ids where k = 'owner2')), '{"self": true, "changed": true, "clientId": "client-claude"}'::jsonb,
  'the owner revokes their own live grant (self, with the client id for the Supabase grant)');
select is(public.connector_revoke((select id from pg_temp.ids where k = 'owner2')), '{"changed": false}'::jsonb, 'revoking it again changes nothing');
select is(public.connector_revoke((select id from pg_temp.ids where k = 'admin2')), '{"self": false, "changed": true, "clientId": "client-claude"}'::jsonb,
  'the owner revokes the admin''s live grant (not self)');
select is(pg_temp.out($$select public.connector_revoke('af000000-0000-4000-8000-000000000099')$$), 'P0002 not_found', 'an unknown id is not found');
reset role;
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('af000000-0000-4000-8000-000000000050', '11111111-1111-4111-8111-111111111111', 'ac000000-0000-4000-8000-000000000011', 'ad000000-0000-4000-8000-000000000011',
   'client-claude', 'Claude', clock_timestamp() + interval '30 days');
set local role authenticated;
select pg_temp.act('ac000000-0000-4000-8000-000000000012', '11111111-1111-4111-8111-111111111111', 'aal2');
select is(public.connector_revoke('af000000-0000-4000-8000-000000000050') ->> 'self', 'false', 'the admin at aal2 revokes a grant of the owner''s');
reset role;
select is((select array_agg(e.after::text order by e.after::text) from public.audit_event e where e.action = 'connector_grant.revoked' and e.after ->> 'reason' = 'manual'),
  array['{"by": "admin", "reason": "manual"}', '{"by": "owner", "reason": "manual"}', '{"by": "self", "reason": "manual"}', '{"by": "self", "reason": "manual"}'],
  'each manual revocation writes one audit row with after {"by": self | owner | admin, "reason": "manual"}');
select is((select g.revoked_by from public.connector_grant g where g.id = (select id from pg_temp.ids where k = 'admin2')), 'ad000000-0000-4000-8000-000000000011'::uuid,
  'the row names who revoked it');

-- 6. The list and the section's read -------------------------------------------------------------------------------------------------------------------------------------
insert into public.connector_grant (tenant_id, auth_id, app_user_id, client_id, client_name, granted_at, expires_at) values
  ('22222222-2222-4222-8222-222222222222', 'ac000000-0000-4000-8000-000000000015', 'ad000000-0000-4000-8000-000000000015', 'client-claude', 'Claude',
   clock_timestamp() - interval '31 days', clock_timestamp() - interval '1 day');
set local role authenticated;
select pg_temp.act('ac000000-0000-4000-8000-000000000011', '11111111-1111-4111-8111-111111111111', 'aal1');
select is((select jsonb_array_length(public.connector_grants())), 20, 'the owner of A lists A''s 20 grants (none of B''s or C''s)');
select is((select (x - 'id' - 'grantedAt' - 'expiresAt' - 'revokedAt') from jsonb_array_elements(public.connector_grants()) x
            where (x ->> 'id')::uuid = (select id from pg_temp.ids where k = 'admin2')),
  '{"mine": false, "status": "revoked", "userName": "Admin A", "clientName": "Claude"}'::jsonb, 'each item: who, the client, mine, the status');
select is(public.connector_state() - 'grants', '{"enabled": true}'::jsonb, 'connector_state reads the switch through app.connector_enabled');
select is(public.connector_state() -> 'grants', public.connector_grants(), 'and carries the same list');
select pg_temp.act('ac000000-0000-4000-8000-000000000017', '33333333-3333-4333-8333-333333333333', 'aal1');
select is((select string_agg(x ->> 'status', ',') from jsonb_array_elements(public.connector_grants()) x), 'active', 'C lists its one live grant as active');
select pg_temp.act('ac000000-0000-4000-8000-000000000015', '22222222-2222-4222-8222-222222222222', 'aal1');
select is((select x ->> 'status' from jsonb_array_elements(public.connector_grants()) x), 'expired', 'a grant past its expiry is listed as expired');
select is(public.connector_state() ->> 'enabled', 'false', 'and B''s switch reads off');
select pg_temp.act('ac000000-0000-4000-8000-000000000013', '11111111-1111-4111-8111-111111111111', 'aal1');
select is(pg_temp.out($$select public.connector_grants()$$), '42501 insufficient_privilege', 'the chef cannot list');
select is(pg_temp.out($$select public.connector_state()$$), '42501 insufficient_privilege', 'nor read the state');
reset role;

-- 7. The table is closed and changes only by revocation ---------------------------------------------------------------------------------------------------------------------
select is(pg_temp.out(format('update public.connector_grant set expires_at = expires_at + interval ''1 day'' where id = %L', (select id from pg_temp.ids where k = 'owner'))),
  'P0001 connector_grant_immutable', 'a grant''s other columns never change');
select is(pg_temp.out(format('update public.connector_grant set revoked_at = null, revoked_by = null where id = %L', (select id from pg_temp.ids where k = 'owner'))),
  'P0001 connector_grant_immutable', 'a revocation is never undone');
select is(pg_temp.out($$delete from public.connector_grant$$), 'P0001 append_only', 'grants are never deleted');
select is(pg_temp.out($$truncate public.connector_grant$$), '0A000 cannot truncate a table referenced in a foreign key constraint',
  'nor truncated: since PR 2 the call log''s foreign key refuses it first');
select is((select t.tgenabled::text || ' ' || t.tgfoid::regproc::text from pg_trigger t where t.tgrelid = 'public.connector_grant'::regclass and t.tgname = 'connector_grant_no_truncate'),
  'O app.append_only_truncate', 'and its own truncate guard is still there, enabled, calling app.append_only_truncate');
select is((select string_agg(r || ':' || p, ',' order by r, p) from unnest(array['anon', 'authenticated', 'service_role']) r,
            unnest(array['select', 'insert', 'update', 'delete', 'truncate']) p where has_table_privilege(r, 'public.connector_grant', p)), null,
  'no API role has any privilege on the table (reads go through connector_grants)');
select is((select relrowsecurity from pg_class where oid = 'public.connector_grant'::regclass), true, 'RLS is on');
select is((select string_agg(p.proname || ':' || p.prosecdef::text || ':' || (p.proconfig = array['search_path=""'])::text, ',' order by p.proname)
             from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('connector_grant', 'connector_revoke', 'connector_grants', 'connector_state')),
  'connector_grant:true:true,connector_grants:true:true,connector_revoke:true:true,connector_state:true:true',
  'each procedure is a definer with search_path = "", one definition each');
select is((select string_agg(f || '>' || r, ',' order by f, r) from unnest(array['public.connector_grant(uuid,text,text,integer)', 'public.connector_revoke(uuid)',
            'public.connector_grants()', 'public.connector_state()', 'app.connector_roles()', 'app.connector_grant_days()', 'app.connector_grant_hourly_cap()']) f,
            unnest(array['anon', 'authenticated', 'service_role']) r where has_function_privilege(r, f, 'execute')),
  'public.connector_grant(uuid,text,text,integer)>authenticated,public.connector_grants()>authenticated,public.connector_revoke(uuid)>authenticated,public.connector_state()>authenticated',
  'the four procedures are for authenticated only; the app helpers are closed');

select * from finish();
rollback;
