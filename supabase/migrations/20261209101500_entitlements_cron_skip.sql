-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §3 point 3, SP5 test 7): the cron jobs skip a tenant whose feature is off, ONLY while that tenant is in
-- enforce (in observe nothing is skipped and nothing is logged: the jobs are not a tenant's request). ledger-invariants, kpi-rollup, retention and purge
-- jobs are not touched: integrity and housekeeping run for every tenant.
--   app.feature_skipped(t, key)         enforce and the feature is off: the one test the jobs below share
--   public.feature_skipped(t, key)      the same for the invoker-rights extraction_claim (service_role only; app stays closed to it)
--   app.alert_rules_body                skips the tenant's whole loop turn when alerts is off (alert-rules job)
--   app.reservation_mail_claim_at       leaves a skipped tenant's queued mails where they are (reservations)
--   app.reservation_mail_due           the wake for the job, the same
--   app.push_claim_at, app.push_due     the same for web push, which delivers new reservations (reservations)
--   public.extraction_claim             leaves a skipped tenant's received invoices waiting (invoices.extraction)
-- Each function below is the body of the newest migration that defines it, with the lines marked `SP5` added; a skipped tenant's rows stay as they are, so
-- switching the feature back on resumes them.
create function app.feature_skipped(p_tenant uuid, p_key text) returns boolean
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select app.entitlement_mode(p_tenant) = 'enforce' and not app.feature_enabled(p_tenant, p_key)
$$;
revoke all on function app.feature_skipped(uuid, text) from public, anon, authenticated, service_role;

create function public.feature_skipped(p_tenant uuid, p_key text) returns boolean
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select app.feature_skipped(p_tenant, p_key)
$$;
revoke all on function public.feature_skipped(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.feature_skipped(uuid, text) to service_role;

-- app.alert_rules_body, from 20261030100800_alert_rules_body_m16.sql.
create or replace function app.alert_rules_body(p_at timestamptz) returns integer
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_items integer := 0;
  t record;
begin
  for t in select id from public.tenant order by id loop
    if app.feature_skipped(t.id, 'alerts') then continue; end if; -- SP5
    begin
      v_items := v_items + app.payable_reminder_rule(t.id, p_at);
    exception when others then
      perform app.record_alert_refusal(t.id, null, 'tenant', t.id, 'payable_reminders', 'rule_failed', sqlstate);
    end;
    begin
      v_items := v_items + app.payables_digest_rule(t.id, p_at);
    exception when others then
      perform app.record_alert_refusal(t.id, null, 'tenant', t.id, 'payables_digest', 'rule_failed', sqlstate);
    end;
    begin
      v_items := v_items + app.prep_rule(t.id, p_at);
    exception when others then
      perform app.record_alert_refusal(t.id, null, 'tenant', t.id, 'prep_rules', 'rule_failed', sqlstate);
    end;
    begin
      v_items := v_items + app.purchase_rule(t.id, p_at);
    exception when others then
      perform app.record_alert_refusal(t.id, null, 'tenant', t.id, 'purchase_rules', 'rule_failed', sqlstate);
    end;
    begin
      v_items := v_items + app.expiry_rule(t.id, p_at);
    exception when others then
      perform app.record_alert_refusal(t.id, null, 'tenant', t.id, 'expiry_rules', 'rule_failed', sqlstate);
    end;
  end loop;
  return v_items;
end
$$;

-- app.reservation_mail_claim_at, from 20261128100200_reservation_mail.sql.
create or replace function app.reservation_mail_claim_at(p_limit integer, p_now timestamptz) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  e public.reservation_email;
  c public.reservation_contact;
  r public.reservation;
  v_cfg jsonb;
  v_tz text;
  v_name text;
  v_out jsonb := '[]'::jsonb;
begin
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  -- A lease that ran out at the attempt cap: nothing more is tried.
  update public.reservation_email x set status = 'failed', lease_until = null, error_code = 'lease_expired'
   where x.status = 'sending' and x.lease_until <= p_now and x.attempts >= 5;

  for e in
    select x.* from public.reservation_email x
     where ((x.status in ('queued', 'failed') and x.attempts < 5 and x.error_code is distinct from 'rejected' and x.next_attempt_at <= p_now)
        or (x.status = 'sending' and x.lease_until <= p_now))
       and not app.feature_skipped(x.tenant_id, 'reservations') -- SP5
     order by x.next_attempt_at, x.id
     limit p_limit
       for update skip locked
  loop
    select k.* into c from public.reservation_contact k where k.tenant_id = e.tenant_id and k.reservation_id = e.reservation_id;
    if not found or c.email is null then
      update public.reservation_email set status = 'skipped', lease_until = null, error_code = 'contact_gone' where tenant_id = e.tenant_id and id = e.id;
      continue;
    end if;
    select x.* into r from public.reservation x where x.tenant_id = e.tenant_id and x.id = e.reservation_id;
    v_cfg := app.reservation_settings_row(e.tenant_id);
    select t.timezone, t.name into v_tz, v_name from public.tenant t where t.id = e.tenant_id;
    update public.reservation_email set status = 'sending', lease_until = p_now + interval '120 seconds', attempts = attempts + 1
     where tenant_id = e.tenant_id and id = e.id;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', e.id,
      'kind', e.kind,
      'to', c.email,
      'locale', c.locale,
      'name', c.name,
      'venueName', v_name,
      'slug', v_cfg -> 'public_slug',
      'reservationId', e.reservation_id,
      'date', to_char(r.starts_at at time zone v_tz, 'YYYY-MM-DD'),
      'time', to_char(r.starts_at at time zone v_tz, 'HH24:MI'),
      'party', r.party,
      'serviceName', coalesce((select p ->> 'name' from jsonb_array_elements(app.service_periods_at(e.tenant_id, p_now)) p where p ->> 'key' = r.service_key), r.service_key),
      'cancelExp', case when e.kind = 'declined' then null
                        else extract(epoch from r.starts_at - make_interval(mins => (v_cfg ->> 'cancel_until_minutes')::integer))::bigint end));
  end loop;
  return v_out;
