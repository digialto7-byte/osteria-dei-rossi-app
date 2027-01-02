-- Web push when a guest cancels (ADR-051, amended 2027-01-01; migration 20270101100000_push_guest_cancellation.sql):
--   1. pins: the two new kinds in the outbox check, the trigger function's attributes, the single writer of cancelled_by_customer;
--   2. the public cancel (anon, gate, real clock) of a confirmed booking and of a still-pending request: one outbox row each, its kind, its date, every
--      active owner and admin with a subscription, nobody else, nobody excluded; the answer to the guest is unchanged; a second click adds nothing;
--   3. silence: decline of a request, decline of a confirmed booking, no-show, arrived, the retention job (expired, contact_purged), a refused cancel,
--      a tenant without a subscription;
--   4. tenant isolation, the payload at the claim (type, venue, link only), the topic per kind and day, the SP5 skip in enforce. Fake data only.
begin;
-- A scheduled pg_cron job on the local stack can commit an app.job_run row mid-test; this lock makes it wait for the rollback (tests/guards/pgtap-job-run-lock.test.ts).
lock table app.job_run in share row exclusive mode;
delete from app.job_run;
create extension if not exists pgtap with schema extensions;
select plan(39);

create function pg_temp.err(stmt text) returns text language plpgsql as $$
declare
  v_out text;
begin
  execute stmt into v_out;
  return coalesce(v_out, 'ok');
exception when others then
  return sqlstate || ' ' || sqlerrm;
end
$$;
create function pg_temp.anon(stmt text) returns text language plpgsql as $$
declare
  v_out text;
begin
  set local role anon;
  execute stmt into v_out;
  reset role;
  return v_out;
exception when others then
  reset role;
  return sqlstate || ' ' || sqlerrm;
