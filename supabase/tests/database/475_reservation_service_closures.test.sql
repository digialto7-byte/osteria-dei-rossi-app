-- Service closures (founder 2026-12-29; 20261229100000_reservation_service_closures.sql): dinner of one date closed, lunch and every other date open. The setting (bounds,
-- audit, roles, tenant isolation), the slot check, the public slots and the public request as anon, the staff paths (by hand allowed, a move refused, an existing booking
-- untouched), the staff day reply, and Claude (refused on a closed service and a closed day). Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(50);

create function pg_temp.go(stmt text) returns text language plpgsql as $$
declare
  v_out text;
  state text;
  msg text;
  det text;
begin
  execute stmt into v_out;
  return v_out;
exception when others then
  get stacked diagnostics state = returned_sqlstate, msg = message_text, det = pg_exception_detail;
  return state || ' ' || msg || coalesce(' ' || nullif(det, ''), '');
end
$$;
create function pg_temp.call(p_role text, stmt text) returns text language plpgsql as $$
declare
  v_out text;
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'aal', 'aal2', 'app_role', case p_role when 'ownerb' then 'owner' else p_role end,
    'sub', case p_role when 'owner' then 'a0000000-0000-4000-8000-00000000000a' when 'waiter' then 'd0000000-0000-4000-8000-00000000000d' else 'b0000000-0000-4000-8000-00000000000b' end,
    'tenant_id', case p_role when 'ownerb' then '22222222-2222-4222-8222-222222222222' else '11111111-1111-4111-8111-111111111111' end)::text, true);
  set local role authenticated;
  v_out := pg_temp.go(stmt);
  reset role;
  return v_out;
end
$$;
create function pg_temp.sv(p_body text, p_role text default 'owner') returns text language sql as $$
  select pg_temp.call(p_role, format('select public.set_reservation_settings(%L::jsonb)::text', p_body))
$$;
grant execute on function pg_temp.go(text) to authenticated, anon;
-- A public call as the route makes it: anon, the real clock, the gate MAC.
create function pg_temp.pub(p_fn text, p_extra text) returns text language plpgsql as $$
declare
  v_ts bigint := extract(epoch from clock_timestamp())::bigint;
  v_out text;
  v_sql text := format('select public.%I(%L, %s, %L, %s)::text', p_fn, 'osteria-demo-a', v_ts,
    encode(extensions.hmac('resv-gate|v1|' || p_fn || '|osteria-demo-a|' || v_ts::text, 'test-gate-key-0123456789-abcdefghij', 'sha256'), 'hex'), p_extra);
begin
  set local role anon;
  v_out := pg_temp.go(v_sql);
  reset role;
  return v_out;
end
$$;

insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test'), ('b0000000-0000-4000-8000-00000000000b', 'owner-b@example.test'), ('d0000000-0000-4000-8000-00000000000d', 'waiter-a@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'), ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT11111111115');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo'),
  ('b1000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222', 'b0000000-0000-4000-8000-00000000000b', 'owner', 'Titolare B Demo'),
  ('d1000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'd0000000-0000-4000-8000-00000000000d', 'waiter', 'Cameriere Demo');
delete from vault.secrets where name in ('reservation_gate_key', 'reservation_gate_key_next', 'reservation_hash_salt');
select vault.create_secret('test-gate-key-0123456789-abcdefghij', 'reservation_gate_key');
select vault.create_secret('test-salt-0123456789-abcdef', 'reservation_hash_salt');
-- D = ten days out (dinner closed), E = the day after; F = twelve days out (the whole day is closed later).
create temp table d as select (app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) + 10) as d, (app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) + 11) as e,
                              (app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) + 12) as f;
grant select on d to authenticated, anon;
create function pg_temp.pair(p_date date, p_key text) returns text language sql as $$ select jsonb_build_object('date', p_date, 'serviceKey', p_key)::text $$;

