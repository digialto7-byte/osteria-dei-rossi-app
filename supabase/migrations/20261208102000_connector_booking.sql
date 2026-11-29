-- MCP connector PR 3b (docs/plans/2026-11-29-mcp-connector.md §13; ADR-050 addenda 1–3; lead V5 2026-11-29): the booking tool crea_prenotazione in two steps,
-- and the venue list of the consent page.
--   public.reservation.source            gains 'claude' (plan §13.2). The privacy check stays `source <> 'online' or …`, so a Claude booking, like a staff one,
--                                        carries no online acknowledgement.
--   public.audit_event                   entity type 'reservation' and action 'reservation.created_by_connector' (lead OK 2026-11-29): after {party, date, service},
--                                        never a name, phone or note.
--   app.create_staff_reservation_at      a six-argument form with the source ('staff' or 'claude'); the five-argument form of 20261124100550 now calls it with
--                                        'staff', so the staff route and every caller behave exactly as before.
--   app.connector_booking_nonce          one row per committed confirmation (single use, plan §13.1). Not a ledger: rows older than one day are deleted by the
--                                        commit itself, at most 100 per call (as connector_read purges its context rows; no job changes).
--   Vault secret connector_booking_key   32 random bytes (hex), created here once; read only by app.connector_booking_mac. Never returned, logged or stored
--                                        elsewhere. Rotation is a runbook step (a token of the old key then fails as confirmation_invalid).
--   public.connector_booking_prepare(body)
--                                        step 1, read-only after the call log: connector_call_begin('crea_prenotazione'), the live grant, then
--                                        transaction_read_only, then the staff procedure itself as a dry run (its insert is refused with 25006 once every check
--                                        has passed, so the preview is what the staff procedure would create). Answers a preview and a confirmation token valid
--                                        10 minutes: base64url(payload) "." hex(HMAC-SHA256(key, grant id "|" payload)), payload {b: body, e: expiry, n: nonce}.
--   public.connector_booking_commit(token)
--                                        step 2, the one writable booking path: the call log, the live grant, the token (HMAC of THIS grant, expiry, nonce
--                                        unused), the write limit (30 Claude bookings an hour per venue, plan §13.2), then the staff procedure with source
--                                        'claude' and the grant's member as the actor, and the audit row, in one transaction. Answers {id, date, time, party,
--                                        name} only. Codes: confirmation_invalid, slot_unavailable, rate_limited, invalid_request, internal.
--   public.connector_eligible_tenants()  the consent page's venue chooser (plan §2.2): the caller's own active memberships at aal2, each with whether a
--                                        connector grant may be made there and why not (pin, role, disabled). Refused to connector tokens.
--   app.connector_write_paths()          gains POST /rpc/connector_booking_prepare (it writes the call-log row before it turns the transaction read-only).

alter table public.reservation drop constraint reservation_source_check;
alter table public.reservation
  add constraint reservation_source_check check (source in ('online', 'staff', 'claude'));

-- The audit checks: 'reservation' joins the entity types and 'reservation.created_by_connector' the actions of 20261208101400.
alter table public.audit_event
  drop constraint audit_event_entity_type_check,
  drop constraint audit_event_action_check;
