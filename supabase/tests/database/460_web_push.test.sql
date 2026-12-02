-- Web push for new reservations (docs/plans/2026-12-02-web-push-reservations.md; ADR-051):
--   1. pins: definer and search_path, grants (subscribe and unsubscribe for authenticated, claim and finish for service_role only), the tables closed but the
--      person's own subscriptions, the cron job, the purge list, the job_run check;
--   2. the endpoint allowlist (exact host or exact suffix) and the subscribe body (keys, roles: chef and waiter 42501, anon nothing);
--   3. RLS: a person reads only their own subscriptions; unsubscribe touches only their own;
--   4. the trigger: an online request (no app user) notifies every owner and admin; a staff booking never notifies its creator; a Claude booking never
--      notifies the member of the grant; the connector's prepare leaves no outbox row; a booking whose only subscriber is its creator writes nothing;
--   5. claim and finish: the payload (type, venue, url only), the lease, sent, retry with backoff, rejected, gone (the subscription is deleted), the
--      attempt cap, a person no longer owner or admin is skipped, the 7-day retention. Fake data only.
begin;
-- A scheduled pg_cron job on the local stack can commit an app.job_run row mid-test; this lock makes it wait for the rollback (tests/guards/pgtap-job-run-lock.test.ts).
lock table app.job_run in share row exclusive mode;
-- Clean slate: a cron row committed just before this file started must not be counted either; the rollback restores every row.
delete from app.job_run;
create extension if not exists pgtap with schema extensions;
select plan(101);

insert into auth.users (id, email) values
  ('c6000000-0000-4000-8000-000000000001', 'owner-a@example.test'),
  ('c6000000-0000-4000-8000-000000000002', 'admin-a@example.test'),
  ('c6000000-0000-4000-8000-000000000003', 'chef-a@example.test'),
  ('c6000000-0000-4000-8000-000000000004', 'waiter-a@example.test'),
  ('c6000000-0000-4000-8000-000000000005', 'owner-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000001');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('c7000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'c6000000-0000-4000-8000-000000000001', 'owner', 'Titolare A'),
  ('c7000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'c6000000-0000-4000-8000-000000000002', 'admin', 'Amministratore A'),
  ('c7000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'c6000000-0000-4000-8000-000000000003', 'chef', 'Cuoco A'),
  ('c7000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', 'c6000000-0000-4000-8000-000000000004', 'waiter', 'Cameriere A'),
  ('c7000000-0000-4000-8000-000000000005', '22222222-2222-4222-8222-222222222222', 'c6000000-0000-4000-8000-000000000005', 'owner', 'Titolare B');
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at, secret) values
  ('c8000000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000001', 'totp', 'totp', 'verified', now(), now(), 'fake-secret-a'),
  ('c8000000-0000-4000-8000-000000000002', 'c6000000-0000-4000-8000-000000000002', 'totp', 'totp', 'verified', now(), now(), 'fake-secret-b');
insert into public.reservation_settings (tenant_id, public_slug, privacy_controller_name, privacy_contact_email, enabled) values
  ('11111111-1111-4111-8111-111111111111', 'osteria-demo-a', 'Osteria Demo S.r.l. (demo)', 'privacy@example.com', true),
  ('22222222-2222-4222-8222-222222222222', 'osteria-demo-b', 'Osteria Demo B S.r.l. (demo)', 'privacy-b@example.com', true);
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values
  ('11111111-1111-4111-8111-111111111111', true, 'c7000000-0000-4000-8000-000000000001');
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('c9000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'c6000000-0000-4000-8000-000000000001',
   'c7000000-0000-4000-8000-000000000001', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');

-- A browser call as a person of a tenant (aal2), returning the text or 'SQLSTATE message'.
create function pg_temp.as_user(p_auth uuid, p_tenant uuid, p_role text, stmt text) returns text language plpgsql as $$
declare
  v_out text;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_auth, 'role', 'authenticated', 'tenant_id', p_tenant, 'app_role', p_role, 'aal', 'aal2',
    'session_id', 'ca000000-0000-4000-8000-000000000009')::text, true);
  set local role authenticated;
  execute stmt into v_out;
  reset role;
  perform set_config('request.jwt.claims', '{}', true);
  return v_out;
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '{}', true);
  return sqlstate || ' ' || sqlerrm;
