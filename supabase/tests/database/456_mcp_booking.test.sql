-- MCP connector PR 3b (docs/plans/2026-11-29-mcp-connector.md §13.3; ADR-050 addenda 1–3): the booking tool crea_prenotazione in two steps, and the consent
-- page's venue list.
--   1. prepare is read-only after its call-log row and previews exactly what the staff procedure would create; it writes no booking;
--   2. the token: a wrong MAC, a changed body, an expired token and a token of another grant are each confirmation_invalid; a replay too;
--   3. commit: source 'claude', the grant's member as the actor, the reservation's own ledger row, the audit row without a name; the output has no other guest;
--   4. a slot gone at commit is slot_unavailable and leaves the token unused; the write limit (30 an hour per venue) holds at its edge;
--   5. a revoked grant or the switch off refuses the commit; a chef token gets nothing; tenant B is never touched;
--   6. connector_eligible_tenants: aal2, the caller's own memberships, refused to connector tokens;
--   7. pins: definer, search_path, grants, the writable paths, the source check, the Vault key, the closed nonce table. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(50);

insert into auth.users (id, email) values
  ('b6000000-0000-4000-8000-000000000001', 'owner-a@example.test'),
  ('b6000000-0000-4000-8000-000000000002', 'admin-a@example.test'),
  ('b6000000-0000-4000-8000-000000000003', 'chef-a@example.test'),
  ('b6000000-0000-4000-8000-000000000004', 'owner-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000001');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('b7000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'b6000000-0000-4000-8000-000000000001', 'owner', 'Titolare A'),
  ('b7000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'b6000000-0000-4000-8000-000000000002', 'admin', 'Amministratore A'),
  ('b7000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'b6000000-0000-4000-8000-000000000003', 'chef', 'Cuoco A'),
  ('b7000000-0000-4000-8000-000000000004', '22222222-2222-4222-8222-222222222222', 'b6000000-0000-4000-8000-000000000004', 'owner', 'Titolare B'),
  ('b7000000-0000-4000-8000-000000000005', '22222222-2222-4222-8222-222222222222', 'b6000000-0000-4000-8000-000000000001', 'owner', 'Titolare A in B');
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at, secret) values
  ('b8000000-0000-4000-8000-000000000001', 'b6000000-0000-4000-8000-000000000001', 'totp', 'totp', 'verified', now(), now(), 'fake-secret-a'),
  ('b8000000-0000-4000-8000-000000000002', 'b6000000-0000-4000-8000-000000000002', 'totp', 'totp', 'verified', now(), now(), 'fake-secret-b');
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values
  ('11111111-1111-4111-8111-111111111111', true, 'b7000000-0000-4000-8000-000000000001');
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('b9000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'b6000000-0000-4000-8000-000000000001',
   'b7000000-0000-4000-8000-000000000001', 'client-claude', 'Claude', clock_timestamp() + interval '30 days'),
  ('b9000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'b6000000-0000-4000-8000-000000000002',
   'b7000000-0000-4000-8000-000000000002', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');

create function pg_temp.conn(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'client_id', 'client-claude',
    'connector', true, 'session_id', 'ca000000-0000-4000-8000-000000000001')::text, true)
$$;
create function pg_temp.browser(p_user uuid, p_aal text default 'aal2') returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal,
    'session_id', 'ca000000-0000-4000-8000-000000000002')::text, true)
$$;
create function pg_temp.out(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
-- prepare as PostgREST runs it (its own transaction): in a subtransaction that is rolled back, so read-only and the log row end with it. p_then runs after
-- prepare in the same transaction (to show it is read-only).
create function pg_temp.prepare(p_body jsonb, p_then text default null) returns jsonb language plpgsql as $$
declare
  r jsonb;
begin
  begin
    r := public.connector_booking_prepare(p_body);
    if p_then is not null then
      r := r || jsonb_build_object('then', pg_temp.out(p_then));
    end if;
    raise exception using message = r::text, errcode = 'P0099';
  exception when sqlstate 'P0099' then
    return sqlerrm::jsonb;
  end;
end $$;
-- A token as prepare builds it, for a chosen grant, body, expiry and nonce (run as postgres: it reads the Vault key).
create function pg_temp.token(p_grant uuid, p_body jsonb, p_expires timestamptz, p_nonce uuid) returns text language sql as $$
  select rtrim(translate(encode(convert_to(x.p, 'UTF8'), 'base64'), E'+/\n', '-_'), '=') || '.' || app.connector_booking_mac(p_grant, x.p)
    from (select jsonb_build_object('b', p_body, 'e', date_trunc('second', p_expires), 'n', p_nonce)::text as p) x
$$;
grant execute on function pg_temp.conn(uuid), pg_temp.browser(uuid, text), pg_temp.out(text), pg_temp.prepare(jsonb, text) to authenticated;

create temp table k (name text primary key, v text) on commit drop;
grant select, insert on k to authenticated;
insert into k values
  ('tomorrow', (app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) + 1)::text),
  ('yesterday', (app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) - 1)::text);