alter table public.audit_event
  add constraint audit_event_entity_type_check
    check (entity_type in ('invoice', 'ingredient', 'recipe', 'tenant', 'payable', 'app_user',
                           'venue_device', 'device_enrolment', 'count_session', 'staff_meal_rule', 'supplier',
                           'menu_item', 'dining_table', 'table_session', 'sale_settings', 'reservation_settings',
                           'stock_opening', 'connector_grant', 'reservation')),
  add constraint audit_event_action_check
    check (action in ('invoice.approved', 'invoice.rejected', 'invoice.duplicate_cleared',
                      'ingredient.allergens_confirmed', 'recipe.deactivated', 'recipe.reactivated',
                      'tenant.settings_changed', 'payable.status_changed', 'payable.payment_reversed',
                      'app_user.created', 'app_user.updated', 'app_user.deactivated',
                      'app_user.reactivated', 'app_user.pin_set', 'device_enrolment.created',
                      'venue_device.enrolled', 'venue_device.revoked', 'venue_device.unlocked',
                      'count_session.closed', 'count_session.cancelled', 'ingredient.critical_changed',
                      'staff_meal_rule.created', 'staff_meal_rule.updated',
                      'ingredient.rules_changed', 'supplier.delivery_changed', 'recipe.rules_changed',
                      'menu_item.created', 'menu_item.updated', 'dining_table.created',
                      'dining_table.updated', 'table_session.covers_changed', 'sale_settings.changed',
                      'tenant.demo_data_loaded', 'tenant.demo_data_removed', 'reservation_settings.changed',
                      'app_user.mfa_enrolled', 'app_user.mfa_unenrolled', 'app_user.mfa_reset',
                      'app_user.mfa_reset_failed', 'app_user.pin_set_failed', 'tenant.mfa_enforcement_changed',
                      'app_user.mfa_locked', 'invoice.imported_xml', 'invoice.replaced_by_xml',
                      'stock.opening_posted', 'stock.opening_reversed',
                      'tenant.connector_enabled', 'tenant.connector_disabled',
                      'connector_grant.created', 'connector_grant.revoked',
                      'reservation.created_by_connector'));

