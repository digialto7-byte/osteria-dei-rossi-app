-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1, §3 point 1, ADR-039): invoices (and the extraction retry).
-- Re-creates the invoice review and approval procedures with ONE added line each,
-- `perform app.require_feature('<key>', '<procedure>');` right after the existing role check. Every body is copied unchanged from the newest
-- migration that defines it (named in the comment above each); grants are kept by create or replace.

-- approve_invoice (invoices), from 20261209100200_approval_location_stock_only.sql.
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
  perform app.require_feature('invoices', 'approve_invoice');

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

-- reject_invoice (invoices), from 20261022140700_approval_review_fixes.sql.
create or replace function public.reject_invoice(p_invoice uuid, p_reason text default null) returns void
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  v_reason text := nullif(btrim(p_reason), '');
begin
  perform app.require_invoice_approver();
  perform app.require_feature('invoices', 'reject_invoice');

  if length(v_reason) > 200 then
    raise exception 'invalid_request' using errcode = 'P0001';
  end if;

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
  elsif v.status not in ('review', 'duplicate') then
    raise exception 'invoice_not_in_review' using errcode = 'P0001';
  end if;

  update public.invoice set status = 'rejected' where id = v.id;

  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, reason,
      created_by)
    values (v.tenant_id, 'invoice', v.id, 'invoice.rejected',
            jsonb_build_object('status', v.status), jsonb_build_object('status', 'rejected'),
            v_reason, app.app_user_id());
end
$$;

