-- SP5 PR 3, the lead's decisions on plan §11 (docs/plans/2026-12-03-sp5-entitlements.md):
--   (a) public.connector_booking_prepare and public.connector_booking_commit, from 20261208102000_connector_booking.sql: a booking made through the connector
--       is a reservation, so it also needs the reservations module. One line each, marked SP5, after the existing grant checks (prepare's before its
--       read-only dry run, so an observation can be written). In enforce the call raises feature_disabled, which the MCP route answers as `forbidden`.
--   (b) app.extraction_due(), from 20261022120200_cron_extract.sql: a tenant whose invoices.extraction is off in enforce does not wake the extraction cron
--       (extraction_claim already leaves its invoices waiting, 20261209101500). One line, marked SP5; the OR is now in brackets.
-- The rest of each body is unchanged.

create or replace function public.connector_booking_prepare(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_begin jsonb;
  g record;
  v_body jsonb;
  v_state text;
  v_message text;
  v_expires timestamptz;
  v_payload text;
  v_service_name text;
begin
  v_begin := public.connector_call_begin('crea_prenotazione');
  if not coalesce((v_begin ->> 'ok')::boolean, false) then
    return v_begin;
  end if;
  select * into g from app.connector_grant_live() l where l.grant_id = (v_begin ->> 'grantId')::uuid;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'connector_not_granted');
  end if;
  perform app.require_feature_for(g.tenant_id, 'reservations', 'connector_booking_prepare'); -- SP5
  perform set_config('transaction_read_only', 'on', true);
  begin
    v_body := app.connector_booking_body(p_body);
    -- The dry run: every check of the staff procedure runs; its first write is refused by the read-only transaction (25006), which means "would create".
    perform app.create_staff_reservation_at(g.tenant_id, g.app_user_id, g.role::text, v_body, clock_timestamp(), 'claude');
    v_state := 'XX000';
    v_message := 'dry_run_wrote';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_message = message_text;
  end;
  if v_state <> '25006' then
    return jsonb_build_object('ok', false, 'code', app.connector_booking_code(v_state, v_message));
  end if;
  v_expires := date_trunc('second', clock_timestamp()) + interval '10 minutes';
  v_payload := jsonb_build_object('b', v_body, 'e', v_expires, 'n', gen_random_uuid())::text;
  select e ->> 'name' into v_service_name
    from jsonb_array_elements(app.service_periods_at(g.tenant_id, clock_timestamp())) e where e ->> 'key' = v_body ->> 'serviceKey';
  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'preview', jsonb_build_object('date', v_body ->> 'date', 'time', v_body ->> 'time', 'serviceKey', v_body ->> 'serviceKey',
                                  'serviceName', v_service_name, 'party', app.reservation_int(v_body -> 'party', 1, 99), 'name', btrim(v_body ->> 'name')),
    'slotFree', true,
    'expiresAt', v_expires,
    'confirmation', rtrim(translate(encode(convert_to(v_payload, 'UTF8'), 'base64'), E'+/\n', '-_'), '=') || '.' || app.connector_booking_mac(g.grant_id, v_payload)));
