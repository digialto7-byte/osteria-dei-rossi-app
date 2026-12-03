-- Invoice approval asks «Ubicazione» only when it matters: when the invoice has at least one live stock line
-- (is_stock, not split, not superseded: the predicate of app.invoice_fixed_cost_block, 20261209100100).
-- An all-«Non a magazzino» invoice approves with p_location null (any value passed is ignored), posts no
-- stock and records location_id null in its audit; its payable and cost-centre lines are unchanged. An
-- invoice with a live stock line behaves exactly as before.
-- app.approval_blockers and public.invoice_approval_preview are the 20261022141000 bodies, and
-- public.approve_invoice the 20261023110600 body, each changed only where marked 20261209100200.
-- `create or replace` keeps the privileges; the role check stays first.

-- True when the invoice has a live stock line (is_stock, not split, not superseded), received or fully credited.
create function app.invoice_has_live_stock(p_invoice uuid) returns boolean
  language sql stable
  set search_path = ''
as $$
  select exists (select 1 from public.invoice_line l
                  where l.invoice_id = p_invoice
                    and l.is_stock and l.split_at is null and l.superseded_at is null)
$$;
revoke all on function app.invoice_has_live_stock(uuid) from public, anon, authenticated, service_role;

create or replace function app.approval_blockers(p_invoice uuid, p_location uuid) returns jsonb
  language plpgsql stable
  set search_path = ''
as $$
declare
  v public.invoice;
  v_tz text;
  v_out jsonb := '[]'::jsonb;
  v_ids jsonb;
  v_credited numeric;
  v_due date;
  v_partner uuid;
  g record;
begin
  select * into v from public.invoice i where i.id = p_invoice;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;

  if v.status <> 'review' then
    return jsonb_build_array(jsonb_build_object('lineIds', '[]'::jsonb, 'code', case v.status
      when 'approved' then 'invoice_already_approved'
      when 'rejected' then 'invoice_rejected'
      when 'duplicate' then 'duplicate_invoice'
      else 'invoice_not_in_review' end)
      || case when v.status = 'duplicate'
              then jsonb_build_object('partnerId', app.undeclared_look_alike(p_invoice))
              else '{}'::jsonb end);
  end if;

  -- Both duplicate gates recompute the live look-alikes the owner has not declared (a pair in
  -- invoice_duplicate_decision, either way round). No stored pointer is trusted: duplicate_warning_of and
  -- duplicate_of are a hint for the screen, not the gate. A VAT invoice is blocked with duplicate_invoice,
  -- an invoice without VAT (name match) with duplicate_warning.
  v_partner := app.undeclared_look_alike(p_invoice);
  if v_partner is not null then
    v_out := v_out || jsonb_build_object(
      'code', case when v.supplier_vat is not null then 'duplicate_invoice' else 'duplicate_warning' end,
      'lineIds', '[]'::jsonb, 'partnerId', v_partner);
  end if;

  select * into g from app.totals_gate(p_invoice);
  if g.flagged then
    v_out := v_out || jsonb_build_object('code', 'total_mismatch', 'lineIds', '[]'::jsonb);
  end if;

  if v.supplier_id is null then
    v_out := v_out || jsonb_build_object('code', 'supplier_required', 'lineIds', '[]'::jsonb);
  end if;

  select t.timezone into v_tz from public.tenant t where t.id = v.tenant_id;
  if v.invoice_date is null then
    v_out := v_out || jsonb_build_object('code', 'invoice_date_required', 'lineIds', '[]'::jsonb);
  elsif v.invoice_date > app.venue_date(now(), v_tz) then
    v_out := v_out || jsonb_build_object('code', 'invoice_date_in_future', 'lineIds', '[]'::jsonb);
  end if;

  select d.due_date into v_due from app.resolve_due_date(p_invoice) d;
  if v_due is null then
    v_out := v_out || jsonb_build_object('code', 'due_date_required', 'lineIds', '[]'::jsonb);
  end if;

  select coalesce(jsonb_agg(a.line_id order by a.position, a.sub_position), '[]'::jsonb) into v_ids
    from app.approval_lines(p_invoice) a
   where a.is_stock and a.ingredient_id is null;
  if v_ids <> '[]'::jsonb then
    v_out := v_out || jsonb_build_object('code', 'lines_unmapped', 'lineIds', v_ids);
  end if;

  select coalesce(jsonb_agg(a.line_id order by a.position, a.sub_position), '[]'::jsonb) into v_ids
    from app.approval_lines(p_invoice) a
   where a.is_stock and a.ingredient_id is not null and a.base_factor is null
     and a.qty - a.credit_qty > 0;
  if v_ids <> '[]'::jsonb then
    v_out := v_out || jsonb_build_object('code', 'line_base_qty_unavailable', 'lineIds', v_ids);
  end if;

  select coalesce(jsonb_agg(a.line_id order by a.position, a.sub_position), '[]'::jsonb) into v_ids
    from app.approval_lines(p_invoice) a
   where a.credit_qty > 0 and a.credited_amount is null;
  if v_ids <> '[]'::jsonb then
    v_out := v_out || jsonb_build_object('code', 'credit_vat_rate_missing', 'lineIds', v_ids);
  end if;

  select coalesce(sum(a.credited_amount), 0) into v_credited from app.approval_lines(p_invoice) a;
  if v_credited > round(coalesce(v.gross_total, 0), 2) then
    v_out := v_out || jsonb_build_object('code', 'payable_negative', 'lineIds', '[]'::jsonb);
  end if;

  -- 20261209100200: the location is asked only when the invoice has a live stock line (even a fully credited one).
  if app.invoice_has_live_stock(p_invoice) then
    begin
      perform app.resolve_location(v.tenant_id, p_location);
    exception when sqlstate 'P0001' then
      v_out := v_out || jsonb_build_object('code', sqlerrm, 'lineIds', '[]'::jsonb);
    end;
  end if;

  return v_out;
