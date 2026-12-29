-- Service closures (founder 2026-12-29): the venue closes bookings for ONE service on ONE date (31 December, dinner closed, lunch open).
--   public.reservation_settings.closed_services   [{"date": "YYYY-MM-DD", "serviceKey": "cena"}], at most 366 pairs, sorted, no duplicate. Written by
--                         app.set_reservation_settings_at (body key closedServices; reservation_settings_invalid, reason closed_services; the audit row names the field).
--   app.reservation_slot_reason   gains 'service_closed', right after 'closed'. The public slots, the public request and a staff move go through it.
--   app.reservation_slots_json    a closed service is {key, name, slots: [], closed: true} (`closed` is sent only when true); all of them closed = a closed date.
--   app.move_reservation_at       a change that keeps the start and the service (the party) ignores service_closed. Nothing else re-checks an existing booking.
--   app.reservations_day_json     closedServices, only when there is one: the staff form shows a notice. Staff bookings by hand stay allowed, as on a closed date.
--   app.connector_booking_closure, public.connector_booking_prepare / _commit, app.connector_dispatch (disponibilita)
--                         Claude is refused on a closed service (service_closed) and, new, on a closed day (closed); disponibilita says both.
-- Every function re-created here starts from its newest definition: settings and slots 20261124100200 / 100300, move 20261124100500, day 20261124100600, the two connector
-- booking functions 20261209101800 (SP5 gates kept), connector_dispatch 20261224100000. create or replace keeps owners and grants.

-- True for an array of at most 366 {date, serviceKey} objects with real dates and well-formed keys. Whether a key exists is the writer's check.
create function app.reservation_closed_services_ok(p jsonb) returns boolean
  language plpgsql
  immutable
  security definer
  set search_path = ''
as $$
declare
  e jsonb;
begin
  if p is null or jsonb_typeof(p) <> 'array' or jsonb_array_length(p) > 366 then
    return false;
  end if;
  for e in select x from jsonb_array_elements(p) x loop
    if jsonb_typeof(e) <> 'object' then
      return false;
    end if;
    if (select array_agg(k order by k collate "C") from jsonb_object_keys(e) k) is distinct from array['date', 'serviceKey']
       or jsonb_typeof(e -> 'date') <> 'string' or app.reservation_date(e ->> 'date') is null
       or jsonb_typeof(e -> 'serviceKey') <> 'string' or (e ->> 'serviceKey') !~ '^[a-z][a-z0-9_]{1,31}$' then
      return false;
    end if;
  end loop;
  return true;
end
$$;
revoke all on function app.reservation_closed_services_ok(jsonb) from public, anon, authenticated, service_role;

alter table public.reservation_settings
  add column closed_services jsonb not null default '[]'::jsonb
    constraint reservation_settings_closed_services_check check (app.reservation_closed_services_ok(closed_services));

create or replace function app.reservation_settings_defaults() returns jsonb
  language sql
  immutable
  security definer
  set search_path = ''
as $$
  select jsonb_build_object('enabled', false, 'public_slug', null, 'venue_phone', null, 'slot_minutes', 15, 'stay_minutes', 120, 'lead_minutes', 120,
                            'horizon_days', 60, 'max_party_online', 8, 'cancel_until_minutes', 0, 'retention_days', 30,
                            'closed_weekdays', '[]'::jsonb, 'closed_dates', '[]'::jsonb, 'closed_services', '[]'::jsonb, 'services', app.reservation_default_services(),
                            'privacy_controller_name', null, 'privacy_contact_email', null)
$$;

create or replace function app.reservation_settings_json(p_tenant uuid, p_now timestamptz) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  r jsonb := app.reservation_settings_row(p_tenant);
  v_nr text[] := app.reservation_not_ready(p_tenant, r, p_now);
begin
  return jsonb_build_object(
    'enabled', r -> 'enabled',
    'ready', cardinality(v_nr) = 0,
    'notReady', to_jsonb(v_nr),
    'publicSlug', r -> 'public_slug',
    'venuePhone', r -> 'venue_phone',
    'slotMinutes', r -> 'slot_minutes',
    'stayMinutes', r -> 'stay_minutes',
    'leadMinutes', r -> 'lead_minutes',
    'horizonDays', r -> 'horizon_days',
    'maxPartyOnline', r -> 'max_party_online',
    'cancelUntilMinutes', r -> 'cancel_until_minutes',
    'retentionDays', r -> 'retention_days',
    'closedWeekdays', r -> 'closed_weekdays',
    'closedDates', r -> 'closed_dates',
    'closedServices', r -> 'closed_services',
    'services', (select coalesce(jsonb_agg(jsonb_build_object(
                          'key', w ->> 'key', 'name', w ->> 'name', 'startsAt', w ->> 'startsAt', 'endsAt', w ->> 'endsAt',
                          'online', coalesce((c.cfg ->> 'online')::boolean, false),
                          'firstSeating', coalesce(c.cfg -> 'firstSeating', 'null'::jsonb),
                          'lastSeating', coalesce(c.cfg -> 'lastSeating', 'null'::jsonb),
                          'coversPerSlot', coalesce(c.cfg -> 'coversPerSlot', 'null'::jsonb),
                          'reservationsPerSlot', coalesce(c.cfg -> 'reservationsPerSlot', 'null'::jsonb),
                          'coversPerService', coalesce(c.cfg -> 'coversPerService', 'null'::jsonb)) order by (w ->> 'position')::integer), '[]'::jsonb)
                   from jsonb_array_elements(app.service_windows(app.service_periods_at(p_tenant, p_now), app.business_day_cutoff(p_tenant))) w
                  cross join lateral (select r -> 'services' -> (w ->> 'key') as cfg) c),
    'privacy', jsonb_build_object('controllerName', r -> 'privacy_controller_name',
                                  'controllerVat', (select to_jsonb(t.vat_number) from public.tenant t where t.id = p_tenant),
                                  'contactEmail', r -> 'privacy_contact_email'));
