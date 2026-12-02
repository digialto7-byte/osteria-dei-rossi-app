-- Web push for new reservations (docs/plans/2026-12-02-web-push-reservations.md §3; ADR-051): the subscriptions, the outbox and its deliveries, the trigger that
-- fills them in the reservation's own transaction, the claim and finish of the cron route, and the pg_cron job that wakes it.
--
--   public.push_subscription     one row per venue, browser and person (owner or admin). The person reads their own rows (RLS); writes only through
--                                push_subscribe / push_unsubscribe. Not in the demo purge list (a device setting, like tenant_vat_rate): pgTAP 194 names it,
--                                and the foreign key to the user cascades, so a purge that deletes a demo user also deletes that user's rows.
--   public.push_outbox           one row per event (a new reservation): kind, business date, the person who created it (never notified). Nothing personal.
--   public.push_delivery         one row per outbox row and subscription (unique pair: a send is idempotent). queued | sending | sent | failed | skipped.
--   app.push_enqueue_reservation the AFTER INSERT trigger on public.reservation_event (the booking's first event): an online request ('requested' ->
--                                'reservation.request') or a staff / Claude booking ('created_by_staff' -> 'reservation.new'); deliveries for every
--                                subscription of an active owner or admin of the venue but the creator (the event's created_by: null on the public path,
--                                the member of the grant for Claude). A booking that rolls back (the connector's
--                                prepare dry run) rolls its rows back with it.
--   app.push_due / app.push_claim_at / app.push_finish_at   as reservation_mail_*: SKIP LOCKED, a lease of 120 s, retries after 1, 5 and 15 minutes, at
--                                most 4 attempts. The claim checks the role again (a person no longer owner or admin is skipped) and deletes outbox rows
--                                older than 7 days. finish: sent | gone (404/410: the subscription is deleted, its deliveries cascade) | rejected (a 4xx
--                                a retry cannot fix) | retry. public.push_claim / public.push_finish: service_role only (the cron route).
--   audit                        app_user.push_subscribed and app_user.push_unsubscribed, after {"host": endpoint host}: the endpoint itself is a capability.
-- pg_cron runs web-push every minute and calls the route only when a delivery is due. Errors carry codes only.

alter table app.job_run drop constraint job_run_job_check;
alter table app.job_run
  add constraint job_run_job_check check (job in ('extract', 'alert-rules', 'auth-purge', 'ledger-invariants', 'kpi-rollup', 'reservation-mail', 'reservation-retention',
                                                    'mfa-failure-retention', 'web-push'));

alter table public.audit_event drop constraint audit_event_action_check;
alter table public.audit_event
  add constraint audit_event_action_check
    check (action in ('invoice.approved', 'invoice.rejected', 'invoice.duplicate_cleared', 'ingredient.allergens_confirmed',
                      'recipe.deactivated', 'recipe.reactivated', 'tenant.settings_changed', 'payable.status_changed',
                      'payable.payment_reversed', 'app_user.created', 'app_user.updated', 'app_user.deactivated', 'app_user.reactivated',
                      'app_user.pin_set', 'device_enrolment.created', 'venue_device.enrolled', 'venue_device.revoked',
                      'venue_device.unlocked', 'count_session.closed', 'count_session.cancelled', 'ingredient.critical_changed',
                      'staff_meal_rule.created', 'staff_meal_rule.updated', 'ingredient.rules_changed', 'supplier.delivery_changed',
                      'recipe.rules_changed', 'menu_item.created', 'menu_item.updated', 'dining_table.created', 'dining_table.updated',
                      'table_session.covers_changed', 'sale_settings.changed', 'tenant.demo_data_loaded', 'tenant.demo_data_removed',
                      'reservation_settings.changed', 'app_user.mfa_enrolled', 'app_user.mfa_unenrolled', 'app_user.mfa_reset',
                      'app_user.mfa_reset_failed', 'app_user.pin_set_failed', 'tenant.mfa_enforcement_changed', 'app_user.mfa_locked',
                      'invoice.imported_xml', 'invoice.replaced_by_xml', 'stock.opening_posted', 'stock.opening_reversed',
                      'tenant.connector_enabled', 'tenant.connector_disabled', 'connector_grant.created', 'connector_grant.revoked',
                      'reservation.created_by_connector', 'ingredient.cost_basis_changed', 'ingredient.manual_price_set',
                      'ingredient.created_by_connector', 'ingredient.cost_set_by_connector', 'recipe.created_by_connector',
                      'recipe.versioned_by_connector', 'app_user.push_subscribed', 'app_user.push_unsubscribed'));