-- 20261124100550's body with the source as a parameter ('staff' or 'claude'); the event stays created_by_staff (Claude books as staff, lead V5).
create function app.create_staff_reservation_at(p_tenant uuid, p_user uuid, p_role text, p_body jsonb, p_now timestamptz, p_source text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_date date;
  v_service text;
  v_time time;
  v_party integer;
  v_name text;
  v_phone text;
  v_email text;
  v_locale text := 'it';
  v_tz text;
  v_cutoff time;
  v_periods jsonb;
  v_wall timestamp;
  v_start timestamptz;
  v_bd date;
  v_stay integer;
  v_id uuid := gen_random_uuid();
  r public.reservation;
  v_pick jsonb := jsonb_build_object('tableIds', '[]'::jsonb, 'groupId', null);
begin
  if p_source is null or p_source not in ('staff', 'claude') then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  perform app.menu_keys_ok(p_body, array['date', 'time', 'serviceKey', 'party', 'name', 'phone', 'email', 'locale', 'tableIds', 'groupId'],
                           array['date', 'time', 'serviceKey', 'party', 'name', 'phone']);
  v_date := case when jsonb_typeof(p_body -> 'date') = 'string' then app.reservation_date(p_body ->> 'date') end;
  if v_date is null then perform app.request_invalid('date'); end if;
  if jsonb_typeof(p_body -> 'time') <> 'string' or (p_body ->> 'time') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then perform app.request_invalid('time'); end if;
  v_time := (p_body ->> 'time')::time;
  v_service := case when jsonb_typeof(p_body -> 'serviceKey') = 'string' then p_body ->> 'serviceKey' end;
  if v_service is null or v_service !~ '^[a-z][a-z0-9_]{1,31}$' then perform app.request_invalid('service'); end if;
  v_party := app.reservation_int(p_body -> 'party', 1, 99);
  if v_party is null then perform app.request_invalid('party'); end if;
  v_name := case when jsonb_typeof(p_body -> 'name') = 'string' then btrim(p_body ->> 'name') end;
  if v_name is null or char_length(v_name) not between 1 and 80 then perform app.request_invalid('name'); end if;
  v_phone := case when jsonb_typeof(p_body -> 'phone') = 'string' and (p_body ->> 'phone') ~ '^[0-9 ()+.-]{6,30}$' then regexp_replace(p_body ->> 'phone', '[^0-9]', '', 'g') end;
  if v_phone is null or v_phone !~ '^[0-9]{6,15}$' then perform app.request_invalid('phone'); end if;
  if p_body ? 'email' and jsonb_typeof(p_body -> 'email') <> 'null' then
    v_email := case when jsonb_typeof(p_body -> 'email') = 'string' then lower(btrim(p_body ->> 'email')) end;
    if v_email is null or char_length(v_email) not between 3 and 254 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then perform app.request_invalid('email'); end if;
  end if;
  if p_body ? 'locale' then
    v_locale := case when jsonb_typeof(p_body -> 'locale') = 'string' then p_body ->> 'locale' end;
    if v_locale is null or v_locale not in ('it', 'en') then perform app.request_invalid('locale'); end if;
  end if;
  if (p_body ? 'tableIds' and jsonb_typeof(p_body -> 'tableIds') not in ('array', 'null'))
     or (p_body ? 'groupId' and jsonb_typeof(p_body -> 'groupId') not in ('string', 'null')) then
    raise exception 'invalid_request' using errcode = '22023';
  end if;

  if v_date < app.business_date(p_tenant, p_now) then
    raise exception 'date_past' using errcode = 'P0001';
  end if;
  select t.timezone into v_tz from public.tenant t where t.id = p_tenant;
  v_cutoff := app.business_day_cutoff(p_tenant);
  v_periods := app.service_periods_at(p_tenant, p_now);
  if not exists (select 1 from jsonb_array_elements(v_periods) e where e ->> 'key' = v_service)
     or app.service_key_for(v_periods, v_time, v_cutoff) is distinct from v_service then
    raise exception 'service' using errcode = 'P0001';
  end if;
  v_wall := v_date + v_time;
  v_start := v_wall at time zone v_tz;
  if (v_start at time zone v_tz) <> v_wall then
    raise exception 'slot_unavailable' using errcode = 'P0001', detail = '{"reason": "dst_gap"}';
  end if;
  v_bd := app.business_date(p_tenant, v_start);
  v_stay := (app.reservation_settings_row(p_tenant) ->> 'stay_minutes')::integer;

  perform app.reservation_tables_lock(p_tenant, v_bd);
  perform pg_advisory_xact_lock(hashtextextended('resv:' || p_tenant::text || ':' || to_char(v_date, 'YYYY-MM-DD') || ':' || v_service, 0));
  insert into public.reservation (tenant_id, id, status, business_date, service_key, starts_at, ends_at, party, source, created_at, updated_at)
    values (p_tenant, v_id, 'accepted', v_bd, v_service, v_start, v_start + make_interval(mins => v_stay), v_party, p_source, p_now, p_now)
    returning * into r;
  insert into public.reservation_contact (tenant_id, reservation_id, name, phone, email, locale) values (p_tenant, v_id, v_name, v_phone, v_email, v_locale);
  perform app.reservation_event(p_tenant, v_id, 'created_by_staff', jsonb_build_object('party', v_party, 'serviceKey', v_service, 'businessDate', v_bd), p_user, p_now);
  if p_body ? 'tableIds' or p_body ? 'groupId' then
    v_pick := app.reservation_pick_tables(p_tenant, r, jsonb_build_object('tableIds', coalesce(p_body -> 'tableIds', 'null'::jsonb), 'groupId', coalesce(p_body -> 'groupId', 'null'::jsonb)));
    if jsonb_array_length(v_pick -> 'tableIds') > 0 then
      perform app.reservation_assign(p_tenant, p_user, r, v_pick, p_now);
      perform app.reservation_event(p_tenant, v_id, 'tables_assigned', jsonb_build_object('tableIds', v_pick -> 'tableIds', 'groupId', v_pick -> 'groupId'), p_user, p_now);
    end if;
  end if;
  if v_email is not null then
    insert into public.reservation_email (tenant_id, reservation_id, kind, next_attempt_at) values (p_tenant, v_id, 'accepted', p_now);
  end if;
  return app.reservation_detail_json(p_tenant, v_id, p_role, p_now) || jsonb_build_object('changed', true);
end
$$;
revoke all on function app.create_staff_reservation_at(uuid, uuid, text, jsonb, timestamptz, text) from public, anon, authenticated, service_role;

-- The five-argument form keeps its signature, owner and grants (create or replace); it is now the staff source of the six-argument form.
create or replace function app.create_staff_reservation_at(p_tenant uuid, p_user uuid, p_role text, p_body jsonb, p_now timestamptz) returns jsonb
  language sql
  volatile
  security definer
  set search_path = ''
as $$
  select app.create_staff_reservation_at(p_tenant, p_user, p_role, p_body, p_now, 'staff')
$$;

create table app.connector_booking_nonce (
  nonce uuid primary key,
  tenant_id uuid not null references public.tenant (id) on delete cascade,
  grant_id uuid not null references public.connector_grant (id) on delete cascade,
  created_at timestamptz not null default clock_timestamp()
);
create index connector_booking_nonce_created_idx on app.connector_booking_nonce (created_at);
alter table app.connector_booking_nonce enable row level security;
revoke all on app.connector_booking_nonce from public, anon, authenticated, service_role;

do $$
begin
  if not exists (select 1 from vault.secrets s where s.name = 'connector_booking_key') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'connector_booking_key');
  end if;