end
$$;
create function pg_temp.out(p_sql text) returns text language plpgsql as $$
declare
  v_out text;
begin
  execute p_sql into v_out;
  return coalesce(v_out, 'ok');
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
create function pg_temp.sub(p_endpoint text) returns jsonb language sql as $$
  select jsonb_build_object('endpoint', p_endpoint, 'keys', jsonb_build_object('p256dh', 'B' || repeat('A', 86), 'auth', repeat('A', 22)), 'userAgent', 'Safari iPhone (demo)')
$$;
create function pg_temp.owner_a(stmt text) returns text language sql as $$
  select pg_temp.as_user('c6000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'owner', stmt)
$$;
create function pg_temp.admin_a(stmt text) returns text language sql as $$
  select pg_temp.as_user('c6000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'admin', stmt)
$$;
create temp table k (name text primary key, v text);
grant select, insert on k to authenticated;
insert into k values ('tomorrow', (app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) + 1)::text);
create function pg_temp.staff_body(p_time text) returns jsonb language sql as $$
  select jsonb_build_object('date', (select v from k where name = 'tomorrow'), 'time', p_time, 'serviceKey', 'cena', 'party', 2, 'name', 'Cliente Demo', 'phone', '+39 000 0000001')
$$;
grant execute on function pg_temp.staff_body(text) to authenticated;

-- 1. Pins ---------------------------------------------------------------------------------------------------------------------------------------------------------
select is((select string_agg(p.oid::regprocedure::text || '=' || (p.prosecdef and p.proconfig = array['search_path=""'])::text, ' ' order by p.oid::regprocedure::text)
             from pg_proc p where p.oid in ('public.push_subscribe(jsonb)'::regprocedure, 'public.push_unsubscribe(text)'::regprocedure,
                                            'public.push_claim(integer)'::regprocedure, 'public.push_finish(uuid,text,text)'::regprocedure,
                                            'app.push_enqueue_reservation()'::regprocedure, 'app.push_claim_at(integer,timestamp with time zone)'::regprocedure,
                                            'app.push_finish_at(uuid,text,text,timestamp with time zone)'::regprocedure, 'app.push_due(timestamp with time zone)'::regprocedure)),
  'app.push_claim_at(integer,timestamp with time zone)=true app.push_due(timestamp with time zone)=true app.push_enqueue_reservation()=true '
  'app.push_finish_at(uuid,text,text,timestamp with time zone)=true push_claim(integer)=true push_finish(uuid,text,text)=true push_subscribe(jsonb)=true push_unsubscribe(text)=true',
  'every push function is SECURITY DEFINER with an empty search_path');
select is((select string_agg(f || ':' || r, ' ' order by f, r) from (
             select f, r from unnest(array['public.push_subscribe(jsonb)', 'public.push_unsubscribe(text)', 'public.push_claim(integer)', 'public.push_finish(uuid,text,text)']) f,
                    unnest(array['anon', 'authenticated', 'service_role']) r
              where has_function_privilege(r, f, 'execute')) x),
  'public.push_claim(integer):service_role public.push_finish(uuid,text,text):service_role public.push_subscribe(jsonb):authenticated public.push_unsubscribe(text):authenticated',
  'subscribe and unsubscribe for authenticated, claim and finish for service_role, nothing for anon');
select is((select count(*)::int from unnest(array['app.push_enqueue_reservation()', 'app.push_claim_at(integer,timestamp with time zone)',
                                                  'app.push_finish_at(uuid,text,text,timestamp with time zone)', 'app.push_due(timestamp with time zone)',
                                                  'app.push_endpoint_ok(text)']) f,
                                     unnest(array['anon', 'authenticated', 'service_role']) r where has_function_privilege(r, f, 'execute')), 0,
  'no API role runs the app helpers');
select is((select string_agg(t || ':' || r || ':' || p, ' ' order by t, r, p) from (
             select t, r, p from unnest(array['public.push_subscription', 'public.push_outbox', 'public.push_delivery']) t,
                    unnest(array['anon', 'authenticated', 'service_role']) r, unnest(array['select', 'insert', 'update', 'delete']) p
              where has_table_privilege(r, t, p)) x),
  'public.push_subscription:authenticated:select', 'the tables are closed but the select of the subscriptions for authenticated');
select is((select bool_and(relrowsecurity) from pg_class where oid in ('public.push_subscription'::regclass, 'public.push_outbox'::regclass, 'public.push_delivery'::regclass)),
  true, 'RLS is on for the three tables');
select is((select schedule || ' ' || command from cron.job where jobname = 'web-push'),
  $c$* * * * * select app.call_cron_route('/api/cron/push') where app.push_due()$c$, 'the cron job web-push runs every minute and calls the route only when a delivery is due');
select is(array['push_delivery', 'push_outbox'] <@ app.demo_purge_tables() and not 'push_subscription' = any (app.demo_purge_tables()), true,
  'the outbox and the deliveries are purged; the subscriptions are not (a device setting)');
select lives_ok($$ insert into app.job_run (job, started_at, finished_at, ok, items) values ('web-push', now(), now(), true, 1) $$, 'job_run accepts the job web-push');
select is((select tgname::text from pg_trigger where tgrelid = 'public.reservation_event'::regclass and tgfoid = 'app.push_enqueue_reservation()'::regprocedure),
  'reservation_event_push_enqueue', 'the trigger on public.reservation_event (the booking''s first event names its creator)');

-- 2. The endpoint allowlist -----------------------------------------------------------------------------------------------------------------------------------------
select is(app.push_endpoint_ok('https://fcm.googleapis.com/fcm/send/fake-0001'), true, 'FCM');
select is(app.push_endpoint_ok('https://web.push.apple.com/QFake0002'), true, 'Apple (a host ending in .push.apple.com)');
select is(app.push_endpoint_ok('https://updates.push.services.mozilla.com/wpush/v2/fake-0003'), true, 'Mozilla');
select is(app.push_endpoint_ok('https://wns2-par02p.notify.windows.com/w/?token=fake0004'), true, 'Windows (a host ending in .notify.windows.com)');
select is(app.push_endpoint_ok('http://fcm.googleapis.com/fcm/send/fake-0001'), false, 'not https');
select is(app.push_endpoint_ok('https://fcm.googleapis.com.evil.example/fcm/send/x'), false, 'a known host as a prefix of another');
select is(app.push_endpoint_ok('https://evilpush.apple.com/QFake0002'), false, 'a suffix without its dot');
select is(app.push_endpoint_ok('https://push.apple.com.evil.example/QFake0002'), false, 'the Apple suffix inside another host');
select is(app.push_endpoint_ok('https://user@fcm.googleapis.com/fcm/send/fake'), false, 'user info');
select is(app.push_endpoint_ok('https://fcm.googleapis.com:8443/fcm/send/fake'), false, 'a port');
select is(app.push_endpoint_ok('https://127.0.0.1/fcm/send/fake-0001'), false, 'an address');
select is(app.push_endpoint_ok('https://FCM.googleapis.com/fcm/send/fake-0001'), false, 'upper case');
select is(app.push_endpoint_ok('https://fcm.googleapis.com/fcm/send/' || repeat('a', 1000)), false, 'longer than 1024');
select is(app.push_endpoint_ok('https://fcm.googleapis.com/fcm/send/a b'), false, 'a space');

-- 3. Subscribe, RLS, unsubscribe -------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.owner_a(format('select public.push_subscribe(%L)::jsonb ->> %L', pg_temp.sub('https://fcm.googleapis.com/fcm/send/fake-owner-a'), 'created')), 'true',
  'the owner subscribes a browser');