-- ---------------------------------------------------------------------------------------------------------------------
-- Tables
create table public.push_subscription (
  tenant_id uuid not null references public.tenant (id),
  id uuid not null default gen_random_uuid(),
  app_user_id uuid not null,
  endpoint text not null constraint push_subscription_endpoint_check check (length(endpoint) between 20 and 1024),
  p256dh text not null constraint push_subscription_p256dh_check check (p256dh ~ '^B[A-Za-z0-9_-]{86}$'),
  auth text not null constraint push_subscription_auth_check check (auth ~ '^[A-Za-z0-9_-]{22}$'),
  user_agent text constraint push_subscription_user_agent_check check (length(user_agent) <= 200),
  created_at timestamptz not null default clock_timestamp(),
  last_ok_at timestamptz,
  failed_at timestamptz,
  fail_count integer not null default 0,
  primary key (tenant_id, id),
  constraint push_subscription_endpoint_key unique (tenant_id, endpoint),
  constraint push_subscription_user_fkey foreign key (tenant_id, app_user_id) references public.app_user (tenant_id, id) on delete cascade
);
create index push_subscription_user_idx on public.push_subscription (tenant_id, app_user_id);

create table public.push_outbox (
  tenant_id uuid not null references public.tenant (id),
  id uuid not null default gen_random_uuid(),
  kind text not null check (kind in ('reservation.request', 'reservation.new')),
  business_date date not null,
  exclude_user uuid,
  created_at timestamptz not null default clock_timestamp(),
  primary key (tenant_id, id)
);
create index push_outbox_created_idx on public.push_outbox (created_at);

create table public.push_delivery (
  tenant_id uuid not null,
  id uuid not null default gen_random_uuid(),
  outbox_id uuid not null,
  subscription_id uuid not null,
  status text not null default 'queued' check (status in ('queued', 'sending', 'sent', 'failed', 'skipped')),
  attempts smallint not null default 0,
  next_attempt_at timestamptz not null default clock_timestamp(),
  lease_until timestamptz,
  sent_at timestamptz,
  error_code text check (error_code ~ '^[a-z0-9_]{1,40}$'),
  primary key (tenant_id, id),
  constraint push_delivery_pair_key unique (outbox_id, subscription_id),
  constraint push_delivery_outbox_fkey foreign key (tenant_id, outbox_id) references public.push_outbox (tenant_id, id) on delete cascade,
  constraint push_delivery_subscription_fkey foreign key (tenant_id, subscription_id) references public.push_subscription (tenant_id, id) on delete cascade
);
create index push_delivery_due_idx on public.push_delivery (next_attempt_at) where status in ('queued', 'failed', 'sending');
-- finish looks a row up by id alone (the route knows no tenant).
create index push_delivery_id_idx on public.push_delivery (id);

-- RLS: a person reads their own subscriptions; nobody reads the outbox or the deliveries through the API. No write grant anywhere.
alter table public.push_subscription enable row level security;
alter table public.push_outbox enable row level security;
alter table public.push_delivery enable row level security;
revoke all on public.push_subscription, public.push_outbox, public.push_delivery from anon, authenticated, service_role;
grant select on public.push_subscription to authenticated;
create policy push_subscription_select on public.push_subscription for select to authenticated
  using (tenant_id = app.tenant_id() and app_user_id = app.app_user_id());