end
$$;

-- app.push_claim_at, from 20261209100000_web_push.sql.
create or replace function app.push_claim_at(p_limit integer, p_now timestamptz) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  d public.push_delivery;
  s public.push_subscription;
  o public.push_outbox;
  v_ok boolean;
  v_venue text;
  v_out jsonb := '[]'::jsonb;
begin
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  -- Retention: an event older than 7 days is never sent; its deliveries cascade.
  delete from public.push_outbox x where x.created_at < p_now - interval '7 days';
  -- A lease that ran out at the attempt cap: nothing more is tried.
  update public.push_delivery x set status = 'failed', lease_until = null, error_code = 'lease_expired'
   where x.status = 'sending' and x.lease_until <= p_now and x.attempts >= 4;

  for d in
    select x.* from public.push_delivery x
     where ((x.status in ('queued', 'failed') and x.attempts < 4 and x.error_code is distinct from 'rejected' and x.next_attempt_at <= p_now)
        or (x.status = 'sending' and x.lease_until <= p_now))
       and not app.feature_skipped(x.tenant_id, 'reservations') -- SP5
     order by x.next_attempt_at, x.id
     limit p_limit
       for update skip locked
  loop
    select k.* into s from public.push_subscription k where k.tenant_id = d.tenant_id and k.id = d.subscription_id;
    select exists (select 1 from public.app_user u where u.tenant_id = s.tenant_id and u.id = s.app_user_id and u.is_active and u.role in ('owner', 'admin'))
      into v_ok;
    if not v_ok then
      update public.push_delivery set status = 'skipped', lease_until = null, error_code = 'not_allowed' where tenant_id = d.tenant_id and id = d.id;
      continue;
    end if;
    select x.* into o from public.push_outbox x where x.tenant_id = d.tenant_id and x.id = d.outbox_id;
    select t.name into v_venue from public.tenant t where t.id = d.tenant_id;
    update public.push_delivery set status = 'sending', lease_until = p_now + interval '120 seconds', attempts = attempts + 1
     where tenant_id = d.tenant_id and id = d.id;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', d.id,
      'endpoint', s.endpoint,
      'p256dh', s.p256dh,
      'auth', s.auth,
      'topic', left(md5(o.tenant_id::text || '|' || o.kind || '|' || o.business_date::text), 32),
      'payload', jsonb_build_object('v', 1, 'type', o.kind, 'venue', v_venue,
                                    'url', '/prenotazioni?data=' || to_char(o.business_date, 'YYYY-MM-DD'))));
  end loop;
  return v_out;
end
$$;

-- app.push_due, from 20261209100000_web_push.sql.
create or replace function app.push_due(p_now timestamptz default clock_timestamp()) returns boolean
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select exists (
    select 1
      from public.push_delivery d
     where ((d.status in ('queued', 'failed') and d.attempts < 4 and d.error_code is distinct from 'rejected' and d.next_attempt_at <= p_now)
        or (d.status = 'sending' and d.lease_until <= p_now))
       and not app.feature_skipped(d.tenant_id, 'reservations')) -- SP5
$$;

-- public.extraction_claim, from 20261022120100_extraction_procedures.sql. Invoker rights as before, so it reads the helper through the service_role grant above.
create or replace function public.extraction_claim(p_lease_seconds int, p_max_attempts int)
  returns table (
    id uuid, tenant_id uuid, file_path text, file_mime text, claim_token uuid, attempts smallint)
  language plpgsql
  set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_stale timestamptz := now() - make_interval(secs => p_lease_seconds);
begin
  update public.invoice i
     set status = 'extraction_failed', extraction_error = 'lease_expired', claim_token = null
   where i.status = 'extracting' and i.extraction_started_at < v_stale
     and i.attempts >= p_max_attempts;

  select i.id into v_id
    from public.invoice i
   where ((i.status = 'received' and (i.next_attempt_at is null or i.next_attempt_at <= now()))
      or (i.status = 'extracting' and i.extraction_started_at < v_stale))
     and not public.feature_skipped(i.tenant_id, 'invoices.extraction') -- SP5
   order by i.created_at, i.id
   for update skip locked
   limit 1;
  if v_id is null then
    return;
  end if;

  return query
    update public.invoice i
       set status = 'extracting', attempts = i.attempts + 1, extraction_started_at = now(),
           next_attempt_at = null, claim_token = gen_random_uuid()
     where i.id = v_id
    returning i.id, i.tenant_id, i.file_path, i.file_mime, i.claim_token, i.attempts;
end
$$;

-- app.reservation_mail_due, from 20261128100200_reservation_mail.sql: the minute-by-minute wake no longer fires for a skipped tenant's mails.
create or replace function app.reservation_mail_due(p_now timestamptz default clock_timestamp()) returns boolean
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select exists (
    select 1
      from public.reservation_email e
     where ((e.status in ('queued', 'failed') and e.attempts < 5 and e.error_code is distinct from 'rejected' and e.next_attempt_at <= p_now)
        or (e.status = 'sending' and e.lease_until <= p_now))
       and not app.feature_skipped(e.tenant_id, 'reservations')) -- SP5
$$;