-- The setting ----------------------------------------------------------------------------------------------------------------------------------------------------
select is(app.reservation_settings_row('11111111-1111-4111-8111-111111111111') -> 'closed_services', '[]'::jsonb, 'no closed service by default');
select is(pg_temp.sv('{"publicSlug": "osteria-demo-a", "privacyControllerName": "Osteria Demo S.r.l. (demo)", "privacyContactEmail": "privacy@example.com", "enabled": true}')::jsonb -> 'closedServices', '[]'::jsonb, 'the settings reply lists none');
select is(pg_temp.sv(x.b), 'P0001 reservation_settings_invalid {"reason": "closed_services"}', x.n) from (values
  ('{"closedServices": "cena"}', 'not an array is refused'),
  ('{"closedServices": null}', 'null is refused'),
  ('{"closedServices": ["1998-12-31"]}', 'an item that is not an object is refused'),
  ('{"closedServices": [{"date": "1998-12-31"}]}', 'a missing key is refused'),
  ('{"closedServices": [{"date": "1998-12-31", "serviceKey": "cena", "note": "x"}]}', 'an extra key is refused'),
  ('{"closedServices": [{"date": "1998-02-30", "serviceKey": "cena"}]}', 'a date that does not exist is refused'),
  ('{"closedServices": [{"date": "1998-12-31", "serviceKey": 1}]}', 'a key that is not text is refused'),
  ('{"closedServices": [{"date": "1998-12-31", "serviceKey": "brunch"}]}', 'a service the venue does not have is refused')) x(b, n);
select is(pg_temp.sv((select jsonb_build_object('closedServices', jsonb_agg(jsonb_build_object('date', date '1998-01-01' + g, 'serviceKey', 'cena')))::text from generate_series(0, 366) g)),
          'P0001 reservation_settings_invalid {"reason": "closed_services"}', '367 pairs are refused');
select is(jsonb_array_length(pg_temp.sv((select jsonb_build_object('closedServices', jsonb_agg(jsonb_build_object('date', date '1998-01-01' + g, 'serviceKey', 'cena')))::text from generate_series(0, 365) g))::jsonb -> 'closedServices'),
          366, '366 pairs are saved');
select is(pg_temp.sv((select format('{"closedServices": [%s, %s, %s, %s]}', pg_temp.pair(d, 'cena'), pg_temp.pair('2020-12-31', 'pranzo'), pg_temp.pair('2020-12-31', 'cena'), pg_temp.pair(d, 'cena')) from d))::jsonb -> 'closedServices',
          (select format('[%s, %s, %s]', pg_temp.pair('2020-12-31', 'cena'), pg_temp.pair('2020-12-31', 'pranzo'), pg_temp.pair(d, 'cena'))::jsonb from d), 'saved sorted, without duplicates; a past date may stay');
select is((select after from public.audit_event where entity_type = 'reservation_settings' and tenant_id = '11111111-1111-4111-8111-111111111111' order by created_at desc, id desc limit 1), '{"fields": ["closed_services"]}'::jsonb, 'one audit row that names the field, not the values');
select is(pg_temp.sv((select format('{"closedServices": [%s, %s, %s]}', pg_temp.pair(d, 'cena'), pg_temp.pair('2020-12-31', 'pranzo'), pg_temp.pair('2020-12-31', 'cena')) from d))::jsonb -> 'changed', 'false'::jsonb, 'the same pairs in another order change nothing');
select is(left(pg_temp.sv('{"closedServices": []}', 'waiter'), 5), '42501', 'a waiter cannot change it');
select is(pg_temp.sv('{"closedServices": []}', 'ownerb')::jsonb -> 'closedServices', '[]'::jsonb, 'tenant B sees only its own (none)');
select is(left(pg_temp.go($$insert into public.reservation_settings (tenant_id, closed_services) values ('22222222-2222-4222-8222-222222222222', '[{"x": 1}]')$$), 5), '23514', 'the table check refuses a malformed list');
-- A key an older version of the services had stays saveable.
update public.reservation_settings set closed_services = closed_services || '[{"date": "2021-01-01", "serviceKey": "brunch"}]' where tenant_id = '11111111-1111-4111-8111-111111111111';
select is(jsonb_array_length(pg_temp.sv((select format('{"closedServices": [%s, %s]}', pg_temp.pair(d, 'cena'), pg_temp.pair('2021-01-01', 'brunch')) from d))::jsonb -> 'closedServices'), 2, 'a key already saved never blocks a save');
select is(jsonb_array_length(pg_temp.sv((select format('{"closedServices": [%s]}', pg_temp.pair(d, 'cena')) from d))::jsonb -> 'closedServices'), 1, 'and it can be taken out');