create function pg_temp.body(p_date text, p_party int default 4) returns jsonb language sql as $$
  select jsonb_build_object('date', p_date, 'time', '20:00', 'serviceKey', 'cena', 'party', p_party, 'name', '  Ospite Claude ', 'phone', '+39 333 7654321')
$$;
grant execute on function pg_temp.body(text, int) to authenticated;

-- 7. Pins first ------------------------------------------------------------------------------------------------------------------------------------------------------
select is((select string_agg(p.oid::regprocedure::text || '=' || (p.prosecdef and p.proconfig = array['search_path=""'])::text, ' ' order by p.oid::regprocedure::text)
             from pg_proc p where p.oid in ('public.connector_booking_prepare(jsonb)'::regprocedure, 'public.connector_booking_commit(text)'::regprocedure,
                                            'public.connector_eligible_tenants()'::regprocedure)),
  'connector_booking_commit(text)=true connector_booking_prepare(jsonb)=true connector_eligible_tenants()=true',
  'the three public functions are security definer with search_path = ""');
select is((select string_agg(f || ':' || r, ' ' order by f, r)
             from unnest(array['public.connector_booking_prepare(jsonb)', 'public.connector_booking_commit(text)', 'public.connector_eligible_tenants()']) f
            cross join unnest(array['anon', 'authenticated', 'service_role', 'platform_staff']) r where has_function_privilege(r, f::regprocedure, 'execute')),
  'public.connector_booking_commit(text):authenticated public.connector_booking_prepare(jsonb):authenticated public.connector_eligible_tenants():authenticated',
  'only authenticated may run them');
select is((select count(*)::int from unnest(array['app.connector_booking_mac(uuid, text)', 'app.connector_booking_body(jsonb)', 'app.connector_booking_code(text, text)',
                                                  'app.create_staff_reservation_at(uuid, uuid, text, jsonb, timestamptz, text)']) f
             cross join unnest(array['anon', 'authenticated', 'service_role']) r where has_function_privilege(r, f::regprocedure, 'execute')), 0,
  'no API role may run the key, body, code or six-argument staff helpers');
select is((select count(*)::int from unnest(array['anon', 'authenticated', 'service_role']) r
            where has_table_privilege(r, 'app.connector_booking_nonce', 'select, insert, update, delete')), 0, 'no API role may touch the nonce table');
select is(app.connector_write_paths(),
  array['POST /rpc/connector_call_begin', 'POST /rpc/connector_read', 'POST /rpc/connector_booking_prepare', 'POST /rpc/connector_booking_commit',
        'POST /rpc/connector_write_prepare', 'POST /rpc/connector_write_commit'] /* re-pinned on purpose by the MCP catalogue write tools: the catalogue prepare and commit */,
  'the writable connector paths: the call log, the reads and prepare (each read-only after the log row), and the one booking write');
select is((select count(*)::int from vault.secrets where name = 'connector_booking_key'), 1, 'the HMAC key is one Vault secret');
select is((select length(decrypted_secret) from vault.decrypted_secrets where name = 'connector_booking_key'), 64, 'of 32 random bytes in hex');
select is(pg_get_constraintdef((select oid from pg_constraint where conname = 'reservation_source_check')),
  'CHECK ((source = ANY (ARRAY[''online''::text, ''staff''::text, ''claude''::text])))', 'the reservation source gains claude');
select is(pg_temp.out($$select app.create_staff_reservation_at('11111111-1111-4111-8111-111111111111', 'b7000000-0000-4000-8000-000000000001', 'owner',
            pg_temp.body((select v from k where name = 'tomorrow')), clock_timestamp(), 'online')$$), '22023 invalid_request',
  'the six-argument form takes staff or claude only');
insert into k values ('five', app.create_staff_reservation_at('11111111-1111-4111-8111-111111111111', 'b7000000-0000-4000-8000-000000000001', 'owner',
  pg_temp.body((select v from k where name = 'tomorrow'), 2), clock_timestamp())::text);