select is(pg_temp.admin_a(format('select public.push_subscribe(%L)::jsonb ->> %L', pg_temp.sub('https://web.push.apple.com/QFakeAdminA'), 'created')), 'true',
  'the admin too');
select is(pg_temp.owner_a(format('select public.push_subscribe(%L)::jsonb ->> %L', pg_temp.sub('https://fcm.googleapis.com/fcm/send/fake-owner-a'), 'created')), 'false',
  'the same browser again updates it');
select is((select count(*)::int from public.audit_event where action = 'app_user.push_subscribed'), 2, 'two audit rows (the repeat writes none)');
select is((select after::text from public.audit_event where action = 'app_user.push_subscribed' and created_by = 'c7000000-0000-4000-8000-000000000001'),
  '{"host": "fcm.googleapis.com"}', 'the audit row carries the host only');
select is((select user_agent from public.push_subscription where endpoint = 'https://fcm.googleapis.com/fcm/send/fake-owner-a'), 'Safari iPhone (demo)', 'and the user agent');
select is(pg_temp.as_user('c6000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'chef',
            format('select public.push_subscribe(%L)::text', pg_temp.sub('https://fcm.googleapis.com/fcm/send/fake-chef'))),
  '42501 permission denied: push notifications need owner or admin', 'the chef gets 42501');