-- The slot check --------------------------------------------------------------------------------------------------------------------------------------------------
create function pg_temp.reason(p_date date, p_key text, p_time time, p_tenant uuid default '11111111-1111-4111-8111-111111111111') returns text language sql as $$
  select coalesce(app.reservation_slot_reason(p_tenant, p_date, p_key, p_time, 2, clock_timestamp(), null, null), 'free')
$$;
select is((select pg_temp.reason(d, 'cena', '20:00') from d), 'service_closed', 'dinner of the date is service_closed');
select is((select pg_temp.reason(d, 'pranzo', '12:30') from d), 'free', 'lunch of the same date is free');
select is((select pg_temp.reason(e, 'cena', '20:00') from d), 'free', 'dinner of the next day is free');
select is((select pg_temp.reason(d, 'cena', '20:00', '22222222-2222-4222-8222-222222222222') from d), 'free', 'dinner of tenant B on the same date is free');

-- The public page, as anon ------------------------------------------------------------------------------------------------------------------------------------------
create temp table sl as select pg_temp.pub('reservation_slots', format('%L, 2', d))::jsonb as j, pg_temp.pub('reservation_slots', format('%L, 2', e))::jsonb as k from d;
select is((select j -> 'closed' from sl), 'false'::jsonb, 'the date itself is not closed');
select is((select j -> 'services' -> 1 from sl), '{"key": "cena", "name": "Cena", "slots": [], "closed": true}'::jsonb, 'dinner: closed, no time at all');
select is((select jsonb_array_length(j -> 'services' -> 0 -> 'slots')::text || (j -> 'services' -> 0 ? 'closed')::text from sl), '9false', 'lunch: its times, and no closed key');
select is((select k::text like '%"closed": true%' from sl), false, 'the next day has nothing closed');
create function pg_temp.req(p_date date, p_key text, p_time text) returns text language sql as $$
  select pg_temp.pub('request_reservation', format('%L::jsonb, %L', jsonb_build_object('date', p_date, 'serviceKey', p_key, 'time', p_time, 'party', 2, 'name', 'Cliente Demo', 'phone', '+39 000 0000001',
    'email', 'cliente.demo@example.com', 'locale', 'it', 'privacyNoticeVersion', 'v1'), '203.0.113.7'))
$$;
select is((select pg_temp.req(d, 'cena', '20:00') from d), 'P0001 slot_unavailable {"reason": "service_closed"}', 'a public request for that dinner is refused');
select is((select pg_temp.req(d, 'pranzo', '12:30') from d), '{"status": "received"}', 'for lunch it is received');
select is((select pg_temp.req(e, 'cena', '20:00') from d), '{"status": "received"}', 'for the next dinner too');
select pg_temp.sv((select format('{"closedServices": [%s, %s]}', pg_temp.pair(d, 'cena'), pg_temp.pair(d, 'pranzo')) from d));
select is((select pg_temp.pub('reservation_slots', format('%L, 2', d))::jsonb - 'date' from d), '{"closed": true, "services": []}'::jsonb, 'every online service closed: the same reply as a closed date');
select pg_temp.sv((select format('{"closedServices": [%s, %s]}', pg_temp.pair(d, 'cena'), pg_temp.pair(e, 'cena')) from d));