select is((select r.source from public.reservation r where r.id = (select (v::jsonb ->> 'id')::uuid from k where name = 'five')), 'staff',
  'the five-argument form still books with source staff');

set local role authenticated;

-- 1. prepare ---------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.browser('b6000000-0000-4000-8000-000000000001');
select is(pg_temp.out($$select public.connector_booking_prepare('{}')$$), '42501 insufficient_privilege', 'a browser token cannot prepare');
select pg_temp.conn('b6000000-0000-4000-8000-000000000001');
insert into k values ('prep', pg_temp.prepare(pg_temp.body((select v from k where name = 'tomorrow')),
  $$insert into public.supplier (tenant_id, name, created_by) values ('11111111-1111-4111-8111-111111111111', 'X', 'b7000000-0000-4000-8000-000000000001')$$)::text);
select is((select v::jsonb ->> 'ok' from k where name = 'prep'), 'true', 'the owner prepares a booking');
select is((select v::jsonb #> '{data,preview}' from k where name = 'prep'),
  jsonb_build_object('date', (select v from k where name = 'tomorrow'), 'time', '20:00', 'serviceKey', 'cena', 'serviceName', 'Cena', 'party', 4, 'name', 'Ospite Claude'),
  'the preview: date, time, service, party and the name as the staff procedure stores it');
select is((select (v::jsonb #>> '{data,slotFree}') || ' ' || ((v::jsonb #>> '{data,confirmation}') ~ '^[A-Za-z0-9_-]+\.[0-9a-f]{64}$')::text from k where name = 'prep'),
  'true true', 'the slot is free and the confirmation is base64url payload, a dot and a hex MAC');
select is((select (v::jsonb #>> '{data,expiresAt}')::timestamptz - date_trunc('second', clock_timestamp()) from k where name = 'prep'), interval '10 minutes',
  'the confirmation lasts 10 minutes');
select is((select v::jsonb ->> 'then' from k where name = 'prep'), '25006 cannot execute INSERT in a read-only transaction',
  'the rest of a prepare transaction is read-only');
reset role;
select is((select count(*)::int from public.reservation where source = 'claude'), 0, 'prepare wrote no booking');
set local role authenticated;
select pg_temp.conn('b6000000-0000-4000-8000-000000000001');
select is((pg_temp.prepare(pg_temp.body((select v from k where name = 'tomorrow')) || '{"email": "x@example.test"}') ->> 'code'), 'invalid_request',
  'a key outside the six is refused (no e-mail, locale or tables)');
select is((pg_temp.prepare(pg_temp.body((select v from k where name = 'tomorrow')) - 'phone') ->> 'code'), 'invalid_request', 'every one of the six is required');
select is((pg_temp.prepare(pg_temp.body((select v from k where name = 'tomorrow'), 100)) ->> 'code'), 'invalid_request', 'party 1 to 99, as staff');
select is((pg_temp.prepare(pg_temp.body((select v from k where name = 'yesterday'))) ->> 'code'), 'slot_unavailable', 'a past date is slot_unavailable');
select is((pg_temp.prepare(pg_temp.body((select v from k where name = 'tomorrow')) || '{"time": "12:30"}') ->> 'code'), 'slot_unavailable',
  'a time of another service is slot_unavailable');

-- 2. the token -------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.conn('b6000000-0000-4000-8000-000000000001');
select is(public.connector_booking_commit(null) ->> 'code', 'confirmation_invalid', 'no token');
select is(public.connector_booking_commit('abc.def') ->> 'code', 'confirmation_invalid', 'a malformed token');
select is(public.connector_booking_commit((select left(c, length(c) - 1) || case when right(c, 1) = '0' then '1' else '0' end
                                             from (select v::jsonb #>> '{data,confirmation}' as c from k where name = 'prep') x)) ->> 'code',
  'confirmation_invalid', 'a wrong MAC');
reset role;
insert into k values ('changed', (select rtrim(translate(encode(convert_to(jsonb_set(convert_from(decode(translate(p, '-_', '+/') || repeat('=', (4 - length(p) % 4) % 4), 'base64'), 'UTF8')::jsonb,
                                    '{b,party}', '8')::text, 'UTF8'), 'base64'), E'+/\n', '-_'), '=') || '.' || m
                                  from (select split_part(v::jsonb #>> '{data,confirmation}', '.', 1) as p, split_part(v::jsonb #>> '{data,confirmation}', '.', 2) as m
                                          from k where name = 'prep') x)),
  ('expired', pg_temp.token('b9000000-0000-4000-8000-000000000001', pg_temp.body((select v from k where name = 'tomorrow')), clock_timestamp() - interval '1 second',
                            'bc000000-0000-4000-8000-000000000001')),
  ('pastslot', pg_temp.token('b9000000-0000-4000-8000-000000000001', pg_temp.body((select v from k where name = 'yesterday')), clock_timestamp() + interval '5 minutes',
                             'bc000000-0000-4000-8000-000000000002'));
set local role authenticated;
select pg_temp.conn('b6000000-0000-4000-8000-000000000001');
select is(public.connector_booking_commit((select v from k where name = 'changed')) ->> 'code', 'confirmation_invalid', 'a changed body (party 4 to 8) with the old MAC');
select is(public.connector_booking_commit((select v from k where name = 'expired')) ->> 'code', 'confirmation_invalid', 'an expired token');
select pg_temp.conn('b6000000-0000-4000-8000-000000000002');
select is(public.connector_booking_commit((select v::jsonb #>> '{data,confirmation}' from k where name = 'prep')) ->> 'code', 'confirmation_invalid',
  'the owner''s token presented by the admin''s grant');

-- 3. commit ----------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.conn('b6000000-0000-4000-8000-000000000001');
insert into k values ('done', public.connector_booking_commit((select v::jsonb #>> '{data,confirmation}' from k where name = 'prep'))::text);
select is((select v::jsonb ->> 'ok' from k where name = 'done'), 'true', 'the owner commits the previewed booking');
select is((select (v::jsonb -> 'data') - 'id' from k where name = 'done'),
  jsonb_build_object('date', (select v from k where name = 'tomorrow'), 'time', '20:00', 'party', 4, 'name', 'Ospite Claude'),
  'the reply is this booking''s date, time, party and name');
select is((select string_agg(x, ',' order by x) from jsonb_object_keys((select v::jsonb -> 'data' from k where name = 'done')) x), 'date,id,name,party,time',
  'and nothing else (no phone, no other guest)');
select is(public.connector_booking_commit((select v::jsonb #>> '{data,confirmation}' from k where name = 'prep')) ->> 'code', 'confirmation_invalid', 'a replay is refused');
reset role;
select is((select r.source || ',' || r.status || ',' || r.party || ',' || r.service_key || ',' || (r.privacy_ack_at is null)::text || ',' || c.name || ',' || c.phone
             from public.reservation r join public.reservation_contact c on c.reservation_id = r.id and c.tenant_id = r.tenant_id
            where r.id = (select (v::jsonb #>> '{data,id}')::uuid from k where name = 'done')),
  'claude,accepted,4,cena,true,Ospite Claude,393337654321', 'stored as the staff procedure stores it, with source claude and no privacy acknowledgement');
select is((select e.kind || ',' || e.created_by from public.reservation_event e where e.reservation_id = (select (v::jsonb #>> '{data,id}')::uuid from k where name = 'done')),
  'created_by_staff,b7000000-0000-4000-8000-000000000001', 'its ledger row, by the grant''s member');
select is((select e.after || jsonb_build_object('by', e.created_by, 'type', e.entity_type) from public.audit_event e
            where e.action = 'reservation.created_by_connector' and e.entity_id = (select (v::jsonb #>> '{data,id}')::uuid from k where name = 'done')),
  jsonb_build_object('party', 4, 'date', (select v from k where name = 'tomorrow'), 'service', 'cena', 'by', 'b7000000-0000-4000-8000-000000000001', 'type', 'reservation'),
  'the audit row: party, date and service only, by the grant''s member');
select is((select count(*)::int from app.connector_booking_nonce), 1, 'one nonce used');
-- Review of PR 3b: Prenotazioni lists the Claude booking for the owner in the browser, with its source (AT13).
set local role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', 'b6000000-0000-4000-8000-000000000001', 'role', 'authenticated', 'aal', 'aal2',
  'tenant_id', '11111111-1111-4111-8111-111111111111', 'session_id', 'ca000000-0000-4000-8000-000000000003')::text, true);
select is((select r ->> 'source' from jsonb_array_elements(public.reservations_day((select v from k where name = 'tomorrow')::date) -> 'services') s,
                  jsonb_array_elements(s -> 'reservations') r
            where r ->> 'id' = (select v::jsonb #>> '{data,id}' from k where name = 'done')), 'claude',
  'the owner''s day view lists the Claude booking with source claude');
reset role;

-- 4. slot gone, write limit -------------------------------------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.conn('b6000000-0000-4000-8000-000000000001');
select is(public.connector_booking_commit((select v from k where name = 'pastslot')) ->> 'code', 'slot_unavailable', 'a slot gone at commit (a past date) is slot_unavailable');
reset role;
select is((select count(*)::int from app.connector_booking_nonce), 1, 'and its token stays unused (the nonce was rolled back with the booking)');
-- 28 more Claude bookings this hour (29 with the one above): the 30th passes, the 31st is refused.
select count(app.create_staff_reservation_at('11111111-1111-4111-8111-111111111111', 'b7000000-0000-4000-8000-000000000001', 'owner',
         pg_temp.body((select v from k where name = 'tomorrow'), 2), clock_timestamp(), 'claude')) from generate_series(1, 28);
insert into k values
  ('n30', pg_temp.token('b9000000-0000-4000-8000-000000000002', pg_temp.body((select v from k where name = 'tomorrow'), 3), clock_timestamp() + interval '5 minutes',
                        'bc000000-0000-4000-8000-000000000003')),
  ('n31', pg_temp.token('b9000000-0000-4000-8000-000000000002', pg_temp.body((select v from k where name = 'tomorrow'), 3), clock_timestamp() + interval '5 minutes',
                        'bc000000-0000-4000-8000-000000000004'));
set local role authenticated;
select pg_temp.conn('b6000000-0000-4000-8000-000000000002');
select is(public.connector_booking_commit((select v from k where name = 'n30')) ->> 'ok', 'true', 'the 30th Claude booking of the hour passes (the admin''s grant)');
select is(public.connector_booking_commit((select v from k where name = 'n31')) ->> 'code', 'rate_limited', 'the 31st is rate_limited');

-- 5. refusals and tenant B ----------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.conn('b6000000-0000-4000-8000-000000000003');
select is(public.connector_booking_commit((select v from k where name = 'n31')) ->> 'code', 'connector_not_granted', 'a chef token gets nothing');
select is(pg_temp.prepare(pg_temp.body((select v from k where name = 'tomorrow'))) ->> 'code', 'connector_not_granted', 'nor a preview');
reset role;
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values ('11111111-1111-4111-8111-111111111111', false, 'b7000000-0000-4000-8000-000000000001');
set local role authenticated;
select pg_temp.conn('b6000000-0000-4000-8000-000000000002');
select is(public.connector_booking_commit((select v from k where name = 'n31')) ->> 'code', 'connector_disabled', 'the switch off refuses the commit');
reset role;
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values ('11111111-1111-4111-8111-111111111111', true, 'b7000000-0000-4000-8000-000000000001');
update public.connector_grant set revoked_at = clock_timestamp(), revoked_by = 'b7000000-0000-4000-8000-000000000001'
 where id = 'b9000000-0000-4000-8000-000000000002';
set local role authenticated;
select is(public.connector_booking_commit((select v from k where name = 'n31')) ->> 'code', 'connector_not_granted', 'a revoked grant refuses the commit');
reset role;
select is((select count(*)::int from public.reservation where tenant_id = '22222222-2222-4222-8222-222222222222'), 0, 'tenant B is never touched');

-- 6. connector_eligible_tenants ---------------------------------------------------------------------------------------------------------------------------------------
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('b7000000-0000-4000-8000-000000000006', '22222222-2222-4222-8222-222222222222', 'b6000000-0000-4000-8000-000000000003', 'chef', 'Cuoco in B');
set local role authenticated;
select pg_temp.browser('b6000000-0000-4000-8000-000000000001');
select is(public.connector_eligible_tenants(), jsonb_build_array(
    jsonb_build_object('tenantId', '11111111-1111-4111-8111-111111111111', 'name', 'Osteria Demo A', 'role', 'owner', 'eligible', true, 'reason', null),
    jsonb_build_object('tenantId', '22222222-2222-4222-8222-222222222222', 'name', 'Osteria Demo B', 'role', 'owner', 'eligible', false, 'reason', 'disabled')),
  'the owner sees both venues: A eligible, B with the switch off');
select pg_temp.browser('b6000000-0000-4000-8000-000000000003');
select is(public.connector_eligible_tenants() -> 0 ->> 'reason', 'role', 'a chef membership is listed with the reason role');
select pg_temp.browser('b6000000-0000-4000-8000-000000000001', 'aal1');
select is(pg_temp.out('select public.connector_eligible_tenants()'), 'P0001 mfa_required', 'aal1 is refused');
select pg_temp.conn('b6000000-0000-4000-8000-000000000001');
select is(pg_temp.out('select public.connector_eligible_tenants()'), '42501 insufficient_privilege', 'a connector token is refused');

select * from finish();
rollback;