end
$$;
create function pg_temp.rid(p_n integer) returns uuid language sql as $$ select ('c0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid $$;
-- The public cancel as the route makes it: anon, a valid gate, the real clock, the token's exp one hour before the start.
create function pg_temp.guest_cancel(p_slug text, p_n integer) returns text language plpgsql as $$
declare
  v_ts bigint := extract(epoch from clock_timestamp())::bigint;
  v_mac text := encode(extensions.hmac('resv-gate|v1|cancel_reservation|' || p_slug || '|' || v_ts::text, 'test-gate-key-0123456789-abcdefghij', 'sha256'), 'hex');
  v_exp bigint := (select extract(epoch from r.starts_at - interval '1 hour')::bigint from public.reservation r where r.id = pg_temp.rid(p_n));
begin
  return pg_temp.anon(format('select public.cancel_reservation(%L, %s, %L, %L, %s)::text', p_slug, v_ts, v_mac, pg_temp.rid(p_n), v_exp));
end
$$;

insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-000000000001', 'owner-a@example.test'),
  ('a0000000-0000-4000-8000-000000000002', 'admin-a@example.test'),
  ('a0000000-0000-4000-8000-000000000003', 'chef-a@example.test'),
  ('a0000000-0000-4000-8000-000000000004', 'former-admin-a@example.test'),
  ('b0000000-0000-4000-8000-000000000001', 'owner-b@example.test'),
  ('d0000000-0000-4000-8000-000000000001', 'owner-c@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT11111111115'),
  ('33333333-3333-4333-8333-333333333333', 'Osteria Demo C', 'IT00000000001');
insert into public.app_user (id, tenant_id, auth_id, role, display_name, is_active, deactivated_at) values
  ('a1000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-000000000001', 'owner', 'Titolare A', true, null),
  ('a1000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-000000000002', 'admin', 'Amministratore A', true, null),
  ('a1000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-000000000003', 'chef', 'Cuoco A', true, null),
  ('a1000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-000000000004', 'admin', 'Ex amministratore A', false, now()),
  ('b1000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'b0000000-0000-4000-8000-000000000001', 'owner', 'Titolare B', true, null),
  ('d1000000-0000-4000-8000-000000000001', '33333333-3333-4333-8333-333333333333', 'd0000000-0000-4000-8000-000000000001', 'owner', 'Titolare C', true, null);
-- C's owner has no subscription. The chef's and the former admin's rows are written directly: push_subscribe would refuse them.
insert into public.push_subscription (tenant_id, app_user_id, endpoint, p256dh, auth)
  select t::uuid, u::uuid, 'https://updates.push.services.mozilla.com/wpush/v2/' || e, 'B' || repeat('A', 86), repeat('A', 22) from (values
    ('11111111-1111-4111-8111-111111111111', 'a1000000-0000-4000-8000-000000000001', 'fake-owner-a'),
    ('11111111-1111-4111-8111-111111111111', 'a1000000-0000-4000-8000-000000000002', 'fake-admin-a'),
    ('11111111-1111-4111-8111-111111111111', 'a1000000-0000-4000-8000-000000000003', 'fake-chef-a'),
    ('11111111-1111-4111-8111-111111111111', 'a1000000-0000-4000-8000-000000000004', 'fake-former-a'),
    ('22222222-2222-4222-8222-222222222222', 'b1000000-0000-4000-8000-000000000001', 'fake-owner-b')) x (t, u, e);
insert into public.reservation_settings (tenant_id, public_slug, privacy_controller_name, privacy_contact_email, enabled) values
  ('11111111-1111-4111-8111-111111111111', 'osteria-demo-a', 'Osteria Demo S.r.l. (demo)', 'privacy@example.com', true),
  ('22222222-2222-4222-8222-222222222222', 'osteria-demo-b', 'Osteria Demo B S.r.l. (demo)', 'privacy-b@example.com', true),
  ('33333333-3333-4333-8333-333333333333', 'osteria-demo-c', 'Osteria Demo C S.r.l. (demo)', 'privacy-c@example.com', true);
delete from vault.secrets where name in ('reservation_gate_key', 'reservation_gate_key_next', 'reservation_hash_salt');
select vault.create_secret('test-gate-key-0123456789-abcdefghij', 'reservation_gate_key');

-- Bookings a week from now at 20:00 Rome. 'online': requested, then accepted by the owner when confirmed; 'staff': created_by_staff. Same events as the procedures write.
create temp table k (name text primary key, v text);
grant select on k to anon;
insert into k values ('day', ((clock_timestamp() at time zone 'Europe/Rome')::date + 7)::text);
create function pg_temp.mk(p_n integer, p_tenant uuid, p_confirmed boolean, p_source text default 'online', p_user uuid default 'a1000000-0000-4000-8000-000000000001') returns void
  language plpgsql as $$
declare
  v_start timestamptz := (((select v from k where name = 'day') || ' 20:00')::timestamp) at time zone 'Europe/Rome';
begin
  insert into public.reservation (tenant_id, id, status, business_date, service_key, starts_at, ends_at, party, source, privacy_notice_version, privacy_ack_at)
    values (p_tenant, pg_temp.rid(p_n), 'pending', (select v from k where name = 'day')::date, 'cena', v_start, v_start + interval '2 hours', 4, p_source,
            case when p_source = 'online' then 'v1' end, case when p_source = 'online' then clock_timestamp() end);
  insert into public.reservation_contact (tenant_id, reservation_id, name, phone, email, locale)
    values (p_tenant, pg_temp.rid(p_n), 'Cliente Demo', '390000000001', 'cliente.demo@example.com', 'it');
  if p_source = 'staff' then
    perform app.reservation_event(p_tenant, pg_temp.rid(p_n), 'created_by_staff', '{}', p_user, clock_timestamp());
  else
    perform app.reservation_event(p_tenant, pg_temp.rid(p_n), 'requested', '{}', null, clock_timestamp());
  end if;
  if p_confirmed then
    update public.reservation set status = 'accepted' where tenant_id = p_tenant and id = pg_temp.rid(p_n);
    if p_source = 'online' then
      perform app.reservation_event(p_tenant, pg_temp.rid(p_n), 'accepted', '{}', p_user, clock_timestamp());
    end if;
  end if;
end
$$;
create function pg_temp.fresh() returns void language sql as $$ delete from public.push_outbox $$;
-- What is queued now: 'kind date excluded: endpoints'.
create function pg_temp.queued() returns text language sql as $$
  select coalesce(string_agg(x, ' | ' order by x), '-') from (
    select o.kind || ' ' || o.business_date || ' ' || coalesce(o.exclude_user::text, 'nobody') || ': '
           || coalesce((select string_agg(substring(s.endpoint from 'fake-.*$'), ',' order by s.endpoint) from public.push_delivery d
                          join public.push_subscription s on s.id = d.subscription_id where d.outbox_id = o.id), '-') x
      from public.push_outbox o) q
$$;

-- 1. Pins ---------------------------------------------------------------------------------------------------------------------------------------------------------
select is((select string_agg(m[1], ' ' order by m[1]) from pg_constraint c, regexp_matches(pg_get_constraintdef(c.oid), '''([a-z_.]+)''', 'g') m
            where c.conrelid = 'public.push_outbox'::regclass and c.conname = 'push_outbox_kind_check'),
  'reservation.cancelled reservation.new reservation.request reservation.request_cancelled', 'the outbox takes the two old kinds and the two new ones');
select is((select p.prosecdef and p.proconfig = array['search_path=""'] from pg_proc p where p.oid = 'app.push_enqueue_reservation()'::regprocedure), true,
  'the trigger function is still SECURITY DEFINER with an empty search_path');
select is((select count(*)::int from unnest(array['anon', 'authenticated', 'service_role']) r where has_function_privilege(r, 'app.push_enqueue_reservation()', 'execute')), 0,
  'and no API role runs it');
select is((select count(*)::int from pg_trigger where tgrelid = 'public.reservation_event'::regclass and tgfoid = 'app.push_enqueue_reservation()'::regprocedure), 1, 'one trigger, not two');
select is((select string_agg(n.nspname || '.' || p.proname, ', ' order by n.nspname, p.proname) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname in ('app', 'public') and p.prosrc like '%''cancelled\_by\_customer''%'),
  'app.cancel_reservation_at, app.push_enqueue_reservation', 'only the public cancel writes cancelled_by_customer, and only the push trigger reads it (by name)');

-- 2. The guest cancels --------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.mk(1, '11111111-1111-4111-8111-111111111111', true);
select pg_temp.fresh();
select is(pg_temp.guest_cancel('osteria-demo-a', 1), '{"status": "cancelled", "already": false}', 'the guest cancels a confirmed booking: the answer is as before');
select is(pg_temp.queued(), 'reservation.cancelled ' || (select v from k where name = 'day') || ' nobody: fake-admin-a,fake-owner-a',
  'one event for the booking''s date, to the owner and the admin; not to the chef nor the former admin');
select is(pg_temp.guest_cancel('osteria-demo-a', 1), '{"status": "cancelled", "already": true}', 'a second click answers already');
select is((select count(*)::int from public.push_outbox), 1, 'and queues nothing more');

select pg_temp.mk(2, '11111111-1111-4111-8111-111111111111', false);
select pg_temp.fresh();
select is(pg_temp.guest_cancel('osteria-demo-a', 2), '{"status": "cancelled", "already": false}', 'the guest cancels a request nobody has answered yet');
select is(pg_temp.queued(), 'reservation.request_cancelled ' || (select v from k where name = 'day') || ' nobody: fake-admin-a,fake-owner-a', 'its own kind, the same people');

select pg_temp.mk(3, '11111111-1111-4111-8111-111111111111', true, 'staff');
select pg_temp.fresh();
select is(pg_temp.guest_cancel('osteria-demo-a', 3), '{"status": "cancelled", "already": false}', 'a booking the owner wrote down, cancelled by its guest');
select is(pg_temp.queued(), 'reservation.cancelled ' || (select v from k where name = 'day') || ' nobody: fake-admin-a,fake-owner-a',
  'is a confirmed booking, and the owner who wrote it down is told too');

-- 3. Silence ------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.mk(10, '11111111-1111-4111-8111-111111111111', false);
select pg_temp.mk(11, '11111111-1111-4111-8111-111111111111', true);
select pg_temp.mk(12, '11111111-1111-4111-8111-111111111111', true);
select pg_temp.mk(13, '11111111-1111-4111-8111-111111111111', true);
select pg_temp.mk(14, '11111111-1111-4111-8111-111111111111', false);
select pg_temp.mk(15, '11111111-1111-4111-8111-111111111111', true);
select pg_temp.fresh();
create function pg_temp.staff(p_fn text, p_n integer, p_body text, p_after interval) returns text language sql as $$
  select pg_temp.err(format('select app.%I(%L, %L, %L, %L, %L::jsonb, %L)::jsonb ->> %L', p_fn, '11111111-1111-4111-8111-111111111111', 'a1000000-0000-4000-8000-000000000001', 'owner',
    pg_temp.rid(p_n), p_body, (select r.starts_at + p_after from public.reservation r where r.id = pg_temp.rid(p_n)), 'status'))
$$;
select is(pg_temp.staff('decline_reservation_at', 10, '{"reason": "full"}', '-1 day'), 'declined', 'the venue declines a request');
select is(pg_temp.queued(), '-', 'no push');
select is(pg_temp.staff('decline_reservation_at', 11, '{"reason": "closed"}', '-1 day'), 'declined', 'the venue cancels a confirmed booking (a decline)');
select is(pg_temp.queued(), '-', 'no push');
select is(pg_temp.staff('mark_reservation_at', 12, '{"mark": "no_show"}', '30 minutes'), 'no_show', 'a no-show');
select is(pg_temp.queued(), '-', 'no push');
select is(pg_temp.staff('mark_reservation_at', 13, '{"mark": "arrived"}', '0'), 'arrived', 'an arrival');
select is(pg_temp.queued(), '-', 'no push');
select is(pg_temp.staff('mark_reservation_at', 12, '{"mark": "cancelled_by_customer"}', '30 minutes'), '22023 invalid_request', 'staff cannot mark a booking as cancelled by the guest');
select is(pg_temp.queued(), '-', 'no push');
select is(pg_temp.guest_cancel('osteria-demo-a', 13), 'P0001 status_invalid', 'a guest who has arrived can no longer cancel');
select is(pg_temp.queued(), '-', 'no push');
select is(pg_temp.err(format('select app.cancel_reservation_at(%L, %L, %s, %L)::text', '11111111-1111-4111-8111-111111111111', pg_temp.rid(15),
            (select extract(epoch from starts_at)::bigint from public.reservation where id = pg_temp.rid(15)), (select starts_at + interval '1 day' from public.reservation where id = pg_temp.rid(15)))),
  'P0001 cancel_closed', 'a booking whose time has passed cannot be cancelled by the link');
select is(pg_temp.queued(), '-', 'so a past date never pushes');
select app.run_reservation_retention(clock_timestamp() + interval '400 days');
select is((select string_agg(distinct kind, ',' order by kind) from public.reservation_event where tenant_id = '11111111-1111-4111-8111-111111111111' and kind in ('expired', 'contact_purged')),
  'contact_purged,expired', 'the retention job expires the forgotten request and deletes old contacts');
select is(pg_temp.queued(), '-', 'no push');

-- 4. Tenants, payload, SP5 ----------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.mk(20, '33333333-3333-4333-8333-333333333333', true, 'online', 'd1000000-0000-4000-8000-000000000001');
select is(pg_temp.guest_cancel('osteria-demo-c', 20), '{"status": "cancelled", "already": false}', 'a guest of C cancels; nobody in C has a subscription');
select is(pg_temp.queued(), '-', 'no row at all, and nobody of A or B is told');
select pg_temp.mk(21, '22222222-2222-4222-8222-222222222222', true, 'online', 'b1000000-0000-4000-8000-000000000001');
select pg_temp.mk(4, '11111111-1111-4111-8111-111111111111', true);
select pg_temp.mk(5, '11111111-1111-4111-8111-111111111111', false);
select pg_temp.fresh();
select is(pg_temp.guest_cancel('osteria-demo-b', 21), '{"status": "cancelled", "already": false}', 'a guest of B cancels');
select is(pg_temp.queued(), 'reservation.cancelled ' || (select v from k where name = 'day') || ' nobody: fake-owner-b', 'only B''s owner is told');
-- B loses the reservations feature (enforce) before the cron runs; A has it.
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code) values ('22222222-2222-4222-8222-222222222222', 'reservations', false, 'test_off');
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('22222222-2222-4222-8222-222222222222', 'enforce');
select is(app.push_due(clock_timestamp() + interval '1 second'), false, 'B''s delivery does not wake the cron');
select is(pg_temp.guest_cancel('osteria-demo-a', 4) || pg_temp.guest_cancel('osteria-demo-a', 5), repeat('{"status": "cancelled", "already": false}', 2), 'two guests of A cancel');
select is(app.push_due(clock_timestamp() + interval '1 second'), true, 'A''s deliveries do');
insert into k values ('claim', app.push_claim_at(50, clock_timestamp() + interval '1 second')::text);
select is((select string_agg(distinct (e -> 'payload')::text, ' | ' order by (e -> 'payload')::text) from k, jsonb_array_elements(v::jsonb) e where name = 'claim'),
  (select string_agg(jsonb_build_object('v', 1, 'type', t, 'venue', 'Osteria Demo A', 'url', '/prenotazioni?data=' || (select v from k where name = 'day'))::text, ' | ' order by t)
     from unnest(array['reservation.cancelled', 'reservation.request_cancelled']) t),
  'the payloads hold the type, the venue and the day''s link only, and are A''s only');
select is((select count(*) || ' ' || count(distinct e ->> 'topic') from k, jsonb_array_elements(v::jsonb) e where name = 'claim'), '4 2', 'two people, two kinds: four deliveries, one topic per kind');
select is((select string_agg(distinct d.status, ',') from public.push_delivery d where d.tenant_id = '22222222-2222-4222-8222-222222222222'), 'queued', 'B''s delivery stays queued, never sent');

select * from finish();
rollback;