end
$$;
revoke all on function public.connector_booking_prepare(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.connector_booking_prepare(jsonb) to authenticated;

create or replace function public.connector_booking_commit(p_token text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_begin jsonb;
  g record;
  v_part text;
  v_payload text;
  v_claim jsonb;
  v_body jsonb;
  v_n integer;
  v_created jsonb;
  v_state text;
  v_message text;
begin
  v_begin := public.connector_call_begin('crea_prenotazione');
  if not coalesce((v_begin ->> 'ok')::boolean, false) then
    return v_begin;
  end if;
  select * into g from app.connector_grant_live() l where l.grant_id = (v_begin ->> 'grantId')::uuid;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'connector_not_granted');
  end if;
  perform app.require_feature_for(g.tenant_id, 'reservations', 'connector_booking_commit'); -- SP5

  -- The token: the payload as signed, the MAC of THIS grant, the expiry. Any failure is the same code (no oracle).
  begin
    if p_token is null or length(p_token) > 4096 or p_token !~ '^[A-Za-z0-9_-]+\.[0-9a-f]{64}$' then
      raise exception 'bad' using errcode = 'P0097';
    end if;
    v_part := split_part(p_token, '.', 1);
    v_part := translate(v_part, '-_', '+/') || repeat('=', (4 - length(v_part) % 4) % 4);
    v_payload := convert_from(decode(v_part, 'base64'), 'UTF8');
    -- Digests of both sides are compared, so the comparison time says nothing about how many leading characters of the MAC were right.
    if extensions.digest(app.connector_booking_mac(g.grant_id, v_payload), 'sha256') <> extensions.digest(split_part(p_token, '.', 2), 'sha256') then
      raise exception 'bad' using errcode = 'P0097';
    end if;
    v_claim := v_payload::jsonb;
    if (v_claim ->> 'e')::timestamptz <= clock_timestamp() then
      raise exception 'bad' using errcode = 'P0097';
    end if;
    v_body := app.connector_booking_body(v_claim -> 'b');
  exception when others then
    return jsonb_build_object('ok', false, 'code', 'confirmation_invalid');
  end;

  -- The write limit: 30 Claude bookings an hour per venue, under a lock per venue (plan §13.2).
  perform pg_advisory_xact_lock(hashtextextended('connector-booking:' || g.tenant_id::text, 0));
  if (select count(*) from public.reservation r
       where r.tenant_id = g.tenant_id and r.source = 'claude' and r.created_at > clock_timestamp() - interval '1 hour') >= 30 then
    return jsonb_build_object('ok', false, 'code', 'rate_limited');
  end if;

  delete from app.connector_booking_nonce x where x.nonce in (
    select x2.nonce from app.connector_booking_nonce x2 where x2.created_at < clock_timestamp() - interval '1 day' limit 100 for update skip locked);

  -- One block: the nonce, the booking and the audit row commit together, or none does (a refused slot leaves the token unused).
  begin
    insert into app.connector_booking_nonce (nonce, tenant_id, grant_id) values ((v_claim ->> 'n')::uuid, g.tenant_id, g.grant_id) on conflict do nothing;
    get diagnostics v_n = row_count;
    if v_n = 0 then
      raise exception 'used' using errcode = 'P0098';
    end if;
    v_created := app.create_staff_reservation_at(g.tenant_id, g.app_user_id, g.role::text, v_body, clock_timestamp(), 'claude');
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
      values (g.tenant_id, 'reservation', (v_created ->> 'id')::uuid, 'reservation.created_by_connector',
              jsonb_build_object('party', app.reservation_int(v_body -> 'party', 1, 99), 'date', v_body ->> 'date', 'service', v_body ->> 'serviceKey'),
              g.app_user_id);
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_message = message_text;
  end;
  if v_state = 'P0098' then
    return jsonb_build_object('ok', false, 'code', 'confirmation_invalid');
  elsif v_state is not null then
    return jsonb_build_object('ok', false, 'code', app.connector_booking_code(v_state, v_message));
  end if;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'id', v_created ->> 'id', 'date', v_body ->> 'date', 'time', v_body ->> 'time',
    'party', app.reservation_int(v_body -> 'party', 1, 99), 'name', btrim(v_body ->> 'name')));
end
$$;
revoke all on function public.connector_booking_commit(text) from public, anon, authenticated, service_role;
grant execute on function public.connector_booking_commit(text) to authenticated;

create or replace function app.extraction_due(p_lease_seconds int default 180) returns boolean
  language sql stable
  set search_path = ''
as $$
  select exists (
    select 1
      from public.invoice i
     where ((i.status = 'received' and (i.next_attempt_at is null or i.next_attempt_at <= now()))
        or (i.status = 'extracting'
            and i.extraction_started_at < now() - make_interval(secs => p_lease_seconds)))
       and not app.feature_skipped(i.tenant_id, 'invoices.extraction') -- SP5
  )
$$;
revoke all on function app.extraction_due(int) from public, anon, authenticated, service_role;
