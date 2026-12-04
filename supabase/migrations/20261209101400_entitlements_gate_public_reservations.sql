-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §3 point 2, lead note L2): the public booking procedures, called by src/app/api/public/reservations/**,
-- check the reservations feature of the tenant read from the slug: app.require_feature_for(tenant, 'reservations', '<procedure>'). The routes make no
-- feature_check call and use no secret key; a disabled feature in enforce is P0001 feature_disabled, which the route's error mapping answers with the
-- generic «non disponibile» page. In observe the would-be refusal is logged and the booking proceeds.
-- Re-created from 20261128100000_reservation_public.sql (reservation_page, reservation_slots, request_reservation) and
-- 20261128100100_reservation_cancel.sql (reservation_cancel_view, cancel_reservation): the tenant is held in a variable and the check follows its
-- lookup; nothing else changes. Grants (anon) are kept by create or replace.
create or replace function public.reservation_page(p_slug text, p_gate_ts bigint, p_gate_mac text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_tenant uuid;
begin
  perform app.reservation_gate_ok('reservation_page', p_slug, p_gate_ts, p_gate_mac, v_now);
  v_tenant := app.reservation_public_tenant(p_slug, v_now);
  perform app.require_feature_for(v_tenant, 'reservations', 'reservation_page');
  return app.reservation_page_json(v_tenant, v_now);
end
$$;

create or replace function public.reservation_slots(p_slug text, p_gate_ts bigint, p_gate_mac text, p_date date, p_party integer) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_tenant uuid;
begin
  perform app.reservation_gate_ok('reservation_slots', p_slug, p_gate_ts, p_gate_mac, v_now);
  v_tenant := app.reservation_public_tenant(p_slug, v_now);
  perform app.require_feature_for(v_tenant, 'reservations', 'reservation_slots');
  if p_date is null then perform app.request_invalid('date'); end if;
  if p_party is null or p_party not between 1 and 99 then perform app.request_invalid('party'); end if;
  return app.reservation_slots_json(v_tenant, p_date, p_party, v_now);
end
$$;

create or replace function public.request_reservation(p_slug text, p_gate_ts bigint, p_gate_mac text, p_body jsonb, p_ip text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_tenant uuid;
begin
  perform app.reservation_gate_ok('request_reservation', p_slug, p_gate_ts, p_gate_mac, v_now);
  -- The per-IP daily limit counts the salted hash of p_ip: a null or blank one would skip it without a word, so it is refused.
  if nullif(btrim(p_ip), '') is null then
    perform app.request_invalid('ip');
  end if;
  v_tenant := app.reservation_public_tenant(p_slug, v_now);
  perform app.require_feature_for(v_tenant, 'reservations', 'request_reservation');
  return app.request_reservation_at(v_tenant, p_body, p_ip, v_now);
end
$$;

create or replace function public.reservation_cancel_view(p_slug text, p_gate_ts bigint, p_gate_mac text, p_reservation uuid, p_exp bigint) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_tenant uuid;
begin
  perform app.reservation_gate_ok('reservation_cancel_view', p_slug, p_gate_ts, p_gate_mac, v_now);
  v_tenant := app.reservation_slug_tenant(p_slug);
  perform app.require_feature_for(v_tenant, 'reservations', 'reservation_cancel_view');
  return app.reservation_cancel_view_at(v_tenant, p_reservation, p_exp, v_now);
end
$$;

create or replace function public.cancel_reservation(p_slug text, p_gate_ts bigint, p_gate_mac text, p_reservation uuid, p_exp bigint) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_tenant uuid;
begin
  perform app.reservation_gate_ok('cancel_reservation', p_slug, p_gate_ts, p_gate_mac, v_now);
  v_tenant := app.reservation_slug_tenant(p_slug);
  perform app.require_feature_for(v_tenant, 'reservations', 'cancel_reservation');
  return app.cancel_reservation_at(v_tenant, p_reservation, p_exp, v_now);
end
$$;