end
$$;

create or replace function public.invoice_approval_preview(p_invoice uuid, p_location uuid default null)
  returns jsonb
  language plpgsql stable
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  v_blockers jsonb := '[]'::jsonb;
  v_due record;
  v_lines jsonb;
  v_receipts int;
  v_credited numeric;
  v_gross numeric;
  v_locations jsonb;
  v_loc_count int;
  v_loc_default uuid;
begin
  perform app.require_invoice_approver();

  select * into v
    from public.invoice i
   where i.id = p_invoice and i.tenant_id = (select app.tenant_id());
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;

  if v.status in ('review', 'duplicate') then
    v_blockers := app.approval_blockers(p_invoice, p_location);
  end if;
  select * into v_due from app.resolve_due_date(p_invoice);

  select coalesce(jsonb_agg(jsonb_build_object(
           'lineId', a.line_id, 'receivedQty', a.received_qty, 'baseUnit', a.base_unit,
           'unitPrice', a.unit_price, 'creditedAmount', a.credited_amount)
           order by a.position, a.sub_position), '[]'::jsonb),
         count(*) filter (where a.is_stock and a.received_qty > 0),
         coalesce(sum(a.credited_amount), 0)
    into v_lines, v_receipts, v_credited
    from app.approval_lines(p_invoice) a;
  v_gross := round(v.gross_total, 2);

  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name) order by x.name, x.id), '[]'::jsonb),
         count(*), case when count(*) = 1 then min(x.id::text)::uuid end
    into v_locations, v_loc_count, v_loc_default
    from public.location x
   where x.tenant_id = v.tenant_id and x.is_active;

  return jsonb_build_object(
    'status', v.status,
    'blockers', v_blockers,
    'receiptDate', app.receipt_date(p_invoice),
    'payable', jsonb_build_object(
      'grossAmount', v_gross, 'creditedAmount', v_credited, 'amount', v_gross - v_credited,
      'dueDate', v_due.due_date, 'dueDateSource', v_due.source),
    'receipts', v_receipts,
    'lines', v_lines,
    'locations', jsonb_build_object(
      'required', v_loc_count > 1 and app.invoice_has_live_stock(p_invoice), 'options', v_locations, 'defaultId', v_loc_default));