-- Existing bookings and the staff (dinner of E, booked above, is closed now) ---------------------------------------------------------------------------------------------
create temp table r as select r.id, r.business_date from public.reservation r where r.service_key = 'cena' and r.tenant_id = '11111111-1111-4111-8111-111111111111';
create function pg_temp.tw(p_what text, p_body jsonb) returns text language sql as $$
  select pg_temp.go(format('select app.%s_at(%L, %L, %L, %L, %L::jsonb, clock_timestamp())::text', p_what, '11111111-1111-4111-8111-111111111111', 'a1000000-0000-4000-8000-00000000000a', 'owner', (select id from r), p_body))
$$;
select is((select status::text from public.reservation where id = (select id from r)), 'pending', 'closing the service leaves the pending request as it is');
select is((select pg_temp.tw('move_reservation', jsonb_build_object('date', e, 'time', '20:00', 'serviceKey', 'cena', 'party', 3))::jsonb ->> 'party' from d), '3', 'changing only the party is allowed');
select is(pg_temp.tw('accept_reservation', '{"tableIds": null, "groupId": null}')::jsonb ->> 'status', 'accepted', 'confirming it is allowed');
select is((select pg_temp.tw('move_reservation', jsonb_build_object('date', e, 'time', '20:30', 'serviceKey', 'cena', 'party', 3)) from d), 'P0001 slot_unavailable {"reason": "service_closed"}', 'another time of the closed service is refused');
select is((select pg_temp.tw('move_reservation', jsonb_build_object('date', d, 'time', '20:00', 'serviceKey', 'cena', 'party', 3)) from d), 'P0001 slot_unavailable {"reason": "service_closed"}', 'and so is a move onto another closed dinner');
create function pg_temp.staff(p_date date) returns jsonb language sql as $$
  select jsonb_build_object('date', p_date, 'time', '20:00', 'serviceKey', 'cena', 'party', 2, 'name', 'Cliente Demo', 'phone', '+39 000 0000002')
$$;
select is((select pg_temp.call('waiter', format('select public.create_staff_reservation(%L::jsonb)::text', pg_temp.staff(d)))::jsonb ->> 'status' from d), 'accepted', 'staff book it by hand all the same (as on a closed date)');
select is((select pg_temp.call('waiter', format('select public.reservations_day(%L)::text', d))::jsonb -> 'closedServices' from d), (select format('[%s, %s]', pg_temp.pair(d, 'cena'), pg_temp.pair(e, 'cena'))::jsonb from d), 'the staff day names the closed services from today on');
select is((select pg_temp.call('ownerb', format('select public.reservations_day(%L)::text', d))::jsonb ? 'closedServices' from d), false, 'tenant B gets no such key');

-- Claude -----------------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.sv((select format('{"closedDates": ["%s"]}', f) from d));
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at, secret) values
  ('b8000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000a', 'totp', 'totp', 'verified', now(), now(), 'fake-secret-a');
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values ('11111111-1111-4111-8111-111111111111', true, 'a1000000-0000-4000-8000-00000000000a');
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('b9000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');
create function pg_temp.token(p_body jsonb, p_nonce uuid) returns text language sql as $$
  select rtrim(translate(encode(convert_to(x.p, 'UTF8'), 'base64'), E'+/\n', '-_'), '=') || '.' || app.connector_booking_mac('b9000000-0000-4000-8000-000000000001', x.p)
    from (select jsonb_build_object('b', p_body, 'e', date_trunc('second', clock_timestamp() + interval '5 minutes'), 'n', p_nonce)::text as p) x
$$;
create temp table tok as select pg_temp.token(pg_temp.staff(d), 'bc000000-0000-4000-8000-000000000001') as closed, pg_temp.token(pg_temp.staff(f), 'bc000000-0000-4000-8000-000000000002') as day,
                                pg_temp.token(pg_temp.staff(d) || '{"serviceKey": "pranzo", "time": "12:30"}', 'bc000000-0000-4000-8000-000000000003') as open from d;