-- review_clear_duplicate (invoices), from 20261022141000_clear_duplicate_partner.sql.
create or replace function public.review_clear_duplicate(p_invoice uuid, p_partner uuid) returns void
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  v_next uuid;
begin
  perform app.require_invoice_reviewer();
  perform app.require_feature('invoices', 'review_clear_duplicate');
  select * into v
    from public.invoice i
   where i.id = p_invoice and i.tenant_id = (select app.tenant_id())
     for no key update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if v.status not in ('review', 'duplicate') then
    raise exception 'not_flagged' using errcode = 'P0001';
  end if;

  -- Already declared (by this request's twin, another tab, another owner): nothing to do.
  if app.duplicate_pair_declared(v.tenant_id, p_invoice, p_partner) then
    return;
  end if;
  if not app.is_undeclared_look_alike(p_invoice, p_partner) then
    raise exception 'not_flagged' using errcode = 'P0001';
  end if;

  insert into public.invoice_duplicate_decision (tenant_id, invoice_id, other_id, decided_by)
    values (v.tenant_id, p_invoice, p_partner, app.app_user_id())
    on conflict do nothing;
  v_next := app.undeclared_look_alike(p_invoice);

  update public.invoice
     set status = case when v.supplier_vat is not null and v_next is not null
                       then 'duplicate'::public.invoice_status else 'review'::public.invoice_status end,
         duplicate_of = case when v.supplier_vat is not null then v_next end,
         duplicate_warning_of = case when v.supplier_vat is null then v_next end,
         duplicate_override = true,
         duplicate_override_of = p_partner,
         duplicate_override_by = app.app_user_id(), duplicate_override_at = now()
   where id = p_invoice;

  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
    values (v.tenant_id, 'invoice', v.id, 'invoice.duplicate_cleared',
            jsonb_build_object('status', v.status, 'duplicate_of', v.duplicate_of,
              'duplicate_warning_of', v.duplicate_warning_of),
            jsonb_build_object(
              'status', case when v.supplier_vat is not null and v_next is not null then 'duplicate' else 'review' end,
              'duplicate_override', true,
              'duplicate_override_of', p_partner,
              'next_look_alike', v_next),
            app.app_user_id());
end
$$;

-- review_replace_with_xml (invoices), from 20261204100400_replace_with_xml.sql.
create or replace function public.review_replace_with_xml(p_xml uuid, p_other uuid) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  x public.invoice;
  o public.invoice;
  v_next uuid;
  v_status public.invoice_status;
begin
  perform app.require_invoice_reviewer();
  perform app.require_feature('invoices', 'review_replace_with_xml');
  v_tenant := (select app.tenant_id());
  if p_xml is null or p_other is null or p_xml = p_other then
    raise exception 'replace_not_allowed' using errcode = 'P0001';
  end if;

  -- Both rows, locked in id order (two concurrent calls on the same pair cannot deadlock), in the caller's tenant only.
  if p_xml < p_other then
    select * into x from public.invoice i where i.id = p_xml and i.tenant_id = v_tenant for no key update;
    select * into o from public.invoice i where i.id = p_other and i.tenant_id = v_tenant for no key update;
  else
    select * into o from public.invoice i where i.id = p_other and i.tenant_id = v_tenant for no key update;
    select * into x from public.invoice i where i.id = p_xml and i.tenant_id = v_tenant for no key update;
  end if;
  if x.id is null or o.id is null then
    raise exception 'not_found' using errcode = 'P0002';
  end if;

  if x.document_type is null or x.status <> 'duplicate'
     or o.document_type is not null or o.status <> 'review'
     or not app.is_undeclared_look_alike(x.id, o.id) then
    raise exception 'replace_not_allowed' using errcode = 'P0001';
  end if;

  perform public.reject_invoice(o.id, 'Sostituita dal file XML');

  v_next := app.undeclared_look_alike(x.id);
  v_status := case when v_next is not null then 'duplicate' else 'review' end;
  update public.invoice set status = v_status, duplicate_of = v_next where id = x.id;

  perform app.automap_invoice(x.id);

  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
    values (v_tenant, 'invoice', x.id, 'invoice.replaced_by_xml',
            jsonb_build_object('status', x.status, 'duplicate_of', x.duplicate_of), jsonb_build_object('other', o.id), (select app.app_user_id()));

  return jsonb_build_object('status', v_status);
end
$$;

-- review_set_supplier (invoices), from 20261022130900_mapping_decisions.sql.
create or replace function public.review_set_supplier(p_invoice uuid, p_supplier uuid, p_new jsonb)
  returns void
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  i public.invoice;
  s public.supplier;
  k text;
begin
  perform app.require_invoice_reviewer();
  perform app.require_feature('invoices', 'review_set_supplier');

  if (p_supplier is null) = (p_new is null) then
    raise exception 'invalid_request' using errcode = 'P0001';
  end if;
  if p_new is not null then
    if jsonb_typeof(p_new) <> 'object' or not (p_new ? 'name') then
      raise exception 'invalid_request' using errcode = 'P0001';
    end if;
    for k in select jsonb_object_keys(p_new) loop
      if k <> all (array['name', 'vat_number', 'payment_terms_days']) then
        raise exception 'invalid_request' using errcode = 'P0001';
      end if;
    end loop;
  end if;

  v := app.lock_review_invoice(p_invoice);

  if p_new is not null then
    insert into public.supplier (tenant_id, name, vat_number, payment_terms_days, created_by)
      values (v.tenant_id,
        app.patch_value(p_new, 'name', 'string', false),
        case when p_new ? 'vat_number'
             then nullif(btrim(app.patch_value(p_new, 'vat_number', 'string')), '') end,
        case when p_new ? 'payment_terms_days'
             then app.patch_value(p_new, 'payment_terms_days', 'number')::smallint end,
        app.app_user_id())
      returning * into s;
  else
    select * into s
      from public.supplier x
     where x.id = p_supplier and x.tenant_id = v.tenant_id and x.is_active;
    if not found then
      raise exception 'not_found' using errcode = 'P0002';
    end if;
  end if;

  if v.supplier_id is not null and v.supplier_id <> s.id then
    update public.invoice_line l
       set ingredient_id = null, supplier_item_id = null, suggested_ingredient_id = null,
           suggested_supplier_item_id = null, mapping_source = null, pack_corrected = false,
           -- A unit the old supplier's memory filled goes with it (the unit pass below reads the
           -- printed one again). A unit the reviewer decided on stays.
           unit = case when app.line_unit_came_from_fill(l) then null else l.unit end,
           suggested_unit = case when app.line_unit_came_from_fill(l) then null else l.suggested_unit end
     where l.tenant_id = v.tenant_id and l.invoice_id = v.id;
    update public.invoice_line l
       set corrected_fields = app.line_corrected_fields(l)
     where l.tenant_id = v.tenant_id and l.invoice_id = v.id;
  end if;

  i := v;
  i.supplier_id := s.id;
  i.supplier_suggestion_id := null;
  if s.vat_number is not null and s.vat_number is distinct from v.supplier_vat then
    i.supplier_vat := s.vat_number;
  end if;
  i.header_corrected_fields := app.header_corrected_fields(i);
  update public.invoice
     set supplier_id = i.supplier_id, supplier_suggestion_id = i.supplier_suggestion_id,
         supplier_vat = i.supplier_vat, header_corrected_fields = i.header_corrected_fields
   where id = p_invoice;

  perform app.recheck_duplicate(p_invoice);
  perform app.automap_invoice(p_invoice);
end
$$;

-- review_split_line (invoices), from 20261022130500_review_split.sql.
create or replace function public.review_split_line(p_invoice uuid, p_line uuid, p_children jsonb)
  returns void
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  l public.invoice_line;
  e jsonb;
  v_qty numeric;
  v_amount numeric;
  v_sum_qty numeric := 0;
  v_sum_amount numeric := 0;
  v_base int;