-- ---------------------------------------------------------------------------------------------------------------------
-- Endpoint check: https on a known push service, no port, no user info. The cron route POSTs to it, so nothing else may get in (SSRF).
create function app.push_endpoint_ok(p_endpoint text) returns boolean
  language plpgsql
  immutable
  set search_path = ''
as $$
declare
  v_host text;
begin
  if p_endpoint is null or length(p_endpoint) not between 20 and 1024 or p_endpoint !~ '^https://[a-z0-9.-]+/[!-~]*$' then
    return false;
  end if;
  v_host := substring(p_endpoint from '^https://([a-z0-9.-]+)/');
  return v_host in ('fcm.googleapis.com', 'updates.push.services.mozilla.com')
      or (v_host ~ '^[a-z0-9-]+(\.[a-z0-9-]+)*\.push\.apple\.com$' and right(v_host, 15) = '.push.apple.com')
      or (v_host ~ '^[a-z0-9-]+(\.[a-z0-9-]+)*\.notify\.windows\.com$' and right(v_host, 19) = '.notify.windows.com');
end
$$;

-- At most this many subscriptions per person and venue (browsers and devices).
create function app.push_max_subscriptions() returns integer language sql immutable set search_path = '' as $$ select 10 $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Subscribe and unsubscribe (the settings card, PR B). Owner or admin, first. The body is {endpoint, keys: {p256dh, auth}, userAgent?}, no other key.
create function public.push_subscribe(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_endpoint text;
  v_p256dh text;
  v_auth text;
  v_ua text;
  v_old public.push_subscription;
  v_id uuid;
begin
  if app.role() is null or app.role() not in ('owner', 'admin') then
    raise exception 'permission denied: push notifications need owner or admin' using errcode = '42501';
  end if;
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  if v_tenant is null or v_user is null then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  if p_body is null or jsonb_typeof(p_body) <> 'object'
     or exists (select 1 from jsonb_object_keys(p_body) k where k not in ('endpoint', 'keys', 'userAgent'))
     or jsonb_typeof(p_body -> 'endpoint') is distinct from 'string'
     or jsonb_typeof(p_body -> 'keys') is distinct from 'object'
     or exists (select 1 from jsonb_object_keys(p_body -> 'keys') k where k not in ('p256dh', 'auth'))
     or jsonb_typeof(p_body #> '{keys,p256dh}') is distinct from 'string'
     or jsonb_typeof(p_body #> '{keys,auth}') is distinct from 'string'
     or (p_body ? 'userAgent' and jsonb_typeof(p_body -> 'userAgent') not in ('string', 'null')) then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_endpoint := p_body ->> 'endpoint';
  v_p256dh := p_body #>> '{keys,p256dh}';
  v_auth := p_body #>> '{keys,auth}';
  if not app.push_endpoint_ok(v_endpoint) then
    raise exception 'endpoint_invalid' using errcode = '22023';
  end if;
  if v_p256dh !~ '^B[A-Za-z0-9_-]{86}$' or v_auth !~ '^[A-Za-z0-9_-]{22}$' then
    raise exception 'keys_invalid' using errcode = '22023';
  end if;
  v_ua := nullif(left(btrim(regexp_replace(coalesce(p_body ->> 'userAgent', ''), '[[:cntrl:]]', '', 'g')), 200), '');

  select s.* into v_old from public.push_subscription s where s.tenant_id = v_tenant and s.endpoint = v_endpoint for update;
  if found then
    -- The same browser again: new keys and agent, the failures cleared. A browser that changed hands moves to the new person (audited), within their cap,
    -- and its queued deliveries are dropped (they were meant for the previous person; one could be the new person's own booking).
    if v_old.app_user_id <> v_user then
      if (select count(*) from public.push_subscription s where s.tenant_id = v_tenant and s.app_user_id = v_user) >= app.push_max_subscriptions() then
        raise exception 'too_many_subscriptions' using errcode = 'P0001';
      end if;
      delete from public.push_delivery where tenant_id = v_tenant and subscription_id = v_old.id and status in ('queued', 'failed', 'sending');
    end if;
    update public.push_subscription
       set app_user_id = v_user, p256dh = v_p256dh, auth = v_auth, user_agent = v_ua, failed_at = null, fail_count = 0
     where tenant_id = v_tenant and id = v_old.id;
    if v_old.app_user_id <> v_user then
      insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
        values (v_tenant, 'app_user', v_user, 'app_user.push_subscribed',
                jsonb_build_object('host', substring(v_endpoint from '^https://([a-z0-9.-]+)/'), 'moved', true), v_user);
    end if;
    return jsonb_build_object('id', v_old.id, 'created', false);
  end if;

  if (select count(*) from public.push_subscription s where s.tenant_id = v_tenant and s.app_user_id = v_user) >= app.push_max_subscriptions() then
    raise exception 'too_many_subscriptions' using errcode = 'P0001';
  end if;
  -- Two first subscribes of the same browser at once: the second finds the row taken and answers as a repeat.
  insert into public.push_subscription (tenant_id, app_user_id, endpoint, p256dh, auth, user_agent)
    values (v_tenant, v_user, v_endpoint, v_p256dh, v_auth, v_ua)
    on conflict on constraint push_subscription_endpoint_key do nothing
    returning id into v_id;
  if v_id is null then
    return jsonb_build_object('id', (select s.id from public.push_subscription s where s.tenant_id = v_tenant and s.endpoint = v_endpoint), 'created', false);
  end if;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'app_user', v_user, 'app_user.push_subscribed',
            jsonb_build_object('host', substring(v_endpoint from '^https://([a-z0-9.-]+)/')), v_user);
  return jsonb_build_object('id', v_id, 'created', true);
end
$$;

-- Removes the caller's own subscription for this endpoint (any role, on purpose: a person demoted since may still remove their own device). Unknown endpoint: removed false.
create function public.push_unsubscribe(p_endpoint text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
begin
  v_user := app.app_user_id();
  v_tenant := app.tenant_id();
  if v_user is null or v_tenant is null then
    raise exception 'permission denied' using errcode = '42501';
  end if;
  if p_endpoint is null or length(p_endpoint) > 1024 then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  delete from public.push_subscription where tenant_id = v_tenant and app_user_id = v_user and endpoint = p_endpoint;
  if not found then
    return jsonb_build_object('removed', false);
  end if;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'app_user', v_user, 'app_user.push_unsubscribed',
            jsonb_build_object('host', substring(p_endpoint from '^https://([a-z0-9.-]+)/')), v_user);
  return jsonb_build_object('removed', true);
end
$$;

-- ---------------------------------------------------------------------------------------------------------------------
-- The trigger: one outbox row and its deliveries, in the reservation's own transaction. It fires on the reservation's first event, which every create path
-- writes right after the reservation: 'requested' (the public request, no person) or 'created_by_staff' (staff, and Claude as the member of the grant). The
-- event's created_by is the person who made the booking, so they are never told; reading it from the event rather than the session works the same on every path.
create function app.push_enqueue_reservation() returns trigger
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_exclude uuid := new.created_by;
  v_date date;
  v_outbox uuid;
begin
  if new.kind not in ('requested', 'created_by_staff') then
    return null;
  end if;
  if not exists (
       select 1 from public.push_subscription s
         join public.app_user u on u.tenant_id = s.tenant_id and u.id = s.app_user_id
        where s.tenant_id = new.tenant_id and u.is_active and u.role in ('owner', 'admin') and s.app_user_id is distinct from v_exclude) then
    return null;
  end if;
  select r.business_date into v_date from public.reservation r where r.tenant_id = new.tenant_id and r.id = new.reservation_id;
  insert into public.push_outbox (tenant_id, kind, business_date, exclude_user)
    values (new.tenant_id, case when new.kind = 'requested' then 'reservation.request' else 'reservation.new' end, v_date, v_exclude)
    returning id into v_outbox;
  insert into public.push_delivery (tenant_id, outbox_id, subscription_id)
    select s.tenant_id, v_outbox, s.id
      from public.push_subscription s
      join public.app_user u on u.tenant_id = s.tenant_id and u.id = s.app_user_id
     where s.tenant_id = new.tenant_id and u.is_active and u.role in ('owner', 'admin') and s.app_user_id is distinct from v_exclude;
  return null;
end
$$;
create trigger reservation_event_push_enqueue
  after insert on public.reservation_event
  for each row execute function app.push_enqueue_reservation();

-- ---------------------------------------------------------------------------------------------------------------------
-- Claim and finish (the cron route).
create function app.push_due(p_now timestamptz default clock_timestamp()) returns boolean
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select exists (
    select 1
      from public.push_delivery d
     where (d.status in ('queued', 'failed') and d.attempts < 4 and d.error_code is distinct from 'rejected' and d.next_attempt_at <= p_now)
        or (d.status = 'sending' and d.lease_until <= p_now))
$$;

create function app.push_claim_at(p_limit integer, p_now timestamptz) returns jsonb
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
     where (x.status in ('queued', 'failed') and x.attempts < 4 and x.error_code is distinct from 'rejected' and x.next_attempt_at <= p_now)
        or (x.status = 'sending' and x.lease_until <= p_now)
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

-- p_outcome: sent | gone | rejected | retry. Only a sending row changes; any other answers changed false. The error code must be a plain code, else 'error'.
create function app.push_finish_at(p_id uuid, p_outcome text, p_error text, p_now timestamptz) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  d public.push_delivery;
  v_code text;
  v_backoff integer[] := array[1, 5, 15];
begin
  if p_outcome is null or p_outcome not in ('sent', 'gone', 'rejected', 'retry') then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  select x.* into d from public.push_delivery x where x.id = p_id for update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if d.status <> 'sending' then
    return jsonb_build_object('status', d.status, 'changed', false);
  end if;
  if p_outcome = 'sent' then
    update public.push_delivery set status = 'sent', sent_at = p_now, lease_until = null, error_code = null where tenant_id = d.tenant_id and id = d.id;
    update public.push_subscription set last_ok_at = p_now, failed_at = null, fail_count = 0 where tenant_id = d.tenant_id and id = d.subscription_id;
    return jsonb_build_object('status', 'sent', 'changed', true);
  end if;
  if p_outcome = 'gone' then
    -- 404 / 410 from the push service: the browser dropped the subscription. Delete it (its deliveries cascade).
    delete from public.push_subscription where tenant_id = d.tenant_id and id = d.subscription_id;
    return jsonb_build_object('status', 'gone', 'changed', true);
  end if;
  v_code := case when p_outcome = 'rejected' then 'rejected' when p_error ~ '^[a-z0-9_]{1,40}$' and p_error <> 'rejected' then p_error else 'error' end;
  update public.push_delivery
     set status = 'failed', lease_until = null, error_code = v_code,
         next_attempt_at = case when v_code = 'rejected' or d.attempts >= 4 then d.next_attempt_at
                                else p_now + make_interval(mins => v_backoff[least(greatest(d.attempts, 1), 3)]) end
   where tenant_id = d.tenant_id and id = d.id;
  update public.push_subscription set failed_at = p_now, fail_count = fail_count + 1 where tenant_id = d.tenant_id and id = d.subscription_id;
  return jsonb_build_object('status', 'failed', 'changed', true);
end
$$;

create function public.push_claim(p_limit integer) returns jsonb
  language sql
  volatile
  security definer
  set search_path = ''
as $$
  select app.push_claim_at(p_limit, clock_timestamp())
$$;

create function public.push_finish(p_id uuid, p_outcome text, p_error text) returns jsonb
  language sql
  volatile
  security definer
  set search_path = ''
as $$
  select app.push_finish_at(p_id, p_outcome, p_error, clock_timestamp())
$$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Grants
revoke all on function app.push_endpoint_ok(text), app.push_max_subscriptions(), app.push_enqueue_reservation(), app.push_due(timestamptz),
  app.push_claim_at(integer, timestamptz), app.push_finish_at(uuid, text, text, timestamptz) from public, anon, authenticated, service_role;
revoke all on function public.push_subscribe(jsonb), public.push_unsubscribe(text), public.push_claim(integer), public.push_finish(uuid, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.push_subscribe(jsonb), public.push_unsubscribe(text) to authenticated;
grant execute on function public.push_claim(integer), public.push_finish(uuid, text, text) to service_role;

-- ---------------------------------------------------------------------------------------------------------------------
-- The demo purge list: the outbox and its deliveries are operational data (they exist only with reservations); the subscriptions are not (see above).
create or replace function app.demo_purge_tables() returns text[]
  language sql immutable
  set search_path = ''
as $$
  select array[
    -- alerts and audit
    'alert', 'audit_event',
    -- staff meals and batches
    'staff_meal_confirmation', 'staff_meal_rule', 'batch_cost', 'batch_movement', 'batch_input', 'batch',
    -- counts and stock
    'count_line', 'count_session', 'stock_movement', 'raw_lot',
    -- opening stock: the draft and the operations (they point at locations, ingredients and users only)
    'opening_draft_line', 'stock_opening',
    -- prices, payables and invoices (P2-7: the VAT summary rows of an XML invoice point at it, so they go right before it)
    'price_history', 'payable', 'invoice_duplicate_decision', 'invoice_line', 'invoice_vat_summary', 'invoice',
    -- cost settings
    'ingredient_cost_basis', 'fixed_cost_period',
    -- M17/M18/M19/M20 tables and menu: the record of the offline operations first (it points at the users only), the frozen cost of a
    -- sent line and the order lines before the sessions and menu items they point at (the cost row also points at a recipe),
    -- sessions before tables, prices before items, items before the recipe keys; comanda per uscita: the calls (they point at the
    -- sessions and the users only) right before the kitchen events
    'applied_op', 'uscita_call', 'kitchen_event', 'order_line_cost', 'order_line',
    -- web push (ADR-051): the deliveries and the outbox (they point at the tenant and the subscriptions only)
    'push_delivery', 'push_outbox',
    -- reservations: the e-mail outbox, the ledger, the assignments and the contact before the reservation; all before the sessions, tables and groups they point at
    'reservation_email', 'reservation_event', 'reservation_table', 'reservation_contact', 'reservation',
    'service_override', 'table_session',
    -- reservations: group members, groups and bookable flags before the tables they point at
    'table_group_member', 'table_group', 'dining_table_booking',
    'dining_table', 'sale_settings', 'menu_push', 'menu_item_price', 'menu_item',
    -- recipes
    'recipe_price', 'recipe_line', 'recipe', 'recipe_key',
    -- master data
    'supplier_item', 'supplier', 'ingredient', 'location', 'cost_centre',
    -- staff login; venue_device and device_enrolment reference each other (deleted together)
    'staff_session', 'auth_attempt', 'venue_device', 'device_enrolment',
    -- M21: the register entries of the end of the day (they point at the users only)
    'day_close',
    -- M22: the frozen daily sales facts (tenant only) and the weekly dashboard opens (they point at the users)
    'daily_kpi', 'dashboard_open',
    -- M25c: the saved service periods (they point at the users only); reservations: the settings (the users only)
    'service_schedule', 'reservation_settings',
    -- MCP connector (step 4): the consent grants and the switch events point at the users and the tenant only (review of PR 1: a demo owner's
    -- switch or grant must not block the reset)
    'connector_grant', 'tenant_connector_event',
    -- last: the demo users. 'tenant' is listed because it carries a tenant_id (pgTAP 194), but the reset never deletes it
    'app_user', 'tenant'
  ]::text[]
$$;

-- ---------------------------------------------------------------------------------------------------------------------
select cron.schedule(
  'web-push',
  '* * * * *',
  $job$select app.call_cron_route('/api/cron/push') where app.push_due()$job$);