end
$$;

create or replace function app.set_reservation_settings_at(p_tenant uuid, p_user uuid, p_body jsonb, p_now timestamptz) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_now timestamptz;
  v_cur jsonb;
  v_new jsonb;
  v_periods jsonb;
  v_in jsonb;
  v_map jsonb;
  v_int integer;
  v_text text;
  v_nr text[];
  v_changed text[];
begin
  perform app.menu_keys_ok(p_body, array['enabled', 'publicSlug', 'venuePhone', 'slotMinutes', 'stayMinutes', 'leadMinutes', 'horizonDays', 'maxPartyOnline',
                                         'cancelUntilMinutes', 'retentionDays', 'closedWeekdays', 'closedDates', 'closedServices', 'services', 'privacyControllerName',
                                         'privacyContactEmail'], null);
  -- One writer per tenant: a second save waits here and then reads the row the first one wrote.
  perform pg_advisory_xact_lock(hashtextextended('reservation_settings:' || p_tenant::text, 0));
  v_now := coalesce(p_now, clock_timestamp());
  v_cur := app.reservation_settings_row(p_tenant);
  v_new := v_cur;

  if p_body ? 'enabled' then
    if jsonb_typeof(p_body -> 'enabled') <> 'boolean' then
      perform app.reservation_settings_fail('enabled');
    end if;
    v_new := v_new || jsonb_build_object('enabled', p_body -> 'enabled');
  end if;
  if p_body ? 'publicSlug' then
    if jsonb_typeof(p_body -> 'publicSlug') = 'null' then
      v_new := v_new || jsonb_build_object('public_slug', null);
    elsif jsonb_typeof(p_body -> 'publicSlug') = 'string' and (p_body ->> 'publicSlug') ~ '^[a-z0-9](?:[a-z0-9-]{1,38}[a-z0-9])$' then
      v_new := v_new || jsonb_build_object('public_slug', p_body -> 'publicSlug');
    else
      perform app.reservation_settings_fail('public_slug');
    end if;
  end if;
  if p_body ? 'venuePhone' then
    if jsonb_typeof(p_body -> 'venuePhone') = 'null' then
      v_new := v_new || jsonb_build_object('venue_phone', null);
    elsif jsonb_typeof(p_body -> 'venuePhone') = 'string' and (p_body ->> 'venuePhone') ~ '^\+?[0-9 ]{6,20}$' then
      v_new := v_new || jsonb_build_object('venue_phone', p_body -> 'venuePhone');
    else
      perform app.reservation_settings_fail('venue_phone');
    end if;
  end if;
  -- slot_minutes is one of 15, 30, 60; the others are ranges.
  if p_body ? 'slotMinutes' then
    v_int := app.reservation_int(p_body -> 'slotMinutes', 15, 60);
    if v_int is null or v_int not in (15, 30, 60) then
      perform app.reservation_settings_fail('slot_minutes');
    end if;
    v_new := v_new || jsonb_build_object('slot_minutes', v_int);
  end if;
  if p_body ? 'stayMinutes' then
    v_int := app.reservation_int(p_body -> 'stayMinutes', 30, 360);
    if v_int is null then
      perform app.reservation_settings_fail('stay_minutes');
    end if;
    v_new := v_new || jsonb_build_object('stay_minutes', v_int);
  end if;
  if p_body ? 'leadMinutes' then
    v_int := app.reservation_int(p_body -> 'leadMinutes', 0, 2880);
    if v_int is null then
      perform app.reservation_settings_fail('lead_minutes');
    end if;
    v_new := v_new || jsonb_build_object('lead_minutes', v_int);
  end if;
  if p_body ? 'horizonDays' then
    v_int := app.reservation_int(p_body -> 'horizonDays', 1, 365);
    if v_int is null then
      perform app.reservation_settings_fail('horizon_days');
    end if;
    v_new := v_new || jsonb_build_object('horizon_days', v_int);
  end if;
  if p_body ? 'maxPartyOnline' then
    v_int := app.reservation_int(p_body -> 'maxPartyOnline', 1, 40);
    if v_int is null then
      perform app.reservation_settings_fail('max_party_online');
    end if;
    v_new := v_new || jsonb_build_object('max_party_online', v_int);
  end if;
  if p_body ? 'cancelUntilMinutes' then
    v_int := app.reservation_int(p_body -> 'cancelUntilMinutes', 0, 2880);
    if v_int is null then
      perform app.reservation_settings_fail('cancel_until_minutes');
    end if;
    v_new := v_new || jsonb_build_object('cancel_until_minutes', v_int);
  end if;
  if p_body ? 'retentionDays' then
    v_int := app.reservation_int(p_body -> 'retentionDays', 1, 365);
    if v_int is null then
      perform app.reservation_settings_fail('retention_days');
    end if;
    v_new := v_new || jsonb_build_object('retention_days', v_int);
  end if;
  if p_body ? 'closedWeekdays' then
    v_in := p_body -> 'closedWeekdays';
    if jsonb_typeof(v_in) <> 'array' or jsonb_array_length(v_in) > 7
       or exists (select 1 from jsonb_array_elements(v_in) e where app.reservation_int(e, 1, 7) is null) then
      perform app.reservation_settings_fail('closed_weekdays');
    end if;
    v_new := v_new || jsonb_build_object('closed_weekdays',
      (select coalesce(jsonb_agg(d order by d), '[]'::jsonb) from (select distinct app.reservation_int(e, 1, 7) as d from jsonb_array_elements(v_in) e) x));
  end if;
  if p_body ? 'closedDates' then
    v_in := p_body -> 'closedDates';
    if jsonb_typeof(v_in) <> 'array' or jsonb_array_length(v_in) > 366
       or exists (select 1 from jsonb_array_elements(v_in) e where jsonb_typeof(e) <> 'string' or app.reservation_date(e #>> '{}') is null) then
      perform app.reservation_settings_fail('closed_dates');
    end if;
    v_new := v_new || jsonb_build_object('closed_dates',
      (select coalesce(jsonb_agg(to_jsonb(to_char(d, 'YYYY-MM-DD')) order by d), '[]'::jsonb) from (select distinct app.reservation_date(e #>> '{}') as d from jsonb_array_elements(v_in) e) x));
  end if;
  -- (date, service) pairs. A key must be one of the version in force, or one this row already names: a key a later version dropped never blocks a save.
  if p_body ? 'closedServices' then
    v_in := p_body -> 'closedServices';
    if not app.reservation_closed_services_ok(v_in)
       or exists (select 1 from jsonb_array_elements(v_in) e
                   where not exists (select 1 from jsonb_array_elements(app.service_periods_at(p_tenant, v_now)) x where x ->> 'key' = e ->> 'serviceKey')
                     and not exists (select 1 from jsonb_array_elements(v_cur -> 'closed_services') x where x ->> 'serviceKey' = e ->> 'serviceKey')) then
      perform app.reservation_settings_fail('closed_services');
    end if;
    v_new := v_new || jsonb_build_object('closed_services',
      (select coalesce(jsonb_agg(e order by e ->> 'date', (e ->> 'serviceKey') collate "C"), '[]'::jsonb) from (select distinct e from jsonb_array_elements(v_in) e) x));
  end if;
  if p_body ? 'privacyControllerName' then
    if jsonb_typeof(p_body -> 'privacyControllerName') = 'null' then
      v_new := v_new || jsonb_build_object('privacy_controller_name', null);
    else
      v_text := case when jsonb_typeof(p_body -> 'privacyControllerName') = 'string' then btrim(p_body ->> 'privacyControllerName') end;
      if v_text is null or char_length(v_text) not between 2 and 200 then
        perform app.reservation_settings_fail('privacy_controller_name');
      end if;
      v_new := v_new || jsonb_build_object('privacy_controller_name', v_text);
    end if;
  end if;
  if p_body ? 'privacyContactEmail' then
    if jsonb_typeof(p_body -> 'privacyContactEmail') = 'null' then
      v_new := v_new || jsonb_build_object('privacy_contact_email', null);
    else
      v_text := case when jsonb_typeof(p_body -> 'privacyContactEmail') = 'string' then btrim(p_body ->> 'privacyContactEmail') end;
      if v_text is null or char_length(v_text) > 254 or v_text !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
        perform app.reservation_settings_fail('privacy_contact_email');
      end if;
      v_new := v_new || jsonb_build_object('privacy_contact_email', v_text);
    end if;
  end if;
  if p_body ? 'services' then
    v_periods := app.service_periods_at(p_tenant, v_now);
    v_in := p_body -> 'services';
    if jsonb_typeof(v_in) <> 'array' or jsonb_array_length(v_in) > app.service_max_periods()
       or exists (
         select 1 from jsonb_array_elements(v_in) e
          where jsonb_typeof(e) <> 'object'
             or (select array_agg(k order by k collate "C") from jsonb_object_keys(e) k)
                is distinct from array['coversPerService', 'coversPerSlot', 'firstSeating', 'key', 'lastSeating', 'online', 'reservationsPerSlot']
             or jsonb_typeof(e -> 'key') <> 'string'
             or (e ->> 'key') <> all (array(select x ->> 'key' from jsonb_array_elements(v_periods) x)))
       or (select count(e ->> 'key') <> count(distinct e ->> 'key') from jsonb_array_elements(v_in) e) then
      perform app.reservation_settings_fail('services');
    end if;
    select coalesce(jsonb_object_agg(e ->> 'key', e - 'key'), '{}'::jsonb) into v_map from jsonb_array_elements(v_in) e;
    v_map := (v_new -> 'services') || v_map;
    if not app.reservation_services_ok(v_map) then
      perform app.reservation_settings_fail('services');
    end if;
    v_new := v_new || jsonb_build_object('services', v_map);
  end if;

  if (v_new ->> 'enabled')::boolean then
    v_nr := app.reservation_not_ready(p_tenant, v_new, v_now);
    if cardinality(v_nr) > 0 then
      raise exception 'reservations_not_ready' using errcode = 'P0001', detail = jsonb_build_object('reasons', to_jsonb(v_nr))::text;
    end if;
  end if;
  if (v_new ->> 'public_slug') is not null
     and exists (select 1 from public.reservation_settings s where s.public_slug = v_new ->> 'public_slug' and s.tenant_id <> p_tenant) then
    raise exception 'slug_taken' using errcode = 'P0001';
  end if;

  v_changed := array(select k from jsonb_object_keys(v_new) k where v_new -> k is distinct from v_cur -> k order by k collate "C");
  if cardinality(v_changed) > 0 then
    begin
      insert into public.reservation_settings (tenant_id, enabled, public_slug, venue_phone, slot_minutes, stay_minutes, lead_minutes, horizon_days, max_party_online,
                                               cancel_until_minutes, retention_days, closed_weekdays, closed_dates, closed_services, services, privacy_controller_name,
                                               privacy_contact_email, created_at, created_by, updated_at, updated_by)
        values (p_tenant, (v_new ->> 'enabled')::boolean, v_new ->> 'public_slug', v_new ->> 'venue_phone', (v_new ->> 'slot_minutes')::smallint,
                (v_new ->> 'stay_minutes')::smallint, (v_new ->> 'lead_minutes')::smallint, (v_new ->> 'horizon_days')::smallint,
                (v_new ->> 'max_party_online')::smallint, (v_new ->> 'cancel_until_minutes')::smallint, (v_new ->> 'retention_days')::smallint,
                array(select e::smallint from jsonb_array_elements_text(v_new -> 'closed_weekdays') e),
                array(select e::date from jsonb_array_elements_text(v_new -> 'closed_dates') e),
                v_new -> 'closed_services', v_new -> 'services', v_new ->> 'privacy_controller_name', v_new ->> 'privacy_contact_email', v_now, p_user, v_now, p_user)
      on conflict (tenant_id) do update
        set enabled = excluded.enabled, public_slug = excluded.public_slug, venue_phone = excluded.venue_phone, slot_minutes = excluded.slot_minutes,
            stay_minutes = excluded.stay_minutes, lead_minutes = excluded.lead_minutes, horizon_days = excluded.horizon_days,
            max_party_online = excluded.max_party_online, cancel_until_minutes = excluded.cancel_until_minutes, retention_days = excluded.retention_days,
            closed_weekdays = excluded.closed_weekdays, closed_dates = excluded.closed_dates, closed_services = excluded.closed_services, services = excluded.services,
            privacy_controller_name = excluded.privacy_controller_name, privacy_contact_email = excluded.privacy_contact_email,
            updated_at = excluded.updated_at, updated_by = excluded.updated_by;
    exception when unique_violation then
      -- Another tenant took the slug between the check and the write (the lock above is per tenant).
      raise exception 'slug_taken' using errcode = 'P0001';
    end;
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_at, created_by)
      values (p_tenant, 'reservation_settings', p_tenant, 'reservation_settings.changed', jsonb_build_object('fields', to_jsonb(v_changed)), v_now, p_user);
  end if;
  return app.reservation_settings_json(p_tenant, v_now) || jsonb_build_object('changed', cardinality(v_changed) > 0);
end
$$;

create or replace function app.reservation_slot_reason(p_tenant uuid, p_date date, p_service text, p_time time, p_party integer, p_now timestamptz, p_skip text[], p_except uuid)
  returns text
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_cfg jsonb := app.reservation_settings_row(p_tenant);
  v_tz text;
  v_cutoff time := app.business_day_cutoff(p_tenant);
  v_periods jsonb := app.service_periods_at(p_tenant, p_now);
  v_svc jsonb := v_cfg -> 'services' -> p_service;
  v_slot integer := (v_cfg ->> 'slot_minutes')::integer;
  v_min integer := extract(hour from p_time)::integer * 60 + extract(minute from p_time)::integer;
  v_first integer;
  v_last integer;
  v_wall timestamp;
  v_start timestamptz;
  v_bd date;
  v_n integer;
  v_covers integer;
  v_limit integer;
  v_skip text[] := coalesce(p_skip, '{}');
begin
  select t.timezone into v_tz from public.tenant t where t.id = p_tenant;

  if extract(isodow from p_date)::integer in (select e::integer from jsonb_array_elements_text(v_cfg -> 'closed_weekdays') e)
     or to_char(p_date, 'YYYY-MM-DD') in (select e from jsonb_array_elements_text(v_cfg -> 'closed_dates') e) then
    return 'closed';
  end if;
  if not ('service_closed' = any (v_skip)) and v_cfg -> 'closed_services' @> jsonb_build_array(jsonb_build_object('date', to_char(p_date, 'YYYY-MM-DD'), 'serviceKey', p_service)) then
    return 'service_closed';
  end if;
  -- The service must be one of the version in force, online, and the one the time belongs to (M25c).
  if v_svc is null or (v_svc ->> 'online') is distinct from 'true'
     or not exists (select 1 from jsonb_array_elements(v_periods) e where e ->> 'key' = p_service)
     or app.service_key_for(v_periods, p_time, v_cutoff) is distinct from p_service then
    return 'service';
  end if;
  if v_svc ->> 'firstSeating' is null or v_svc ->> 'lastSeating' is null then
    return 'seating';
  end if;
  v_first := (substr(v_svc ->> 'firstSeating', 1, 2))::integer * 60 + (substr(v_svc ->> 'firstSeating', 4, 2))::integer;
  v_last := (substr(v_svc ->> 'lastSeating', 1, 2))::integer * 60 + (substr(v_svc ->> 'lastSeating', 4, 2))::integer;
  if v_min < v_first or v_min > v_last then
    return 'seating';
  end if;
  if (v_min - v_first) % v_slot <> 0 then
    return 'grid';
  end if;
  -- A local time that does not exist (the spring gap) does not survive the round trip.
  v_wall := p_date + p_time;
  v_start := v_wall at time zone v_tz;
  if (v_start at time zone v_tz) <> v_wall then
    return 'dst_gap';
  end if;
  v_bd := app.business_date(p_tenant, v_start);

  if p_date > app.business_date(p_tenant, p_now) + (v_cfg ->> 'horizon_days')::integer then
    return 'horizon';
  end if;
  if not ('lead' = any (v_skip)) and v_start - p_now < make_interval(mins => (v_cfg ->> 'lead_minutes')::integer) then
    return 'lead';
  end if;
  if not ('party' = any (v_skip)) and p_party > (v_cfg ->> 'max_party_online')::integer then
    return 'party';
  end if;

  -- Counts: pending, accepted, arrived and seated bookings hold a place.
  select count(*)::integer, coalesce(sum(r.party), 0)::integer into v_n, v_covers
    from public.reservation r
   where r.tenant_id = p_tenant and r.starts_at = v_start and r.status in ('pending', 'accepted', 'arrived', 'seated') and r.id is distinct from p_except;
  if ((v_svc ->> 'reservationsPerSlot') is not null and v_n + 1 > (v_svc ->> 'reservationsPerSlot')::integer)
     or ((v_svc ->> 'coversPerSlot') is not null and v_covers + p_party > (v_svc ->> 'coversPerSlot')::integer) then
    return 'slot_limit';
  end if;
  v_limit := (v_svc ->> 'coversPerService')::integer;
  if v_limit is not null then
    select coalesce(sum(r.party), 0)::integer into v_covers
      from public.reservation r
     where r.tenant_id = p_tenant and r.business_date = v_bd and r.service_key = p_service
       and r.status in ('pending', 'accepted', 'arrived', 'seated') and r.id is distinct from p_except;
    if v_covers + p_party > v_limit then
      return 'service_limit';
    end if;
  end if;

  -- Table fit only when seats are configured at all (a venue that has not set them is not blocked).
  if exists (select 1 from public.dining_table_booking b join public.dining_table t on t.tenant_id = b.tenant_id and t.id = b.dining_table_id
              where b.tenant_id = p_tenant and b.bookable and b.seats is not null and t.is_active)
     and not exists (select 1 from public.dining_table_booking b join public.dining_table t on t.tenant_id = b.tenant_id and t.id = b.dining_table_id
                      where b.tenant_id = p_tenant and b.bookable and b.seats >= p_party and t.is_active)
     and not exists (select 1 from public.table_group g where g.tenant_id = p_tenant and g.is_active and g.seats >= p_party) then
    return 'no_fit';
  end if;
  return null;
end
$$;

create or replace function app.reservation_slots_json(p_tenant uuid, p_date date, p_party integer, p_now timestamptz) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_cfg jsonb := app.reservation_settings_row(p_tenant);
  v_slot integer := (v_cfg ->> 'slot_minutes')::integer;
  v_services jsonb;
begin
  if app.reservation_slot_reason(p_tenant, p_date, 'none', time '00:00', p_party, p_now, null, null) = 'closed' then
    return jsonb_build_object('date', p_date, 'closed', true, 'services', '[]'::jsonb);
  end if;
  v_services := coalesce((
    select jsonb_agg(case when x.closed then jsonb_build_object('key', w ->> 'key', 'name', w ->> 'name', 'slots', '[]'::jsonb, 'closed', true)
                          else jsonb_build_object('key', w ->> 'key', 'name', w ->> 'name', 'slots', (
             select coalesce(jsonb_agg(jsonb_build_object('time', to_char(make_time(m / 60, m % 60, 0), 'HH24:MI'),
                                                          'available', app.reservation_slot_reason(p_tenant, p_date, w ->> 'key', make_time(m / 60, m % 60, 0), p_party, p_now, null, null) is null)
                                       order by m), '[]'::jsonb)
               from generate_series((substr(c.cfg ->> 'firstSeating', 1, 2))::integer * 60 + (substr(c.cfg ->> 'firstSeating', 4, 2))::integer,
                                    (substr(c.cfg ->> 'lastSeating', 1, 2))::integer * 60 + (substr(c.cfg ->> 'lastSeating', 4, 2))::integer, v_slot) m)) end
                     order by (w ->> 'position')::integer)
      from jsonb_array_elements(app.service_windows(app.service_periods_at(p_tenant, p_now), app.business_day_cutoff(p_tenant))) w
     cross join lateral (select v_cfg -> 'services' -> (w ->> 'key') as cfg) c
     cross join lateral (select app.reservation_slot_reason(p_tenant, p_date, w ->> 'key', time '00:00', p_party, p_now, null, null) is not distinct from 'service_closed' as closed) x
     where (c.cfg ->> 'online') = 'true' and c.cfg ->> 'firstSeating' is not null and c.cfg ->> 'lastSeating' is not null), '[]'::jsonb);
  -- Every online service closed is a closed date.
  if jsonb_array_length(v_services) > 0 and not exists (select 1 from jsonb_array_elements(v_services) s where s -> 'closed' is null) then
    return jsonb_build_object('date', p_date, 'closed', true, 'services', '[]'::jsonb);
  end if;
  return jsonb_build_object('date', p_date, 'closed', false, 'services', v_services);
end
$$;

create or replace function app.move_reservation_at(p_tenant uuid, p_user uuid, p_role text, p_id uuid, p_body jsonb, p_now timestamptz) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  r public.reservation;
  v_date date;
  v_service text;
  v_time time;
  v_party integer;
  v_tz text;
  v_start timestamptz;
  v_stay integer;
  v_reason text;
begin
  perform app.menu_keys_ok(p_body, array['date', 'time', 'serviceKey', 'party'], array['date', 'time', 'serviceKey', 'party']);
  v_date := case when jsonb_typeof(p_body -> 'date') = 'string' then app.reservation_date(p_body ->> 'date') end;
  if v_date is null then perform app.request_invalid('date'); end if;
  if jsonb_typeof(p_body -> 'time') <> 'string' or (p_body ->> 'time') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then perform app.request_invalid('time'); end if;
  v_time := (p_body ->> 'time')::time;
  v_service := case when jsonb_typeof(p_body -> 'serviceKey') = 'string' then p_body ->> 'serviceKey' end;
  if v_service is null or v_service !~ '^[a-z][a-z0-9_]{1,31}$' then perform app.request_invalid('service'); end if;
  v_party := app.reservation_int(p_body -> 'party', 1, 99);
  if v_party is null then perform app.request_invalid('party'); end if;

  r := app.reservation_lock(p_tenant, p_id);
  if r.status not in ('pending', 'accepted') then
    raise exception 'status_invalid' using errcode = 'P0001';
  end if;
  select t.timezone into v_tz from public.tenant t where t.id = p_tenant;
  v_start := (v_date + v_time) at time zone v_tz;
  if v_start = r.starts_at and v_service = r.service_key and v_party = r.party then
    return app.reservation_detail_json(p_tenant, r.id, p_role, p_now) || jsonb_build_object('changed', false);
  end if;
  perform app.reservation_tables_lock(p_tenant, r.business_date);
  perform pg_advisory_xact_lock(hashtextextended('resv:' || p_tenant::text || ':' || to_char(v_date, 'YYYY-MM-DD') || ':' || v_service, 0));
  -- Staff may move inside the lead time, above the online maximum, and past the table fit; the other rules hold.
  -- A booking that keeps its start and service (only the party changes) stays valid in a service closed later.
  v_reason := app.reservation_slot_reason(p_tenant, v_date, v_service, v_time, v_party, p_now, array['lead', 'party', 'no_fit']
    || case when v_start = r.starts_at and v_service = r.service_key then array['service_closed'] else '{}'::text[] end, r.id);
  if v_reason is null and v_start <= p_now then
    v_reason := 'lead';
  end if;
  if v_reason is not null then
    raise exception 'slot_unavailable' using errcode = 'P0001', detail = jsonb_build_object('reason', v_reason)::text;
  end if;
  v_stay := (app.reservation_settings_row(p_tenant) ->> 'stay_minutes')::integer;
  update public.reservation
     set business_date = app.business_date(p_tenant, v_start), service_key = v_service, starts_at = v_start, ends_at = v_start + make_interval(mins => v_stay),
         party = v_party, updated_at = p_now
   where tenant_id = p_tenant and id = r.id;
  perform app.reservation_release_tables(p_tenant, r.id, p_user, p_now);
  perform app.reservation_event(p_tenant, r.id, 'moved',
    jsonb_build_object('from', jsonb_build_object('startsAt', r.starts_at, 'serviceKey', r.service_key, 'party', r.party),
                       'to', jsonb_build_object('startsAt', v_start, 'serviceKey', v_service, 'party', v_party)), p_user, p_now);
  return app.reservation_detail_json(p_tenant, r.id, p_role, p_now) || jsonb_build_object('changed', true);
end
$$;

create or replace function app.reservations_day_json(p_tenant uuid, p_role text, p_date date, p_now timestamptz) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_labels jsonb := app.service_labels(p_tenant, p_now);
  v_today date := app.business_date(p_tenant, p_now);
  v_last date;
  v_closures jsonb;
begin
  -- The window of plan 3.4: 62 days back up to the tenant's booking horizon ahead, on the business calendar, widened to the latest booking that is not finished (a staff booking is not bound
  -- by the horizon, and the owner may lower it later), so that no live booking is unlistable. Anything else is date_invalid.
  v_last := greatest(v_today + (app.reservation_settings_row(p_tenant) ->> 'horizon_days')::integer,
    (select max(r.business_date) from public.reservation r where r.tenant_id = p_tenant and r.status in ('pending', 'accepted', 'arrived')));
  if p_date < v_today - 62 or p_date > v_last then
    raise exception 'date_invalid' using errcode = 'P0001';
  end if;
  -- The services closed to online booking, from the day read or today on; the key is sent only when there is one.
  v_closures := (select jsonb_agg(e order by o) from jsonb_array_elements(app.reservation_settings_row(p_tenant) -> 'closed_services') with ordinality t(e, o)
                  where (e ->> 'date')::date >= least(p_date, v_today));
  return case when v_closures is null then '{}'::jsonb else jsonb_build_object('closedServices', v_closures) end
         || jsonb_build_object('businessDate', p_date, 'services', coalesce((
    with res as (
      select r.id, r.service_key, r.party, r.starts_at, x.j
        from public.reservation r
       cross join lateral (select app.reservation_row_json(p_tenant, r.id, p_role, p_now) as j) x
       where r.tenant_id = p_tenant and r.business_date = p_date),
    cur as (
      select w ->> 'key' as key, w ->> 'name' as name, w ->> 'startsAt' as s, w ->> 'endsAt' as e, (w ->> 'position')::integer as pos
        from jsonb_array_elements(app.service_windows(app.service_periods_at(p_tenant, p_now), app.business_day_cutoff(p_tenant))) w),
    keys as (
      select c.key, c.name, c.s, c.e, c.pos from cur c
      union all
      select d.service_key, coalesce(v_labels -> d.service_key ->> 'name', d.service_key), null, null, 1000
        from (select distinct res.service_key from res where res.service_key not in (select cur.key from cur)) d)
    select jsonb_agg(jsonb_build_object(
             'key', k.key, 'name', k.name, 'startsAt', to_jsonb(k.s), 'endsAt', to_jsonb(k.e),
             'counts', jsonb_build_object(
               'reservations', (select count(*) from res where res.service_key = k.key and res.j ->> 'status' in ('pending', 'accepted', 'arrived', 'seated')),
               'covers', (select coalesce(sum(res.party), 0) from res where res.service_key = k.key and res.j ->> 'status' in ('pending', 'accepted', 'arrived', 'seated')),
               'pending', (select count(*) from res where res.service_key = k.key and res.j ->> 'status' = 'pending')),
             'reservations', coalesce((select jsonb_agg(res.j order by res.starts_at, res.id) from res where res.service_key = k.key), '[]'::jsonb))
           order by k.pos, k.key)
      from keys k), '[]'::jsonb));
end
$$;

-- Why Claude may not book this (valid) body: 'closed' (the whole day), 'service_closed', or null. The day is the business date, the one disponibilita answers for: 00:30 on
-- 1 January is the dinner of 31 December.
create function app.connector_booking_closure(p_tenant uuid, p_body jsonb) returns text
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_reason text;
begin
  v_reason := app.reservation_slot_reason(p_tenant,
    app.business_date(p_tenant, ((p_body ->> 'date')::date + (p_body ->> 'time')::time) at time zone (select t.timezone from public.tenant t where t.id = p_tenant)),
    p_body ->> 'serviceKey', time '00:00', 1, clock_timestamp(), null, null);
  return case when v_reason in ('closed', 'service_closed') then v_reason end;
end
$$;
revoke all on function app.connector_booking_closure(uuid, jsonb) from public, anon, authenticated, service_role;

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
  v_closure text;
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
  v_closure := app.connector_booking_closure(g.tenant_id, v_body);
  if v_closure is not null then
    return jsonb_build_object('ok', false, 'code', v_closure);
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
  v_closure text;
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

  -- A day or service closed after the preview: refused before the token is used.
  v_closure := app.connector_booking_closure(g.tenant_id, v_body);
  if v_closure is not null then
    return jsonb_build_object('ok', false, 'code', v_closure);
  end if;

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

create or replace function app.connector_dispatch(p_tool text, p_args jsonb) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  a jsonb;
  v_tenant uuid := app.tenant_id();
  v_settings jsonb;
  v_date date;
  v_party integer;
  v_online jsonb;
begin
  if v_tenant is null then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  case p_tool
    when 'costi_contesto' then
      a := app.connector_args(p_args, '{}');
      v_settings := public.tenant_settings();
      return jsonb_build_object('timeZone', v_settings -> 'timeZone', 'locale', v_settings -> 'locale', 'currency', v_settings -> 'currency',
                                'businessDate', public.business_date_of(clock_timestamp()), 'role', app.role());
    when 'oggi_riepilogo' then
      a := app.connector_args(p_args, '{}');
      return public.dashboard_summary();
    when 'kpi_periodo' then
      a := app.connector_args(p_args, '{period,date,from,to}');
      return public.kpi_report(a ->> 'period', (a ->> 'date')::date, (a ->> 'from')::date, (a ->> 'to')::date);
    when 'vendite_articoli' then
      a := app.connector_args(p_args, '{period,date,from,to}');
      return public.kpi_items(a ->> 'period', (a ->> 'date')::date, (a ->> 'from')::date, (a ->> 'to')::date);
    when 'prenotazioni_coperti' then
      a := app.connector_args(p_args, '{date}');
      -- Numbers only by construction (the covers read gives counts per service); the filter keeps only those keys anyway.
      return (select jsonb_build_object('businessDate', r -> 'businessDate', 'services', coalesce((
                select jsonb_agg(jsonb_build_object('key', s -> 'key', 'name', s -> 'name', 'reservations', s -> 'reservations', 'covers', s -> 'covers'))
                  from jsonb_array_elements(r -> 'services') s), '[]'::jsonb))
                from (select public.reservations_covers((a ->> 'date')::date) as r) x);
    when 'lista_spinta' then
      a := app.connector_args(p_args, '{}');
      return public.push_list();
    when 'magazzino' then
      a := app.connector_args(p_args, '{locationId}');
      return (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.stock_on_hand((a ->> 'locationId')::uuid) t);
    when 'costi_piatti' then
      a := app.connector_args(p_args, '{at}');
      return (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.plate_costs((a ->> 'at')::date) t);
    when 'costi_ingredienti' then
      a := app.connector_args(p_args, '{at}');
      return (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.ingredient_costs((a ->> 'at')::date) t);
    when 'fornitori' then
      a := app.connector_args(p_args, '{active}');
      return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'vatNumber', s.vat_number, 'paymentTermsDays', s.payment_terms_days,
                                                           'isActive', s.is_active) order by s.name, s.id)
                         from public.supplier s
                        where s.tenant_id = v_tenant and (a -> 'active' is null or s.is_active = (a ->> 'active')::boolean)), '[]'::jsonb);
    when 'estratto_fornitore' then
      a := app.connector_args(p_args, '{supplierId}');
      if a ->> 'supplierId' is null then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
      return public.supplier_statement((a ->> 'supplierId')::uuid);
    when 'fatture' then
      a := app.connector_args(p_args, '{id,status,from,to}');
      if a ->> 'id' is not null then
        return (select jsonb_build_object(
                  'id', i.id, 'supplierId', i.supplier_id, 'supplierName', i.supplier_name, 'number', i.number, 'date', i.invoice_date, 'status', i.status,
                  'dueDate', i.due_date, 'netTotal', i.net_total, 'vatTotal', i.vat_total, 'grossTotal', i.gross_total,
                  'lines', coalesce((select jsonb_agg(jsonb_build_object('description', l.raw_description, 'qty', l.qty, 'unit', coalesce(l.unit::text, l.unit_raw),
                                                                         'unitPrice', l.unit_price, 'amount', l.line_amount, 'vatRate', l.vat_rate,
                                                                         'ingredientId', l.ingredient_id) order by l.position, l.sub_position nulls first)
                                       from public.invoice_line l where l.invoice_id = i.id and l.tenant_id = v_tenant and l.superseded_at is null), '[]'::jsonb))
                  from public.invoice i where i.id = (a ->> 'id')::uuid and i.tenant_id = v_tenant);
      end if;
      return coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'supplierId', i.supplier_id, 'supplierName', i.supplier_name, 'number', i.number,
                                                           'date', i.invoice_date, 'status', i.status, 'dueDate', i.due_date, 'netTotal', i.net_total,
                                                           'vatTotal', i.vat_total, 'grossTotal', i.gross_total) order by i.invoice_date desc nulls last, i.id)
                         from (select * from public.invoice i
                                where i.tenant_id = v_tenant
                                  and (a ->> 'status' is null or i.status::text = a ->> 'status')
                                  and (a ->> 'from' is null or i.invoice_date >= (a ->> 'from')::date)
                                  and (a ->> 'to' is null or i.invoice_date <= (a ->> 'to')::date)
                                order by i.invoice_date desc nulls last, i.id limit 100) i), '[]'::jsonb);
    when 'scadenze' then
      a := app.connector_args(p_args, '{filter,supplierId,from,to}');
      return public.payable_list(coalesce(a ->> 'filter', 'unpaid'), (a ->> 'supplierId')::uuid, null, null, 50, (a ->> 'from')::date, (a ->> 'to')::date);
    when 'disponibilita' then
      a := app.connector_args(p_args, '{date,party}');
      v_date := (a ->> 'date')::date;
      v_party := (a ->> 'party')::integer;
      if v_date is null or v_party is null or v_party not between 1 and 99 then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
      -- Claude books as staff (crea_prenotazione runs the staff procedure, 20261124100550), so the availability is the STAFF one (lead V5, ADR-050 addendum 3):
      -- staff may book any time of a service of the version in force, on today or a later business date, whatever the online limits say. Each service gives
      -- its window, the bookings and covers already taken (counts only) and, for information, the slots the public page offers online right now.
      -- The online slots only while the public page takes bookings at all (the switch is checked by the page's routes, not by the slots read).
      v_online := case when coalesce((app.reservation_settings_row(v_tenant) ->> 'enabled')::boolean, false)
                       then app.reservation_slots_json(v_tenant, v_date, v_party, clock_timestamp())
                       else jsonb_build_object('closed', true, 'services', '[]'::jsonb) end;
      return jsonb_build_object(
        'date', v_date, 'party', v_party, 'basis', 'staff',
        'bookable', v_date >= app.business_date(v_tenant, clock_timestamp())
                    and app.reservation_slot_reason(v_tenant, v_date, 'none', time '00:00', v_party, clock_timestamp(), null, null) is distinct from 'closed',
        'onlineClosed', coalesce((v_online ->> 'closed')::boolean, false),
        'services', coalesce((
          select jsonb_agg(jsonb_build_object(
                   'key', w ->> 'key', 'name', w ->> 'name', 'from', w ->> 'startsAt', 'until', w ->> 'endsAt',
                   'reservations', (select count(*)::integer from public.reservation r
                                     where r.tenant_id = v_tenant and r.business_date = v_date and r.service_key = w ->> 'key'
                                       and r.status in ('accepted', 'arrived', 'seated')),
                   'covers', (select coalesce(sum(r.party), 0)::integer from public.reservation r
                               where r.tenant_id = v_tenant and r.business_date = v_date and r.service_key = w ->> 'key'
                                 and r.status in ('accepted', 'arrived', 'seated')),
                   'onlineSlots', coalesce((select o -> 'slots' from jsonb_array_elements(v_online -> 'services') o where o ->> 'key' = w ->> 'key'), '[]'::jsonb))
                   || case when app.reservation_slot_reason(v_tenant, v_date, w ->> 'key', time '00:00', v_party, clock_timestamp(), null, null) = 'service_closed'
                           then '{"closed": true}'::jsonb else '{}'::jsonb end
                 order by (w ->> 'position')::integer)
            from jsonb_array_elements(app.service_windows(app.service_periods_at(v_tenant, clock_timestamp()), app.business_day_cutoff(v_tenant))) w),
          '[]'::jsonb));
    when 'ricette' then
      return app.connector_ricette(p_args);
    when 'fattura_dettaglio' then
      return app.connector_invoice_detail(p_args);
    else
      raise exception 'invalid_request' using errcode = '22023';
  end case;
end
$$;