begin
  perform app.require_invoice_reviewer();
  perform app.require_feature('invoices', 'review_split_line');

  if p_children is null or jsonb_typeof(p_children) <> 'array'
     or jsonb_array_length(p_children) not between 2 and 10 then
    raise exception 'invalid_request' using errcode = 'P0001';
  end if;
  for e in select jsonb_array_elements(p_children) loop
    if jsonb_typeof(e) <> 'object'
       or exists (select 1 from jsonb_object_keys(e) k where k not in ('qty', 'line_amount'))
       or not (e ? 'qty' and e ? 'line_amount') then
      raise exception 'invalid_request' using errcode = 'P0001';
    end if;
    v_qty := app.patch_value(e, 'qty', 'number', false)::numeric;
    v_amount := app.patch_value(e, 'line_amount', 'number', false)::numeric;
    if v_qty <= 0 or v_amount < 0 or v_qty <> round(v_qty, 4) or v_amount <> round(v_amount, 4) then
      raise exception 'invalid_request' using errcode = 'P0001';
    end if;
    v_sum_qty := v_sum_qty + v_qty;
    v_sum_amount := v_sum_amount + v_amount;
  end loop;

  v := app.lock_review_invoice(p_invoice);
  select * into l
    from public.invoice_line x
   where x.id = p_line and x.invoice_id = p_invoice and x.tenant_id = v.tenant_id
     and x.superseded_at is null
     for update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if l.parent_line_id is not null then
    raise exception 'split_child_cannot_split' using errcode = 'P0001';
  end if;
  if l.credit_qty <> 0 then
    raise exception 'split_credit_conflict' using errcode = 'P0001';
  end if;
  if v_sum_qty <> l.qty or v_sum_amount <> l.line_amount then
    raise exception 'split_sum_mismatch' using errcode = 'P0001';
  end if;

  update public.invoice_line c
     set superseded_at = now()
   where c.tenant_id = v.tenant_id and c.parent_line_id = l.id and c.superseded_at is null;

  select coalesce(max(c.sub_position), 0) into v_base
    from public.invoice_line c
   where c.tenant_id = v.tenant_id and c.parent_line_id = l.id;

  -- The children inherit stock or non-stock (and the cost centre) from the parent, so splitting a
  -- non-stock line does not turn it into stock lines that need an ingredient.
  insert into public.invoice_line (tenant_id, invoice_id, position, sub_position, parent_line_id,
      raw_description, qty, unit_price, line_amount, vat_rate, unit, lot_code, expiry, is_stock,
      cost_centre_id, field_confidence, extracted, checks, created_by)
    select v.tenant_id, v.id, l.position, v_base + c.ord::int, l.id, l.raw_description, c.qty,
           round(c.amount / c.qty, 4), c.amount, l.vat_rate, l.unit, l.lot_code, l.expiry,
           l.is_stock, l.cost_centre_id, '{}'::jsonb, '{}'::jsonb,
           app.line_checks(c.qty, round(c.amount / c.qty, 4), c.amount, l.vat_rate),
           app.app_user_id()
      from jsonb_array_elements(p_children) with ordinality as j(elem, ord)
     cross join lateral (
       select j.ord, (j.elem ->> 'qty')::numeric as qty, (j.elem ->> 'line_amount')::numeric as amount
     ) c
     order by c.ord;

  update public.invoice_line set split_at = now() where id = l.id;
  perform app.refresh_gate(p_invoice);
end
$$;

-- review_unsplit_line (invoices), from 20261022130500_review_split.sql.
create or replace function public.review_unsplit_line(p_invoice uuid, p_line uuid) returns void
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  l public.invoice_line;
begin
  perform app.require_invoice_reviewer();
  perform app.require_feature('invoices', 'review_unsplit_line');
  v := app.lock_review_invoice(p_invoice);
  select * into l
    from public.invoice_line x
   where x.id = p_line and x.invoice_id = p_invoice and x.tenant_id = v.tenant_id
     and x.superseded_at is null
     for update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if l.split_at is null then
    raise exception 'not_split' using errcode = 'P0001';
  end if;

  update public.invoice_line c
     set superseded_at = now()
   where c.tenant_id = v.tenant_id and c.parent_line_id = l.id and c.superseded_at is null;
  update public.invoice_line set split_at = null where id = l.id;
  perform app.refresh_gate(p_invoice);
end
$$;

-- review_update_header (invoices), from 20261022130600_review_invoice_procedures.sql.
create or replace function public.review_update_header(p_invoice uuid, p_patch jsonb) returns void
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  i public.invoice;
  k text;