select is(pg_temp.as_user('c6000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', 'waiter', $$ select public.push_subscribe('"x"')::text $$),
  '42501 permission denied: push notifications need owner or admin', 'the waiter too, before the body is read');
select is(has_function_privilege('anon', 'public.push_subscribe(jsonb)', 'execute'), false, 'anon cannot run it');
select is(pg_temp.owner_a(format('select public.push_subscribe(%L)::text', pg_temp.sub('https://fcm.googleapis.com/fcm/send/x1') || '{"extra": 1}')),
  '22023 invalid_request', 'an extra key');
select is(pg_temp.owner_a(format('select public.push_subscribe(%L)::text', pg_temp.sub('https://evil.example/fcm/send/x1'))), '22023 endpoint_invalid', 'an endpoint off the list');
select is(pg_temp.owner_a(format('select public.push_subscribe(%L)::text',
            jsonb_set(pg_temp.sub('https://fcm.googleapis.com/fcm/send/x1'), '{keys,p256dh}', '"AAAA"'))), '22023 keys_invalid', 'a short p256dh');
select is(pg_temp.owner_a(format('select public.push_subscribe(%L)::text',
            jsonb_set(pg_temp.sub('https://fcm.googleapis.com/fcm/send/x1'), '{keys,auth}', to_jsonb(repeat('A', 21) || '+')))), '22023 keys_invalid', 'an auth that is not base64url');
select is(pg_temp.owner_a('select count(*)::text from public.push_subscription'), '1', 'the owner reads one subscription, their own');
select is(pg_temp.admin_a('select string_agg(endpoint, '','') from public.push_subscription'), 'https://web.push.apple.com/QFakeAdminA', 'the admin reads only theirs');
insert into public.push_subscription (tenant_id, app_user_id, endpoint, p256dh, auth) values
  ('22222222-2222-4222-8222-222222222222', 'c7000000-0000-4000-8000-000000000005', 'https://updates.push.services.mozilla.com/wpush/v2/fake-b', 'B' || repeat('A', 86), repeat('A', 22));