end
$$;

-- HMAC-SHA256 of (grant id "|" payload) with the Vault key, hex. A missing key raises (internal), never signs with an empty key.
create function app.connector_booking_mac(p_grant uuid, p_payload text) returns text
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_key text;
begin
  select s.decrypted_secret into v_key from vault.decrypted_secrets s where s.name = 'connector_booking_key' order by s.created_at desc limit 1;
  if v_key is null or length(v_key) < 64 then
    raise exception 'connector_booking_key_missing' using errcode = 'XX000';
  end if;
  return encode(extensions.hmac(convert_to(p_grant::text || '|' || p_payload, 'UTF8'), decode(v_key, 'hex'), 'sha256'), 'hex');
end
$$;
revoke all on function app.connector_booking_mac(uuid, text) from public, anon, authenticated, service_role;

-- The six keys a Claude booking may carry, all required (no e-mail, locale or tables: the staff form's minimum; plan §13.1).
create function app.connector_booking_body(p_body jsonb) returns jsonb
  language plpgsql
  immutable
  set search_path = ''
as $$
declare
  k text;
begin
  if p_body is null or jsonb_typeof(p_body) <> 'object' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  for k in select jsonb_object_keys(p_body) loop
    if not (k = any (array['date', 'time', 'serviceKey', 'party', 'name', 'phone'])) then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
  end loop;
  if not (p_body ?& array['date', 'time', 'serviceKey', 'party', 'name', 'phone']) then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  return p_body;
end
$$;
revoke all on function app.connector_booking_body(jsonb) from public, anon, authenticated, service_role;

-- The code of a staff-procedure failure: a slot that is not (or no longer) bookable, a bad request, or internal.
create function app.connector_booking_code(p_state text, p_message text) returns text
  language sql
  immutable
  set search_path = ''
as $$
  select case
    when p_state = 'P0001' and p_message in ('date_past', 'service', 'slot_unavailable') then 'slot_unavailable'
    when p_state in ('22023', '22007', '22008', '22P02', '22003', 'P0001') then 'invalid_request'
    else 'internal' end
$$;
revoke all on function app.connector_booking_code(text, text) from public, anon, authenticated, service_role;

create function public.connector_booking_prepare(p_body jsonb) returns jsonb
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

create function public.connector_booking_commit(p_token text) returns jsonb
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

create function public.connector_eligible_tenants() returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
begin
  if app.is_connector() then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if auth.uid() is null then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if app.jwt_aal() <> 'aal2' then
    raise exception 'mfa_required' using errcode = 'P0001';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('tenantId', x.tenant_id, 'name', x.name, 'role', x.role, 'eligible', x.reason is null, 'reason', x.reason)
                     order by x.name, x.tenant_id)
      from (select u.tenant_id, t.name, u.role,
                   case when u.login_method <> 'email' then 'pin'
                        when not (u.role = any (app.connector_roles())) then 'role'
                        when not app.connector_enabled(u.tenant_id) then 'disabled' end as reason
              from public.app_user u
              join public.tenant t on t.id = u.tenant_id
             where u.auth_id = auth.uid() and u.is_active) x), '[]'::jsonb);
end
$$;
revoke all on function public.connector_eligible_tenants() from public, anon, authenticated, service_role;
grant execute on function public.connector_eligible_tenants() to authenticated;

create or replace function app.connector_write_paths() returns text[] language sql immutable set search_path = '' as $$
  select array['POST /rpc/connector_call_begin', 'POST /rpc/connector_read', 'POST /rpc/connector_booking_prepare', 'POST /rpc/connector_booking_commit']
$$;