begin
  perform app.require_invoice_reviewer();
  perform app.require_feature('invoices', 'review_update_header');

  if p_patch is null or jsonb_typeof(p_patch) <> 'object' or p_patch = '{}'::jsonb then
    raise exception 'invalid_request' using errcode = 'P0001';
  end if;
  for k in select jsonb_object_keys(p_patch) loop
    if k <> all (array['number_raw', 'invoice_date', 'due_date', 'net_total', 'vat_total',
                       'gross_total']) then
      raise exception 'invalid_request' using errcode = 'P0001';
    end if;
  end loop;

  v := app.lock_review_invoice(p_invoice);
  i := v;
  if p_patch ? 'number_raw' then
    i.number_raw := nullif(btrim(app.patch_value(p_patch, 'number_raw', 'string')), '');
  end if;
  if p_patch ? 'invoice_date' then
    i.invoice_date := app.patch_value(p_patch, 'invoice_date', 'string')::date;
  end if;
  if p_patch ? 'due_date' then
    i.due_date := app.patch_value(p_patch, 'due_date', 'string')::date;
  end if;
  if p_patch ? 'net_total' then
    i.net_total := app.patch_value(p_patch, 'net_total', 'number')::numeric;
  end if;
  if p_patch ? 'vat_total' then
    i.vat_total := app.patch_value(p_patch, 'vat_total', 'number')::numeric;
  end if;
  if p_patch ? 'gross_total' then
    i.gross_total := app.patch_value(p_patch, 'gross_total', 'number')::numeric;
  end if;
  i.header_corrected_fields := app.header_corrected_fields(i);

  update public.invoice
     set number_raw = i.number_raw, invoice_date = i.invoice_date, due_date = i.due_date,
         net_total = i.net_total, vat_total = i.vat_total, gross_total = i.gross_total,
         header_corrected_fields = i.header_corrected_fields
   where id = p_invoice;

  perform app.refresh_gate(p_invoice);
  if i.number_raw is distinct from v.number_raw or i.invoice_date is distinct from v.invoice_date then
    perform app.recheck_duplicate(p_invoice);
  end if;
end
$$;

-- review_update_line (invoices), from 20261022130900_mapping_decisions.sql.
create or replace function public.review_update_line(p_invoice uuid, p_line uuid, p_patch jsonb)
  returns void
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  l public.invoice_line;
  k text;
  v_old_source text;
  v_stock boolean;
  v_cc uuid;
  v_ing uuid;
  v_code text;
  v_hash text;
  it public.supplier_item;
  v_pack jsonb;
  v_pc numeric;
  v_ps numeric;
  v_pu text;
  v_pl text;
  v_pack_applied boolean := false;
  v_changed boolean;
  v_propagate uuid;
  v_unit text;
