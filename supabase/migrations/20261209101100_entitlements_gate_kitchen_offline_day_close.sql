-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1, §3 point 1, ADR-039): kitchen, apply_op (orders) and day_close.
-- Re-creates the kitchen, sync and day-close procedures (each of these modules requires orders, so apply_op also reaches the orders checks of its ops) with ONE added line each,
-- `perform app.require_feature('<key>', '<procedure>');` right after the existing role check. Every body is copied unchanged from the newest
-- migration that defines it (named in the comment above each); grants are kept by create or replace.

-- kitchen_mark_line (kitchen), from 20261206220500_uscita_kitchen.sql.
create or replace function public.kitchen_mark_line(p_line uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_done boolean;
  l public.order_line;
  v_at timestamptz;
  v_closed boolean;
  v_auto boolean := false;
  v_reopened boolean := false;
begin
  perform app.require_kitchen_marker();
  perform app.require_feature('kitchen', 'kitchen_mark_line');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  if p_line is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  perform app.menu_keys_ok(p_body, array['done'], array['done']);
  if jsonb_typeof(p_body -> 'done') is distinct from 'boolean' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_done := (p_body ->> 'done')::boolean;

  -- Found without a lock first: the key is needed to take the comanda lock, which must come before the line lock.
  select z.* into l from public.order_line z where z.tenant_id = v_tenant and z.id = p_line;
  if not found or l.fired_at is null then
    raise exception 'line_not_found' using errcode = 'P0002';
  end if;
  if exists (select 1 from public.table_session s where s.tenant_id = v_tenant and s.id = l.table_session_id and s.closed_at is not null) then
    raise exception 'session_closed' using errcode = 'P0001';
  end if;

  v_at := app.line_ticket_at(v_tenant, l);
  if v_at is null then
    -- No ticket: held, or voided while its uscita waited. A void in flight finishes first; a voided line is never a mark target.
    select z.* into l from public.order_line z where z.tenant_id = v_tenant and z.id = p_line for share;
    if l.voided_at is not null then
      return jsonb_build_object('changed', false, 'autoClosed', false, 'reopened', false,
                                'board', app.kitchen_board_json(v_tenant, clock_timestamp()));
    end if;
    raise exception 'line_held' using errcode = 'P0001';
  end if;

  perform app.kitchen_ticket_lock(v_tenant, l.table_session_id, v_at, l.uscita);
  -- Read again under the share lock: a void that was in flight has finished, and the row says so.
  select z.* into l from public.order_line z where z.tenant_id = v_tenant and z.id = p_line for share;

  if l.voided_at is not null or app.kitchen_line_done(v_tenant, l.id) = v_done then
    return jsonb_build_object('changed', false, 'autoClosed', false, 'reopened', false,
                              'board', app.kitchen_board_json(v_tenant, clock_timestamp()));
  end if;

  insert into public.kitchen_event (tenant_id, subject, action, cause, order_line_id, created_by)
    values (v_tenant, 'line', case when v_done then 'done' else 'undone' end, 'tap', l.id, v_user);

  select s.closed into v_closed from app.kitchen_ticket_state(v_tenant, l.table_session_id, v_at, l.uscita) s;
  if v_done and not v_closed and app.kitchen_ticket_open_lines(v_tenant, l.table_session_id, v_at, l.uscita) = 0 then
    insert into public.kitchen_event (tenant_id, subject, action, cause, table_session_id, fired_at, uscita, created_by)
      values (v_tenant, 'ticket', 'closed', 'auto', l.table_session_id, v_at, l.uscita, v_user);
    v_auto := true;
  elsif not v_done and v_closed then
    insert into public.kitchen_event (tenant_id, subject, action, cause, table_session_id, fired_at, uscita, created_by)
      values (v_tenant, 'ticket', 'reopened', 'auto', l.table_session_id, v_at, l.uscita, v_user);
    v_reopened := true;
  end if;

  return jsonb_build_object('changed', true, 'autoClosed', v_auto, 'reopened', v_reopened,
                            'board', app.kitchen_board_json(v_tenant, clock_timestamp()));
end
$$;

-- kitchen_set_ticket (kitchen), from 20261206220500_uscita_kitchen.sql.
create or replace function public.kitchen_set_ticket(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_closed boolean;
  k record;
  v_state boolean;
begin
  perform app.require_kitchen_marker();
  perform app.require_feature('kitchen', 'kitchen_set_ticket');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  perform app.menu_keys_ok(p_body, array['sessionId', 'firedAt', 'uscita', 'closed'], array['sessionId', 'firedAt', 'uscita', 'closed']);
  if jsonb_typeof(p_body -> 'closed') is distinct from 'boolean' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_closed := (p_body ->> 'closed')::boolean;
  select * into k from app.kitchen_ticket_key(p_body);

  if not exists (select 1 from public.order_line l
                  where l.tenant_id = v_tenant and l.table_session_id = k.session_id and l.uscita = k.uscita and l.fired_at <= k.fired_at
                    and app.line_ticket_at(v_tenant, l) = k.fired_at) then
    raise exception 'ticket_not_found' using errcode = 'P0002';
  end if;
  if exists (select 1 from public.table_session s where s.tenant_id = v_tenant and s.id = k.session_id and s.closed_at is not null) then
    raise exception 'session_closed' using errcode = 'P0001';
  end if;

  perform app.kitchen_ticket_lock(v_tenant, k.session_id, k.fired_at, k.uscita);
  select s.closed into v_state from app.kitchen_ticket_state(v_tenant, k.session_id, k.fired_at, k.uscita) s;
  if v_state = v_closed then
    return jsonb_build_object('changed', false, 'board', app.kitchen_board_json(v_tenant, clock_timestamp()));
  end if;

  insert into public.kitchen_event (tenant_id, subject, action, cause, table_session_id, fired_at, uscita, created_by)
    values (v_tenant, 'ticket', case when v_closed then 'closed' else 'reopened' end, 'tap', k.session_id, k.fired_at, k.uscita, v_user);
  return jsonb_build_object('changed', true, 'board', app.kitchen_board_json(v_tenant, clock_timestamp()));
end
$$;

-- apply_op (orders: every comanda write of the screens goes through the outbox and apply_op, so offline off must not stop it; each op's own procedure checks its own key), from 20261109100100_apply_op.sql.
create or replace function public.apply_op(p_op jsonb) returns jsonb
  language plpgsql volatile security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_op uuid;
  v_seq bigint;
  v_kind text;
  v_ts text;
  v_payload jsonb;
  v_hash text;
  v_client_ts timestamptz;
  v_received timestamptz;
  v_outcome text;
  v_reply jsonb;
  v_stored public.applied_op;
  v_state text;
  v_msg text;
  v_detail text;
  v_detail_json jsonb;
begin
  -- 1. Role first, then the tenant and the caller from the claims.
  perform app.require_table_operator();
  perform app.require_feature('orders', 'apply_op');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  -- 2. The envelope: shape only (the 120 s future bound is judged inside the dispatch).
  perform app.menu_keys_ok(p_op, array['opId', 'seq', 'kind', 'clientTs', 'userId', 'payload'],
                           array['opId', 'seq', 'kind', 'clientTs', 'userId', 'payload']);
  v_op := app.order_uuid(p_op -> 'opId');
  if jsonb_typeof(p_op -> 'seq') <> 'number' or (p_op ->> 'seq') !~ '^[0-9]{1,15}$' or (p_op ->> 'seq')::bigint < 1 then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_seq := (p_op ->> 'seq')::bigint;
  if jsonb_typeof(p_op -> 'kind') <> 'string' or not ((p_op ->> 'kind') = any (app.sync_op_kinds())) then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_kind := p_op ->> 'kind';
  if jsonb_typeof(p_op -> 'clientTs') <> 'string'
     or (p_op ->> 'clientTs') !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,6})?)?(Z|[+-]\d{2}:\d{2})$' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_ts := p_op ->> 'clientTs';
  begin
    v_client_ts := v_ts::timestamptz;
  exception when others then
    raise exception 'invalid_request' using errcode = '22023';
  end;
  if jsonb_typeof(p_op -> 'payload') <> 'object' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_payload := p_op -> 'payload';
  perform app.apply_op_check_payload(v_kind, v_payload);

  -- 3. User binding, before any lookup: a client cannot apply another person's op.
  if app.order_uuid(p_op -> 'userId') <> v_user then
    raise exception 'user_mismatch' using errcode = '42501';
  end if;

  -- 4. Idempotency: one lock per (tenant, op id); a second call with the same op waits here, then finds the stored row.
  v_hash := encode(sha256(convert_to(v_payload::text || '|' || v_kind || '|' || v_ts, 'UTF8')), 'hex');
  perform pg_advisory_xact_lock(hashtextextended('applied_op:' || v_tenant::text || ':' || v_op::text, 0));
  select a.* into v_stored from public.applied_op a where a.tenant_id = v_tenant and a.op_id = v_op;
  if found then
    -- Another payload, or another person's op id: never answered as a duplicate (it would hand over the first person's reply).
    if v_stored.payload_hash <> v_hash or v_stored.user_id <> v_user then
      raise exception 'op_id_reused' using errcode = 'P0001';
    end if;
    return jsonb_build_object(
      'opId', v_op, 'status', 'duplicate',
      'stop', v_stored.kind in ('open_table', 'add_line') and v_stored.outcome <> 'applied',
      'stored', jsonb_build_object('status', v_stored.outcome, 'receivedAt', v_stored.received_at, 'result', v_stored.result));
  end if;

  -- 5. Dispatch to the existing procedure. A trapped business error rolls back what the procedure wrote.
  v_received := clock_timestamp();
  begin
    v_reply := app.apply_op_dispatch(v_kind, v_payload, v_ts);
    v_outcome := case when v_reply ? 'conflict' then 'conflict' else 'applied' end;
  exception
    when sqlstate 'P0001' or sqlstate 'P0002' or sqlstate '22023' then
      get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text, v_detail = pg_exception_detail;
      v_outcome := case when v_state = 'P0001' and v_msg = any (app.sync_conflict_codes()) then 'conflict' else 'rejected' end;
      begin
        v_detail_json := v_detail::jsonb;
      exception when others then
        v_detail_json := null;
      end;
      v_reply := jsonb_build_object('sqlstate', v_state, 'message', v_msg, 'detail', v_detail_json);
  end;

  -- 6. The record, in the same transaction as the procedure.
  insert into public.applied_op (tenant_id, op_id, user_id, kind, seq, client_ts, received_at, outcome, payload_hash, result, created_by)
    values (v_tenant, v_op, v_user, v_kind, v_seq, v_client_ts, v_received, v_outcome, v_hash, v_reply, v_user);

  -- 7. A failed open_table or add_line means the session or line does not exist: later ops may name it, so the batch stops.
  return jsonb_build_object(
    'opId', v_op, 'status', v_outcome, 'receivedAt', v_received,
    'stop', v_kind in ('open_table', 'add_line') and v_outcome <> 'applied',
    'result', v_reply);