grant select on tok to authenticated;
-- As the connector's token; each call is rolled back (prepare turns its transaction read-only).
create function pg_temp.conn(stmt text) returns jsonb language plpgsql as $$
declare
  v text;
begin
  perform set_config('request.jwt.claims', jsonb_build_object('sub', 'a0000000-0000-4000-8000-00000000000a', 'role', 'authenticated', 'aal', 'aal1', 'client_id', 'client-claude',
    'connector', true, 'session_id', 'ca000000-0000-4000-8000-000000000001')::text, true);
  begin
    set local role authenticated;
    execute stmt into v;
    raise exception using message = v, errcode = 'P0099';
  exception when sqlstate 'P0099' then
    v := sqlerrm;
  end;
  return v::jsonb;
end
$$;
select is((select pg_temp.conn(format('select public.connector_booking_prepare(%L)::text', pg_temp.staff(d))) from d), '{"ok": false, "code": "service_closed"}'::jsonb, 'Claude: the preview of a closed service is refused');
select is((select pg_temp.conn(format('select public.connector_booking_prepare(%L)::text', pg_temp.staff(f))) from d), '{"ok": false, "code": "closed"}'::jsonb, 'Claude: and of a closed day');
select is((select pg_temp.conn(format('select public.connector_booking_prepare(%L)::text', pg_temp.staff(d) || '{"serviceKey": "pranzo", "time": "12:30"}')) from d) ->> 'ok', 'true', 'Claude: lunch of that date is previewed');
select is((select pg_temp.conn(format('select public.connector_booking_prepare(%L)::text', pg_temp.staff(d + 1) || '{"time": "00:30"}')) from d), '{"ok": false, "code": "service_closed"}'::jsonb, 'Claude: half past midnight belongs to the dinner of the closed date');
select is(pg_temp.conn((select format('select public.connector_booking_commit(%L)::text', closed) from tok)), '{"ok": false, "code": "service_closed"}'::jsonb, 'Claude: closed after the preview, the commit is refused');
select is(pg_temp.conn((select format('select public.connector_booking_commit(%L)::text', day) from tok)), '{"ok": false, "code": "closed"}'::jsonb, 'Claude: the same for a closed day');
select is(pg_temp.conn((select format('select public.connector_booking_commit(%L)::text', open) from tok)) ->> 'ok', 'true', 'Claude: the open service is booked');
create temp table av as select pg_temp.conn(format('select public.connector_read(%L, %L)::text', 'disponibilita', jsonb_build_object('date', d, 'party', 2))) -> 'data' as d,
                               pg_temp.conn(format('select public.connector_read(%L, %L)::text', 'disponibilita', jsonb_build_object('date', f, 'party', 2))) -> 'data' as f from d;
select is((select (d -> 'bookable')::text || (d -> 'services' -> 0 ? 'closed')::text || (d -> 'services' -> 1 -> 'closed')::text || jsonb_array_length(d -> 'services' -> 1 -> 'onlineSlots')::text from av), 'truefalsetrue0', 'disponibilita: dinner closed with no online slot, lunch not');
select is((select (f -> 'bookable')::text || (f -> 'onlineClosed')::text from av), 'falsetrue', 'disponibilita: a closed day is not bookable');

select is((select count(*)::int from unnest(array['app.reservation_closed_services_ok(jsonb)', 'app.connector_booking_closure(uuid, jsonb)', 'app.reservation_slot_reason(uuid, date, text, time, integer, timestamptz, text[], uuid)',
             'app.reservation_slots_json(uuid, date, integer, timestamptz)', 'app.connector_dispatch(text, jsonb)']) f cross join unnest(array['anon', 'authenticated', 'service_role']) r
            where has_function_privilege(r, f::regprocedure, 'execute')), 0, 'no API role may run the helpers');

select * from finish();
rollback;