begin
  perform app.require_invoice_reviewer();
  perform app.require_feature('invoices', 'review_update_line');

  if p_patch is null or jsonb_typeof(p_patch) <> 'object' or p_patch = '{}'::jsonb then
    raise exception 'invalid_request' using errcode = 'P0001';
  end if;
  for k in select jsonb_object_keys(p_patch) loop
    if k <> all (array['qty', 'unit_price', 'line_amount', 'vat_rate', 'supplier_code', 'unit',
                       'lot_code', 'expiry', 'is_stock', 'cost_centre_id', 'ingredient_id', 'pack',
                       'credit_qty', 'reviewed']) then
      raise exception 'invalid_request' using errcode = 'P0001';
    end if;
  end loop;

  v := app.lock_review_invoice(p_invoice);
  select * into l
    from public.invoice_line x
   where x.id = p_line and x.invoice_id = p_invoice and x.tenant_id = v.tenant_id
     and x.superseded_at is null
     for update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if l.split_at is not null then
    raise exception 'line_split' using errcode = 'P0001';
  end if;
  v_old_source := l.mapping_source;

  if p_patch ? 'reviewed' and app.patch_value(p_patch, 'reviewed', 'boolean', false) <> 'true' then
    raise exception 'invalid_request' using errcode = 'P0001';
  end if;

  if p_patch ? 'pack' then
    v_pack := p_patch -> 'pack';
    if jsonb_typeof(v_pack) <> 'object'
       or exists (select 1 from jsonb_object_keys(v_pack) pk
                   where pk not in ('count', 'size', 'unit', 'label'))
       or not (v_pack ? 'count' and v_pack ? 'size' and v_pack ? 'unit') then
      raise exception 'invalid_request' using errcode = 'P0001';
    end if;
    v_pc := app.patch_value(v_pack, 'count', 'number', false)::numeric;
    v_ps := app.patch_value(v_pack, 'size', 'number', false)::numeric;
    v_pu := app.patch_value(v_pack, 'unit', 'string', false);
    v_pl := case when v_pack ? 'label'
                 then nullif(btrim(app.patch_value(v_pack, 'label', 'string')), '') end;
    if v_pu not in ('kg', 'g', 'l', 'ml', 'pz') then
      raise exception 'invalid_request' using errcode = 'P0001';
    end if;
  end if;

  -- Extracted values. A split child's amounts are fixed by the split.
  if (p_patch ? 'qty' or p_patch ? 'unit_price' or p_patch ? 'line_amount')
     and l.parent_line_id is not null then
    raise exception 'split_child_locked' using errcode = 'P0001';
  end if;
  if p_patch ? 'qty' then
    l.qty := app.patch_value(p_patch, 'qty', 'number', false)::numeric;
  end if;
  if p_patch ? 'unit_price' then
    l.unit_price := app.patch_value(p_patch, 'unit_price', 'number')::numeric;
  end if;
  if p_patch ? 'line_amount' then
    l.line_amount := app.patch_value(p_patch, 'line_amount', 'number', false)::numeric;
  end if;
  if p_patch ? 'vat_rate' then
    l.vat_rate := app.patch_value(p_patch, 'vat_rate', 'number')::numeric;
  end if;
  if p_patch ? 'supplier_code' then
    l.supplier_code := nullif(btrim(app.patch_value(p_patch, 'supplier_code', 'string')), '');
  end if;
  if p_patch ? 'unit' then
    v_unit := app.patch_value(p_patch, 'unit', 'string');
    -- Cleared or changed: the unit is the reviewer's now and is never filled in again.
    if v_unit is distinct from l.unit then
      l.unit_decided_at := now();
    end if;
    l.unit := v_unit;
  end if;
  if p_patch ? 'lot_code' then
    l.lot_code := nullif(btrim(app.patch_value(p_patch, 'lot_code', 'string')), '');
  end if;
  if p_patch ? 'expiry' then
    l.expiry := app.patch_value(p_patch, 'expiry', 'string')::date;
  end if;

  -- Stock or non-stock. A non-stock line has a cost centre and no ingredient.
  if p_patch ? 'is_stock' then
    v_stock := app.patch_value(p_patch, 'is_stock', 'boolean', false)::boolean;
    -- Non-stock, and non-stock back to stock, are mapping decisions.
    if not v_stock or not l.is_stock then
      l.mapping_decided_at := now();
    end if;
    if v_stock then
      if p_patch ? 'cost_centre_id' and p_patch -> 'cost_centre_id' <> 'null'::jsonb then
        raise exception 'invalid_request' using errcode = 'P0001';
      end if;
      l.is_stock := true;
      l.cost_centre_id := null;
    else
      v_cc := case when p_patch ? 'cost_centre_id'
                   then app.patch_value(p_patch, 'cost_centre_id', 'string')::uuid
                   else l.cost_centre_id end;
      perform app.check_cost_centre(v.tenant_id, v_cc);
      l.is_stock := false;
      l.cost_centre_id := v_cc;
      l.ingredient_id := null;
      l.supplier_item_id := null;
      l.mapping_source := null;
    end if;
  elsif p_patch ? 'cost_centre_id' then
    v_cc := app.patch_value(p_patch, 'cost_centre_id', 'string')::uuid;
    if l.is_stock then
      if v_cc is not null then
        raise exception 'invalid_request' using errcode = 'P0001';
      end if;
    else
      perform app.check_cost_centre(v.tenant_id, v_cc);
      l.cost_centre_id := v_cc;
    end if;
  end if;

  -- Mapping to an ingredient. An original line is remembered per supplier, by its code or else its
  -- description; a split child only records the ingredient.
  if p_patch ? 'ingredient_id' then
    v_ing := app.patch_value(p_patch, 'ingredient_id', 'string')::uuid;
    -- Set or cleared: a mapping decision, whether or not anything was suggested.
    l.mapping_decided_at := now();
    if v_ing is null then
      l.ingredient_id := null;
      l.supplier_item_id := null;
      l.mapping_source := null;
    else
      if not l.is_stock then
        raise exception 'non_stock_has_ingredient' using errcode = 'P0001';
      end if;
      if v.supplier_id is null then
        raise exception 'supplier_required' using errcode = 'P0001';
      end if;
      if l.parent_line_id is null then
        v_code := nullif(btrim(l.supplier_code), '');
        v_hash := app.description_hash(l.raw_description);
        select * into it
          from public.supplier_item si
         where si.tenant_id = v.tenant_id and si.supplier_id = v.supplier_id
           and ((v_code is not null and si.supplier_code = v_code)
                or (v_code is null and si.description_hash = v_hash))
           for update;
        if found then
          if v_pack is not null then
            v_changed := (it.pack_count, it.pack_qty, it.pack_unit::text, it.pack_label)
                         is distinct from (v_pc, v_ps, v_pu, v_pl);
            if v_changed and v_old_source = 'auto' then
              l.pack_corrected := true;
            end if;
            update public.supplier_item
               set ingredient_id = v_ing, is_active = true, pack_count = v_pc, pack_qty = v_ps,
                   pack_unit = v_pu::public.measure_unit, pack_label = v_pl,
                   invoice_unit = coalesce(l.unit, invoice_unit)
             where id = it.id;
          else
            update public.supplier_item
               set ingredient_id = v_ing, is_active = true,
                   invoice_unit = coalesce(l.unit, invoice_unit)
             where id = it.id;
          end if;
        else
          if v_pack is null then
            -- Default pack: one measure unit of the line's unit. Counted packs need an explicit one.
            if l.unit is null or l.unit not in ('kg', 'g', 'l', 'ml', 'pz') then
              raise exception 'pack_required' using errcode = 'P0001';
            end if;
            v_pc := 1;
            v_ps := 1;
            v_pu := l.unit;
            v_pl := null;
          end if;
          insert into public.supplier_item (tenant_id, supplier_id, ingredient_id, supplier_code,
              description_hash, pack_count, pack_qty, pack_unit, pack_label, invoice_unit,
              created_by)
            values (v.tenant_id, v.supplier_id, v_ing, v_code,
              case when v_code is null then v_hash end, v_pc, v_ps, v_pu::public.measure_unit, v_pl,
              l.unit, app.app_user_id())
            returning * into it;
        end if;
        v_pack_applied := v_pack is not null or it.id is not null;
        l.supplier_item_id := it.id;
        v_propagate := it.id;
      else
        if l.unit is null or l.unit not in ('kg', 'g', 'l', 'ml', 'pz') then
          raise exception 'pack_required' using errcode = 'P0001';
        end if;
        l.supplier_item_id := null;
      end if;
      l.ingredient_id := v_ing;
      l.mapping_source := case when v_ing is not distinct from l.suggested_ingredient_id
                               then 'auto' else 'manual' end;
    end if;
  end if;

  -- A pack change on an already mapped line.
  if v_pack is not null and not v_pack_applied then
    if l.supplier_item_id is null then
      raise exception 'not_mapped' using errcode = 'P0001';
    end if;
    select * into it
      from public.supplier_item si
     where si.id = l.supplier_item_id and si.tenant_id = v.tenant_id
       for update;
    if not found then
      raise exception 'not_mapped' using errcode = 'P0001';
    end if;
    v_changed := (it.pack_count, it.pack_qty, it.pack_unit::text, it.pack_label)
                 is distinct from (v_pc, v_ps, v_pu, v_pl);
    if v_changed then
      if l.mapping_source = 'auto' then
        l.pack_corrected := true;
      end if;
      update public.supplier_item
         set pack_count = v_pc, pack_qty = v_ps, pack_unit = v_pu::public.measure_unit,
             pack_label = v_pl
       where id = it.id;
    end if;
  end if;

  -- A short or damaged delivery; M5 computes the payable from it.
  if p_patch ? 'credit_qty' then
    l.credit_qty := app.patch_value(p_patch, 'credit_qty', 'number', false)::numeric;
  end if;
  if l.credit_qty > l.qty then
    raise exception 'credit_qty_exceeds_qty' using errcode = 'P0001';
  end if;

  l.checks := app.line_checks(l.qty, l.unit_price, l.line_amount, l.vat_rate);
  l.corrected_fields := app.line_corrected_fields(l);
  update public.invoice_line
     set qty = l.qty, unit_price = l.unit_price, line_amount = l.line_amount, vat_rate = l.vat_rate,
         supplier_code = l.supplier_code, unit = l.unit, lot_code = l.lot_code, expiry = l.expiry,
         is_stock = l.is_stock, cost_centre_id = l.cost_centre_id, ingredient_id = l.ingredient_id,
         supplier_item_id = l.supplier_item_id, mapping_source = l.mapping_source,
         credit_qty = l.credit_qty, pack_corrected = l.pack_corrected, checks = l.checks,
         mapping_decided_at = l.mapping_decided_at, unit_decided_at = l.unit_decided_at,
         corrected_fields = l.corrected_fields, reviewed_by = app.app_user_id(),
         reviewed_at = now()
   where id = l.id;

  -- The new mapping reaches the same supplier's other invoices in review.
  if v_propagate is not null then
    perform app.propagate_mapping(v_propagate);
  end if;
  perform app.refresh_gate(p_invoice);