end
$$;

-- enter_day_close (day_close), from 20261110100300_day_close.sql.
create or replace function public.enter_day_close(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_date date := null;
  v_amount numeric;
  v_last numeric;
  v_changed boolean := true;
begin
  perform app.require_day_closer();
  perform app.require_feature('day_close', 'enter_day_close');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.menu_keys_ok(p_body, array['businessDate', 'registerTotal'], array['registerTotal']);
  if jsonb_typeof(p_body -> 'registerTotal') <> 'string' or (p_body ->> 'registerTotal') !~ '^[0-9]{1,7}(\.[0-9]{1,2})?$' then
    raise exception 'register_total_invalid' using errcode = 'P0001';
  end if;
  v_amount := (p_body ->> 'registerTotal')::numeric;
  if p_body ? 'businessDate' then
    if jsonb_typeof(p_body -> 'businessDate') <> 'string' or (p_body ->> 'businessDate') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    begin
      v_date := (p_body ->> 'businessDate')::date;
    exception when others then
      raise exception 'invalid_request' using errcode = '22023';
    end;
  end if;
  v_date := app.day_close_range_ok(v_tenant, v_date);

  -- One writer per (tenant, date): a second call waits here and then sees the first one's row.
  perform pg_advisory_xact_lock(hashtextextended('day_close:' || v_tenant::text || ':' || v_date::text, 0));
  select z.register_total into v_last from public.day_close z
   where z.tenant_id = v_tenant and z.business_date = v_date
   order by z.created_at desc, z.id desc limit 1;
  if found and v_last = v_amount then
    v_changed := false;
  else
    -- clock_timestamp(), not the default now(): two entries of one transaction must still order.
    insert into public.day_close (tenant_id, business_date, register_total, created_at, created_by)
      values (v_tenant, v_date, v_amount, clock_timestamp(), v_user);
  end if;
  return jsonb_build_object('changed', v_changed, 'report', app.app_vs_register_json(v_tenant, v_date));
end
$$;

-- set_service_periods (day_close), from 20261120100300_service_settings.sql.
create or replace function public.set_service_periods(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_day_closer();
  perform app.require_feature('day_close', 'set_service_periods');
  return app.set_service_periods_at(app.tenant_id(), app.app_user_id(), p_body, null);
end
$$;