select is(pg_temp.as_user('c6000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'owner', 'select count(*)::text from public.push_subscription'), '0',
  'tenant B''s subscription is not visible from A''s owner');
select is(pg_temp.owner_a($$ select public.push_unsubscribe('https://web.push.apple.com/QFakeAdminA')::text $$), '{"removed": false}', 'the owner cannot remove the admin''s');
select is((select count(*)::int from public.push_subscription where tenant_id = '11111111-1111-4111-8111-111111111111'), 2, 'both still there');
-- A spare browser of the owner, removed again: the audit row of the removal.
do $$ begin perform pg_temp.owner_a(format('select public.push_subscribe(%L)::text', pg_temp.sub('https://fcm.googleapis.com/fcm/send/fake-owner-spare'))); end $$;
select is(pg_temp.owner_a($$ select public.push_unsubscribe('https://fcm.googleapis.com/fcm/send/fake-owner-spare')::text $$), '{"removed": true}', 'the owner removes their own');
select is((select count(*)::int from public.audit_event where action = 'app_user.push_unsubscribed'), 1, 'with an audit row');
select is(pg_temp.owner_a($q$ select count(*)::text from (select public.push_subscribe(jsonb_build_object('endpoint', 'https://fcm.googleapis.com/fcm/send/many-' || g,
            'keys', jsonb_build_object('p256dh', 'B' || repeat('A', 86), 'auth', repeat('A', 22)))) from generate_series(1, 9) g) x $q$), '9', 'up to ten browsers per person');
select is(pg_temp.owner_a(format('select public.push_subscribe(%L)::text', pg_temp.sub('https://fcm.googleapis.com/fcm/send/many-10'))),
  'P0001 too_many_subscriptions', 'the eleventh is refused');
select is(pg_temp.owner_a($q$ select count(*)::text from (select public.push_unsubscribe('https://fcm.googleapis.com/fcm/send/many-' || g) from generate_series(1, 9) g) x $q$), '9',
  'and removed again');

-- A browser that changes hands within the venue: it moves to the new person, with an audit row marked moved, and the previous holder no longer reads it.
do $$ begin perform pg_temp.owner_a(format('select public.push_subscribe(%L)::text', pg_temp.sub('https://fcm.googleapis.com/fcm/send/shared-browser'))); end $$;
select is(pg_temp.admin_a(format('select public.push_subscribe(%L)::jsonb ->> %L', pg_temp.sub('https://fcm.googleapis.com/fcm/send/shared-browser'), 'created')), 'false',
  'the admin subscribes the owner''s browser: not a new row');
select is((select app_user_id::text from public.push_subscription where endpoint = 'https://fcm.googleapis.com/fcm/send/shared-browser'), 'c7000000-0000-4000-8000-000000000002',
  'it now belongs to the admin');
select is((select count(*)::int from public.audit_event where action = 'app_user.push_subscribed' and after ->> 'moved' = 'true'), 1, 'one audit row marked moved');
select is(pg_temp.owner_a($$ select count(*)::text from public.push_subscription where endpoint = 'https://fcm.googleapis.com/fcm/send/shared-browser' $$), '0',
  'the owner no longer reads it');
do $$ begin perform pg_temp.admin_a($q$ select public.push_unsubscribe('https://fcm.googleapis.com/fcm/send/shared-browser')::text $q$); end $$;

-- 4. The trigger ----------------------------------------------------------------------------------------------------------------------------------------------------
-- A staff booking by the owner: the admin is notified, the owner is not.
insert into k values ('staff', pg_temp.owner_a(format('select public.create_staff_reservation(%L)::text', pg_temp.staff_body('20:00'))));
select is((select v::jsonb ->> 'status' from k where name = 'staff'), 'accepted', 'the owner books as staff');
select is((select kind || ' ' || business_date::text || ' ' || exclude_user::text from public.push_outbox),
  'reservation.new ' || (select v from k where name = 'tomorrow') || ' c7000000-0000-4000-8000-000000000001', 'one outbox row: a new booking, its date, the owner excluded');
select is((select string_agg(s.endpoint, ',') from public.push_delivery d join public.push_subscription s on s.id = d.subscription_id),
  'https://web.push.apple.com/QFakeAdminA', 'one delivery: to the admin only');
-- An online request (the public path: no app user): every owner and admin.
select is(pg_temp.out(format('select app.request_reservation_at(%L, %L::jsonb, %L, clock_timestamp())::jsonb ->> %L', '11111111-1111-4111-8111-111111111111',
            jsonb_build_object('date', (select v from k where name = 'tomorrow'), 'serviceKey', 'cena', 'time', '21:00', 'party', 2, 'name', 'Cliente Due Demo',
                               'phone', '+39 000 0000009', 'email', 'cliente.due@example.com', 'locale', 'it', 'privacyNoticeVersion', 'v1'), '203.0.113.5', 'status')), 'received',
  'an online request');
select is((select count(*)::int from public.push_outbox where kind = 'reservation.request' and exclude_user is null), 1, 'an outbox row for the request, nobody excluded');
select is((select string_agg(s.endpoint, ',' order by s.endpoint) from public.push_delivery d join public.push_outbox o on o.id = d.outbox_id
            join public.push_subscription s on s.id = d.subscription_id where o.kind = 'reservation.request'),
  'https://fcm.googleapis.com/fcm/send/fake-owner-a,https://web.push.apple.com/QFakeAdminA', 'delivered to the owner and the admin');
-- The connector: prepare leaves no outbox row (counted inside the prepare's own transaction, as PostgREST would commit it), commit notifies the admin only.
create function pg_temp.prepare_count(p_body jsonb) returns jsonb language plpgsql as $$
declare
  r jsonb;
  n integer;
begin
  begin
    r := public.connector_booking_prepare(p_body);
    set local role postgres;
    select count(*) into n from public.push_outbox;
    raise exception using message = (r || jsonb_build_object('outbox', n))::text, errcode = 'P0099';
  exception when sqlstate 'P0099' then
    return sqlerrm::jsonb;
  end;
end $$;
grant execute on function pg_temp.prepare_count(jsonb) to authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', 'c6000000-0000-4000-8000-000000000001', 'role', 'authenticated', 'aal', 'aal1', 'client_id', 'client-claude',
  'connector', true, 'session_id', 'ca000000-0000-4000-8000-000000000001')::text, true);