end
$$;

-- import_xml_invoices (invoices), from 20261204100300_import_xml_invoices.sql.
create or replace function public.import_xml_invoices(p_payload jsonb) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_vat text;
  v_sha text;
  v_format text;
  v_count integer;
  v_buyer text;
  b jsonb;
  v_ord integer;
  v_id uuid;
  v_path text;
  v_vat_supplier text;
  v_number text;
  v_date date;
  v_notes text[];
  v_first uuid;
  v_dup uuid;
  v_status public.invoice_status;
  v_out jsonb := '[]'::jsonb;
begin
  perform app.require_invoice_reviewer();
  perform app.require_feature('invoices', 'import_xml_invoices');
  v_tenant := (select app.tenant_id());
  v_user := (select app.app_user_id());
  perform app.xml_check_payload(p_payload, v_tenant);

  v_sha := p_payload ->> 'sha256';
  v_format := p_payload ->> 'format';
  v_count := jsonb_array_length(p_payload -> 'invoices');
  select t.vat_number into strict v_vat from public.tenant t where t.id = v_tenant;

  -- The venue's own invoice is not a supplier invoice; a file for another buyer is not ours to hold.
  if exists (select 1 from jsonb_array_elements(p_payload -> 'invoices') e where e.value -> 'header' ->> 'supplierVat' = v_vat) then
    raise exception 'xml_issued_by_tenant' using errcode = 'P0001';
  end if;
  v_buyer := app.xml_buyer_state(v_tenant, p_payload -> 'buyer' ->> 'vat', p_payload -> 'buyer' ->> 'cf');
  if v_buyer is distinct from 'match' then
    raise exception 'xml_not_addressed_to_tenant' using errcode = 'P0001';
  end if;

  -- First pass, nothing written yet: the Storage object of every body exists with the same size and type, and no body of this file is live already.
  for b, v_ord in select e.value, e.ordinality::integer from jsonb_array_elements(p_payload -> 'invoices') with ordinality e loop
    if not exists (select 1 from storage.objects o
                    where o.bucket_id = 'invoices' and o.name = b ->> 'filePath'
                      and o.metadata ->> 'size' = b ->> 'fileSizeBytes' and o.metadata ->> 'mimetype' = b ->> 'fileMime') then
      raise exception 'file_missing' using errcode = 'P0001';
    end if;
    -- Held until the end of the transaction: two uploads of the same file wait here, and the second sees the first one's rows.
    perform pg_advisory_xact_lock(hashtextextended('xmlfile|' || v_tenant::text || '|' || v_sha || '|' || v_ord::text, 0));
    select i.id into v_first from public.invoice i
     where i.tenant_id = v_tenant and i.xml_sha256 = v_sha and i.xml_body_index = v_ord and i.status <> 'rejected'
     order by i.created_at, i.id limit 1;
    if v_first is not null then
      raise exception 'already_uploaded' using errcode = 'P0001', detail = v_first::text;
    end if;
  end loop;

  -- The duplicate locks of all bodies, taken once in sorted key order: two files holding the same invoices in opposite order wait for each other
  -- instead of deadlocking. Held until the end of the transaction.
  perform pg_advisory_xact_lock(k)
    from (select distinct app.invoice_dup_lock_key(v_tenant, e.value -> 'header' ->> 'supplierVat', null, e.value -> 'header' ->> 'numberRaw',
                                                   (e.value -> 'header' ->> 'invoiceDate')::date) as k
            from jsonb_array_elements(p_payload -> 'invoices') e
           order by k) locks
   order by k;

  -- Second pass: one invoice per body.
  for b, v_ord in select e.value, e.ordinality::integer from jsonb_array_elements(p_payload -> 'invoices') with ordinality e loop
    v_id := (b ->> 'id')::uuid;
    v_vat_supplier := b -> 'header' ->> 'supplierVat';
    v_number := b -> 'header' ->> 'numberRaw';
    v_date := (b -> 'header' ->> 'invoiceDate')::date;
    select coalesce(array_agg(distinct n order by n), '{}') into v_notes from jsonb_array_elements_text(b -> 'notes') n;

    v_dup := null;
    v_dup := app.find_duplicate_invoice_in(v_tenant, v_vat_supplier, v_number, v_date, v_id);
    v_status := case when v_dup is not null then 'duplicate' else 'review' end;

    insert into public.invoice (id, tenant_id, status, source, file_path, file_mime, file_size_bytes, original_filename, supplier_vat, supplier_name, number_raw,
        invoice_date, duplicate_of, due_date, net_total, vat_total, gross_total, document_type, xml_format, xml_sha256, xml_body_index, xml_body_count, xml_notes, created_by)
      values (v_id, v_tenant, v_status, 'upload', b ->> 'filePath', b ->> 'fileMime', (b ->> 'fileSizeBytes')::integer, b ->> 'originalFilename', v_vat_supplier,
        btrim(b -> 'header' ->> 'supplierName'), v_number, v_date, v_dup, (b -> 'header' ->> 'dueDate')::date, (b -> 'header' ->> 'netTotal')::numeric,
        (b -> 'header' ->> 'vatTotal')::numeric, (b -> 'header' ->> 'grossTotal')::numeric, b ->> 'documentType', v_format, v_sha, v_ord, v_count, v_notes, v_user);

    insert into public.invoice_line (tenant_id, invoice_id, position, raw_description, supplier_code, qty, unit_raw, unit_price, line_amount, vat_rate, vat_nature,
        lot_code, expiry, field_confidence, checks, extracted, xml_details, created_by)
      select v_tenant, v_id, e.ordinality::integer, e.value ->> 'rawDescription', e.value ->> 'supplierCode', (e.value ->> 'qty')::numeric, e.value ->> 'unitRaw',
             (e.value ->> 'unitPrice')::numeric, (e.value ->> 'lineAmount')::numeric, (e.value ->> 'vatRate')::numeric, e.value ->> 'vatNature', null, null, '{}'::jsonb,
             app.line_checks((e.value ->> 'qty')::numeric, (e.value ->> 'unitPrice')::numeric, (e.value ->> 'lineAmount')::numeric, (e.value ->> 'vatRate')::numeric),
             jsonb_build_object('description', e.value ->> 'rawDescription', 'supplier_code', e.value ->> 'supplierCode', 'qty', (e.value ->> 'qty')::numeric,
               'unit', e.value ->> 'unitRaw', 'unit_price', (e.value ->> 'unitPrice')::numeric, 'line_amount', (e.value ->> 'lineAmount')::numeric,
               'vat_rate', (e.value ->> 'vatRate')::numeric, 'lot_code', null, 'expiry', null),
             case when jsonb_typeof(e.value -> 'xmlDetails') = 'object' then e.value -> 'xmlDetails' end, v_user
        from jsonb_array_elements(b -> 'lines') with ordinality e;

    insert into public.invoice_vat_summary (tenant_id, invoice_id, position, vat_rate, vat_nature, taxable, tax, rounding, accessory_costs, vat_chargeability,
        legal_reference, created_by)
      select v_tenant, v_id, e.ordinality::integer, (e.value ->> 'vatRate')::numeric, e.value ->> 'vatNature', (e.value ->> 'taxable')::numeric, (e.value ->> 'tax')::numeric,
             (e.value ->> 'rounding')::numeric, (e.value ->> 'accessoryCosts')::numeric, e.value ->> 'vatChargeability', e.value ->> 'legalReference', v_user
        from jsonb_array_elements(b -> 'vatSummary') with ordinality e;

    perform app.refresh_gate(v_id);
    perform app.automap_invoice(v_id);

    insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
      values (v_tenant, 'invoice', v_id, 'invoice.imported_xml',
              jsonb_build_object('documentType', b ->> 'documentType', 'bodyIndex', v_ord, 'bodyCount', v_count, 'status', v_status), v_user);

    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_id, 'bodyIndex', v_ord, 'status', v_status, 'duplicateOf', v_dup));
  end loop;
  return v_out;