end
$$;

create or replace function public.approve_invoice(p_invoice uuid, p_location uuid default null)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  v_lock bigint;
  v_blockers jsonb;
  v_lines app.approval_line[];
  v_date date;
  v_loc uuid;
  v_due record;
  v_user uuid := app.app_user_id();
  v_gross numeric;
  v_credited numeric;
  v_payable public.payable;
  v_receipts int;
begin
  perform app.require_invoice_approver();

  -- The invoice first, as every review procedure does: one lock order everywhere. FOR NO KEY UPDATE,
  -- not FOR UPDATE: the advisory lock below can be held by an extraction of a copy that then needs a
  -- KEY SHARE lock on this row (its duplicate_of foreign key); FOR UPDATE would deadlock with it.
  select * into v
    from public.invoice i
   where i.id = p_invoice and i.tenant_id = (select app.tenant_id())
     for no key update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if v.status = 'approved' then
    raise exception 'invoice_already_approved' using errcode = 'P0001';
  elsif v.status = 'rejected' then
    raise exception 'invoice_rejected' using errcode = 'P0001';
  elsif v.status = 'duplicate' then
    raise exception 'duplicate_invoice' using errcode = 'P0001';
  elsif v.status <> 'review' then
    raise exception 'invoice_not_in_review' using errcode = 'P0001';
  end if;

  -- The duplicate key's lock, so a concurrent extraction of the same document cannot slip past the
  -- live-duplicate check below.
  v_lock := app.invoice_dup_lock_key(
    v.tenant_id, v.supplier_vat, v.supplier_name, v.number_raw, v.invoice_date);
  if v_lock is not null then
    perform pg_advisory_xact_lock(v_lock);
  end if;

  v_blockers := app.approval_blockers(p_invoice, p_location);
  if jsonb_array_length(v_blockers) > 0 then
    raise exception '%', v_blockers -> 0 ->> 'code' using errcode = 'P0001';
  end if;

  -- One read of the lines, after the invoice lock: every insert below uses this same view.
  v_lines := array(select a from app.approval_lines(p_invoice) a);
  v_date := app.receipt_date(p_invoice);
  -- 20261209100200: no live stock line, no receipt, no location (v_loc stays null; p_location is ignored).
  if app.invoice_has_live_stock(p_invoice) then
    v_loc := app.resolve_location(v.tenant_id, p_location);
  end if;
  select * into v_due from app.resolve_due_date(p_invoice);

  -- The supplier items this invoice uses, in id order (two approvals sharing items lock them in the
  -- same order, so they cannot deadlock).
  perform 1
    from public.supplier_item si
   where si.tenant_id = v.tenant_id
     and si.id = any (array(select l.supplier_item_id from unnest(v_lines) l
                             where l.supplier_item_id is not null))
   order by si.id
     for update;

  -- M8: one cost lock per ingredient priced by this invoice, in id order, so two approvals that move the
  -- same ingredient see each other's price rows (the later one waits, then reads the earlier one's).
  -- After the item locks, outside the contained block below (a rolled-back check must not release it).
  perform app.lock_ingredient_costs(v.tenant_id,
    array(select l.ingredient_id from unnest(v_lines) l
           where l.is_stock and l.received_qty > 0 and l.ingredient_id is not null));

  -- Receipts: a lot and its movement per received stock line, in line order.
  with src as (
    select l.* from unnest(v_lines) l where l.is_stock and l.received_qty > 0
  ), lots as (
    insert into public.raw_lot (tenant_id, ingredient_id, location_id, supplier_id, invoice_line_id,
        lot_code, expiry, received_on, qty_received, base_unit, source_qty, source_unit, base_factor,
        created_by)
      select v.tenant_id, s.ingredient_id, v_loc, v.supplier_id, s.line_id, s.lot_code, s.expiry,
             v_date, s.received_qty, s.base_unit, s.qty - s.credit_qty, s.unit, s.base_factor, v_user
        from src s
       order by s.position, s.sub_position
      returning id, invoice_line_id, ingredient_id, qty_received
  )
  insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty,
      unit_cost, ref_type, ref_id, effective_on, created_by)
    select v.tenant_id, t.ingredient_id, t.id, v_loc, 'receipt', t.qty_received, s.unit_price,
           'invoice_line', t.invoice_line_id, v_date, v_user
      from lots t
      join src s on s.line_id = t.invoice_line_id;
  get diagnostics v_receipts = row_count;

  -- Price history, EUR per base unit, in line order (so seq follows the invoice).
  insert into public.price_history (tenant_id, ingredient_id, supplier_id, supplier_item_id,
      invoice_line_id, unit_price, base_unit, effective_on, created_by)
    select v.tenant_id, s.ingredient_id, v.supplier_id, s.supplier_item_id, s.line_id, s.unit_price,
           s.base_unit, v_date, v_user
      from unnest(v_lines) s
     where s.is_stock and s.received_qty > 0
     order by s.position, s.sub_position;

  -- last_price: the newest price row of each item, by invoice date then seq. Recomputed from the
  -- ledger after the item locks, so an older invoice approved late never overwrites a newer price.
  update public.supplier_item si
     set last_price = (select p.unit_price
                         from public.price_history p
                        where p.tenant_id = si.tenant_id and p.supplier_item_id = si.id
                        order by p.effective_on desc, p.seq desc
                        limit 1)
   where si.tenant_id = v.tenant_id
     and si.id = any (array(select l.supplier_item_id from unnest(v_lines) l
                             where l.is_stock and l.received_qty > 0
                               and l.supplier_item_id is not null));

  -- The payable: the gross total less the value of the credits (the supplier is paid the VAT too).
  v_gross := round(v.gross_total, 2);
  select coalesce(sum(l.credited_amount), 0) into v_credited from unnest(v_lines) l;
  insert into public.payable (tenant_id, invoice_id, supplier_id, gross_amount, credited_amount,
      amount, due_date, due_date_source, created_by)
    values (v.tenant_id, v.id, v.supplier_id, v_gross, v_credited, v_gross - v_credited,
            v_due.due_date, v_due.source, v_user)
    returning * into v_payable;

  update public.invoice set status = 'approved' where id = v.id;

  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
    values (v.tenant_id, 'invoice', v.id, 'invoice.approved',
            jsonb_build_object('status', 'review'),
            jsonb_build_object('status', 'approved', 'payable_id', v_payable.id,
              'amount', v_payable.amount, 'due_date', v_payable.due_date,
              'due_date_source', v_payable.due_date_source, 'receipt_date', v_date,
              'location_id', v_loc, 'receipts', v_receipts),
            v_user);

  -- M8: the price variance check. The graph lock is shared: approvals do not block each other, a recipe
  -- version in progress makes the approval wait (and the reverse), so the affected recipes and their new
  -- margins come from one stable graph. The check is advice: if it fails for any reason other than a
  -- refused alert (which try_raise_alert already absorbed), the block rolls back to its savepoint, the
  -- failure is recorded in app.alert_refusal and the approval commits. query_canceled (a statement
  -- timeout) is not caught by `others`, so it still aborts the whole approval.
  perform app.lock_recipe_graph_shared(v.tenant_id);
  begin
    perform app.price_variance_check(v.tenant_id, p_invoice);
  exception when others then
    perform app.record_alert_refusal(v.tenant_id, 'price_variance', 'invoice', p_invoice,
      'approve_invoice', 'check_failed', sqlstate);
  end;

  return jsonb_build_object('payableId', v_payable.id, 'amount', v_payable.amount,
    'dueDate', v_payable.due_date, 'receipts', v_receipts);
end
$$;
