-- PDF extraction of utility bills and credit notes (live 2026-12-12: 5 of 38 PDFs ended schema_invalid).
--
--   invoice.extraction_error  also takes 'schema_invalid:<detail>': which rule of the extraction schema failed, as path=code pairs
--                             (schema field names, line indexes, Zod issue codes; never document content), so the next failure is
--                             diagnosable. The pattern admits only [a-z0-9_.=,], at most 200 characters after the prefix.
--   invoice.gate_flags        also takes 'credit_note': the model read the document as a nota di credito (TD04). Its amounts are stored
--                             as magnitudes (the totals and line constraints stay >= 0) and the flag carries the sign.
--   app.approval_blockers     a credit_note invoice is refused with credit_note_unsupported: Costi records purchases only (the XML path
--                             refuses TD04 too), so a credit note is read for the owner to see and then rejected, never approved into
--                             stock or payables. The function body is the 20261209100200 one with that blocker added after the duplicate gate.
--
-- No ledger, grant or RLS policy changes. extraction_complete and retry_extraction already overwrite extraction_error.

alter table public.invoice
  drop constraint invoice_extraction_error_ck,
  add constraint invoice_extraction_error_ck check (
    extraction_error in (
      'provider_timeout', 'provider_unavailable', 'provider_rate_limited', 'provider_auth',
      'provider_rejected', 'refused', 'output_truncated', 'schema_invalid',
      'file_mismatch', 'storage_unavailable', 'store_failed', 'lease_expired')
    or extraction_error ~ '^schema_invalid:[a-z0-9_.=,]{1,200}$');

alter table public.invoice
  drop constraint invoice_gate_flags_ck,
  add constraint invoice_gate_flags_ck check (
    gate_flags <@ array['total_mismatch', 'low_confidence', 'supplier_is_buyer', 'credit_note']);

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

  -- 20261212100000: a credit note is never approved as a purchase.
  if 'credit_note' = any(v.gate_flags) then
    v_out := v_out || jsonb_build_object('code', 'credit_note_unsupported', 'lineIds', '[]'::jsonb);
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