set local role authenticated;
insert into k values ('prep', pg_temp.prepare_count(pg_temp.staff_body('21:30'))::text);
reset role;
select is((select (v::jsonb ->> 'ok') || ' ' || (v::jsonb ->> 'outbox') from k where name = 'prep'), 'true 2',
  'Claude prepares a booking: the outbox still holds the two earlier rows, none from the prepare');
set local role authenticated;
insert into k values ('commit', public.connector_booking_commit((select v::jsonb #>> '{data,confirmation}' from k where name = 'prep'))::text);
reset role;
select set_config('request.jwt.claims', '{}', true);
select is((select v::jsonb ->> 'ok' from k where name = 'commit'), 'true', 'Claude books');
select is((select o.kind || ' ' || o.exclude_user::text || ' ' || string_agg(s.endpoint, ',')
             from (select * from public.push_outbox order by created_at desc limit 1) o
             join public.push_delivery d on d.outbox_id = o.id join public.push_subscription s on s.id = d.subscription_id group by o.kind, o.exclude_user),
  'reservation.new c7000000-0000-4000-8000-000000000001 https://web.push.apple.com/QFakeAdminA', 'the Claude booking notifies the admin, not the member of the grant');
select is((select count(*)::int from public.push_outbox), 3, 'three outbox rows in all');
-- Tenant B: its only subscriber books, nobody else to tell: no row.
select is(pg_temp.as_user('c6000000-0000-4000-8000-000000000005', '22222222-2222-4222-8222-222222222222', 'owner',
            format('select public.create_staff_reservation(%L)::jsonb ->> %L', pg_temp.staff_body('20:00'), 'status')), 'accepted', 'B''s owner books');
select is((select count(*)::int from public.push_outbox where tenant_id = '22222222-2222-4222-8222-222222222222'), 0, 'and B gets no outbox row (the creator is the only subscriber)');

-- 5. Claim and finish -----------------------------------------------------------------------------------------------------------------------------------------------
insert into k values ('t0', (clock_timestamp() + interval '1 second')::text);
create function pg_temp.t(p_secs integer) returns timestamptz language sql as $$ select (select v::timestamptz from k where name = 't0') + make_interval(secs => p_secs) $$;
create function pg_temp.st(p_endpoint text, p_kind text) returns text language sql as $$
  select d.status || ':' || d.attempts || ':' || coalesce(d.error_code, '-') from public.push_delivery d join public.push_outbox o on o.id = d.outbox_id
    join public.push_subscription s on s.id = d.subscription_id where s.endpoint = p_endpoint and o.kind = p_kind
$$;
select is(app.push_due(pg_temp.t(0)), true, 'deliveries are due');
insert into k values ('claim', app.push_claim_at(50, pg_temp.t(0))::text);
select is((select jsonb_array_length(v::jsonb) from k where name = 'claim'), 4, 'the claim takes the four deliveries');
select is((select string_agg(distinct x, ',') from k, jsonb_array_elements(v::jsonb) e, jsonb_object_keys(e) x where name = 'claim'),
  'auth,endpoint,id,p256dh,payload,topic', 'each with the endpoint, its keys, a topic and the payload');
select is((select string_agg(distinct x, ',') from k, jsonb_array_elements(v::jsonb) e, jsonb_object_keys(e -> 'payload') x where name = 'claim'),
  'type,url,v,venue', 'the payload holds the type, the venue and the link only');
select is((select string_agg(distinct (e -> 'payload')::text, ' | ') from k, jsonb_array_elements(v::jsonb) e where name = 'claim' and e #>> '{payload,type}' = 'reservation.request'),
  jsonb_build_object('v', 1, 'type', 'reservation.request', 'venue', 'Osteria Demo A', 'url', '/prenotazioni?data=' || (select v from k where name = 'tomorrow'))::text,
  'a request: venue name and the day''s link');
select is((select bool_and(e ->> 'topic' ~ '^[0-9a-f]{32}$') from k, jsonb_array_elements(v::jsonb) e where name = 'claim'), true, 'the topic is 32 hex characters');
select is((select string_agg(distinct status || ':' || attempts, ',') from public.push_delivery), 'sending:1', 'all four are sending, attempt 1');
select is(app.push_claim_at(50, pg_temp.t(60))::text, '[]', 'under their lease, nothing more to claim');
create function pg_temp.fin(p_endpoint text, p_kind text, p_outcome text, p_err text, p_secs integer) returns text language sql as $$
  select pg_temp.out(format('select app.push_finish_at(%L, %L, %L, %L)::text',
    (select d.id from public.push_delivery d join public.push_outbox o on o.id = d.outbox_id join public.push_subscription s on s.id = d.subscription_id
      where s.endpoint = p_endpoint and o.kind = p_kind order by o.created_at limit 1), p_outcome, p_err, pg_temp.t(p_secs)))
$$;
select is(pg_temp.fin('https://fcm.googleapis.com/fcm/send/fake-owner-a', 'reservation.request', 'sent', null, 5), '{"status": "sent", "changed": true}', 'sent');
select is((select last_ok_at from public.push_subscription where endpoint = 'https://fcm.googleapis.com/fcm/send/fake-owner-a'), pg_temp.t(5), 'the subscription records the success');
select is(pg_temp.fin('https://fcm.googleapis.com/fcm/send/fake-owner-a', 'reservation.request', 'sent', null, 6), '{"status": "sent", "changed": false}',
  'a second finish changes nothing');
select is(pg_temp.fin('https://web.push.apple.com/QFakeAdminA', 'reservation.request', 'retry', 'http_503', 5), '{"status": "failed", "changed": true}', 'a retry');
select is(pg_temp.st('https://web.push.apple.com/QFakeAdminA', 'reservation.request'), 'failed:1:http_503', 'failed, attempt 1, the code kept');
select is((select fail_count from public.push_subscription where endpoint = 'https://web.push.apple.com/QFakeAdminA'), 1, 'the subscription counts the failure');
select is(pg_temp.fin('https://web.push.apple.com/QFakeAdminA', 'reservation.new', 'retry', 'Not a Code!', 5), '{"status": "failed", "changed": true}', 'a retry with a bad code');
select is((select string_agg(d.error_code, ',') from public.push_delivery d join public.push_outbox o on o.id = d.outbox_id where o.kind = 'reservation.new' and d.status = 'failed'),
  'error', 'stored as error');
select is(pg_temp.fin('https://web.push.apple.com/QFakeAdminA', 'reservation.new', 'bogus', null, 5), '22023 invalid_request', 'an unknown outcome');
select is(pg_temp.out(format('select app.push_finish_at(%L, %L, null, now())::text', 'c0000000-0000-4000-8000-0000000000ff', 'sent')), 'P0002 not_found', 'an unknown id');
-- The retry after 1 minute: not before.
select is((select count(*)::int from jsonb_array_elements(app.push_claim_at(50, pg_temp.t(64)))), 0, 'not before the minute');
select is((select count(*)::int from jsonb_array_elements(app.push_claim_at(50, pg_temp.t(66)))), 2, 'one minute later both failed deliveries are claimed again');
select is(pg_temp.st('https://web.push.apple.com/QFakeAdminA', 'reservation.request'), 'sending:2:http_503', 'attempt 2');
select is(pg_temp.fin('https://web.push.apple.com/QFakeAdminA', 'reservation.request', 'rejected', null, 70), '{"status": "failed", "changed": true}', 'rejected');
select is(pg_temp.st('https://web.push.apple.com/QFakeAdminA', 'reservation.request'), 'failed:2:rejected', 'failed for good');
select is((select count(*)::int from jsonb_array_elements(app.push_claim_at(50, pg_temp.t(100000)))
            where value #>> '{payload,type}' = 'reservation.request'), 0, 'a rejected delivery is never claimed again');
-- That claim also took the two new-booking deliveries again (the staff one's lease ran out at attempt 2, Claude's at attempt 1): put them at the cap.
select is((select count(*)::int from public.push_delivery where status = 'sending'), 2, 'the two new-booking deliveries are sending again');
update public.push_delivery set status = 'sending', attempts = 4, lease_until = pg_temp.t(100000) where status = 'sending';
select is((select count(*)::int from jsonb_array_elements(app.push_claim_at(50, pg_temp.t(200000)))), 0, 'a lease that runs out at attempt 4 is not claimed again');
select is((select string_agg(distinct status || ':' || error_code, ',') from public.push_delivery where attempts = 4), 'failed:lease_expired', 'it is failed (lease_expired)');
select is(app.push_due(pg_temp.t(300000)), false, 'nothing is due any more');
-- gone: the subscription is deleted with its deliveries.
insert into public.push_outbox (tenant_id, id, kind, business_date) values
  ('11111111-1111-4111-8111-111111111111', 'ca000000-0000-4000-8000-0000000000aa', 'reservation.new', '1998-11-20');
insert into public.push_delivery (tenant_id, outbox_id, subscription_id, next_attempt_at)
  select tenant_id, 'ca000000-0000-4000-8000-0000000000aa', id, pg_temp.t(0) from public.push_subscription where endpoint = 'https://web.push.apple.com/QFakeAdminA';
select is((select count(*)::int from jsonb_array_elements(app.push_claim_at(50, pg_temp.t(10)))), 1, 'a new delivery to the admin');
select is(pg_temp.out(format('select app.push_finish_at(%L, %L, null, %L)::text',
            (select id from public.push_delivery where outbox_id = 'ca000000-0000-4000-8000-0000000000aa'), 'gone', pg_temp.t(11))), '{"status": "gone", "changed": true}', 'gone');
select is((select count(*)::int from public.push_subscription where endpoint = 'https://web.push.apple.com/QFakeAdminA'), 0, 'the subscription is deleted');
select is((select count(*)::int from public.push_delivery d where d.subscription_id not in (select id from public.push_subscription)), 0, 'with its deliveries');
-- A person no longer owner or admin: skipped at the claim.
update public.app_user set is_active = false, deactivated_at = now() where id = 'c7000000-0000-4000-8000-000000000001';
insert into public.push_outbox (tenant_id, id, kind, business_date) values
  ('11111111-1111-4111-8111-111111111111', 'ca000000-0000-4000-8000-0000000000bb', 'reservation.new', '1998-11-20');
insert into public.push_delivery (tenant_id, outbox_id, subscription_id, next_attempt_at)
  select tenant_id, 'ca000000-0000-4000-8000-0000000000bb', id, pg_temp.t(0) from public.push_subscription where endpoint = 'https://fcm.googleapis.com/fcm/send/fake-owner-a';
select is(app.push_claim_at(50, pg_temp.t(20))::text, '[]', 'a deactivated owner''s delivery is not handed out');
select is((select status || ':' || error_code from public.push_delivery where outbox_id = 'ca000000-0000-4000-8000-0000000000bb'), 'skipped:not_allowed', 'it is skipped');
-- Retention: an event older than 7 days is deleted at the next claim, with its deliveries.
select is((select count(*)::int from jsonb_array_elements(app.push_claim_at(50, clock_timestamp() + interval '8 days'))), 0, 'a claim 8 days later');
select is((select count(*)::int from public.push_outbox where created_at < clock_timestamp()), 0, 'has deleted every older outbox row');
select is((select count(*)::int from public.push_delivery), 0, 'and their deliveries');
select is(pg_temp.out('select app.push_claim_at(0, now())::text'), '22023 invalid_request', 'a limit of 0');
select is(has_function_privilege('authenticated', 'public.push_claim(integer)', 'execute'), false, 'authenticated cannot claim');

select * from finish();
rollback;