end
$$;

-- set_invoice_fixed_cost (invoices), from 20261209100100_invoice_fixed_cost.sql.
create or replace function public.set_invoice_fixed_cost(p_invoice uuid, p_category public.fixed_cost_category)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  v_block text;
  v_current public.fixed_cost_category;
begin
  perform app.require_fixed_cost_reader();
  perform app.require_feature('invoices', 'set_invoice_fixed_cost');
  select * into v from public.invoice i
   where i.id = p_invoice and i.tenant_id = app.tenant_id()
     for no key update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  v_block := app.invoice_fixed_cost_block(v);
  -- Unlinking is always allowed; linking needs an approved, food-free invoice with a net total.
  if p_category is not null and v_block is not null then
    raise exception '%', v_block using errcode = 'P0001';
  end if;
  select l.category into v_current
    from public.invoice_fixed_cost_link l
   where l.tenant_id = v.tenant_id and l.invoice_id = v.id
   order by l.created_at desc, l.id desc
   limit 1;
  if v_current is distinct from p_category then
    insert into public.invoice_fixed_cost_link (tenant_id, invoice_id, category, created_by)
      values (v.tenant_id, v.id, p_category, app.app_user_id());
  end if;
  return public.invoice_fixed_cost(p_invoice);
end
$$;

-- retry_extraction (invoices.extraction), from 20261022130600_review_invoice_procedures.sql.
create or replace function public.retry_extraction(p_invoice uuid) returns void
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
begin
  perform app.require_invoice_reviewer();
  perform app.require_feature('invoices.extraction', 'retry_extraction');
  select * into v
    from public.invoice i
   where i.id = p_invoice and i.tenant_id = (select app.tenant_id())
     for update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if v.status <> 'extraction_failed' then
    raise exception 'not_failed' using errcode = 'P0001';
  end if;
  update public.invoice
     set status = 'received', attempts = 0, next_attempt_at = null, extraction_error = null
   where id = p_invoice;
end
$$;
