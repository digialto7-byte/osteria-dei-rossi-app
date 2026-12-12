-- PDF extraction of utility bills and credit notes (live 2026-12-12: 5 of 38 PDFs ended schema_invalid), and the competence month of an
-- invoice (founder 2026-12-12: "Should be able to assign utility bills to monthly fixed cost for that month").
--
--   invoice.extraction_error  also takes 'schema_invalid:<detail>': which rule of the extraction schema failed, as path=code pairs
--                             (schema field names, line indexes, Zod issue codes; never document content), so the next failure is
--                             diagnosable. The pattern admits only [a-z0-9_.=,], at most 200 characters after the prefix.
--   invoice.gate_flags        also takes 'credit_note': the model read the document as a nota di credito (TD04). Its amounts are stored
--                             as magnitudes (the totals and line constraints stay >= 0) and the flag carries the sign.
--   app.approval_blockers     a credit_note invoice is refused with credit_note_unsupported: Costi records purchases only (the XML path
--                             refuses TD04 too), so a credit note is read for the owner to see and then rejected, never approved into
--                             stock or payables. The function body is the 20261209100200 one with that blocker added after the duplicate gate.
--   invoice.competence_month  nullable, the first day of a month: the month whose fixed costs the invoice counts in. Null means the month
--                             of invoice_date, as before. extraction_complete stores the suggestion the worker sends (the month the
--                             printed billing period of a utility bill ends in; null when none is printed). Owner and admin change it
--                             with public.set_invoice_competence_month while the invoice is in review or approved; every change is an
--                             audit_event (invoice.competence_month_set, before and after). No column grant: the procedure writes it.
--   invoice.utility_bill      the model read a utility or service bill (stored by extraction_complete; read by the review screen to
--                             preselect a centre named exactly «Utenze», never created).
--   public.extraction_complete  the 20261022130300 body with competence_month and utility_bill stored from the header.
--   app.fixed_cost_centres    the 20261209102000 body with the month test on coalesce(competence_month, invoice_date); every other rule
--                             (approved only, live lines, residual pro rata, counts_as_fixed) is unchanged.
--
-- No ledger, RLS policy or existing grant changes. extraction_complete and retry_extraction already overwrite extraction_error.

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

-- ---------------------------------------------------------------------------------------------------------------------
-- Competence month.

alter table public.invoice
  -- The model read a utility or service bill: the review screen preselects the «Utenze» centre (if one exists) for its lines.
  add column utility_bill boolean not null default false,
  add column competence_month date,
  add constraint invoice_competence_month_ck
    check (competence_month = date_trunc('month', competence_month)::date);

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
                      'recipe.versioned_by_connector', 'app_user.push_subscribed', 'app_user.push_unsubscribed',
                      'invoice.competence_month_set'));

-- Sets or clears (null) the competence month of an invoice in review or approved. Owner and admin only, the caller's tenant only;
-- p_month must be the first day of a month. A change writes one audit_event; setting the same value is a no-op.
create function public.set_invoice_competence_month(p_invoice uuid, p_month date) returns void
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
begin
  perform app.require_invoice_reviewer();
  perform app.require_feature('invoices', 'set_invoice_competence_month');
  if p_month is not null and p_month <> date_trunc('month', p_month)::date then
    raise exception 'invalid_request' using errcode = 'P0001';
  end if;
  select * into v from public.invoice i
   where i.id = p_invoice and i.tenant_id = (select app.tenant_id())
     for no key update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if v.status not in ('review', 'approved') then
    raise exception 'invoice_not_in_review' using errcode = 'P0001';
  end if;
  if v.competence_month is not distinct from p_month then
    return;
  end if;
  update public.invoice set competence_month = p_month where id = p_invoice;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after)
    values (v.tenant_id, 'invoice', v.id, 'invoice.competence_month_set',
            jsonb_build_object('competence_month', v.competence_month),
            jsonb_build_object('competence_month', p_month));
end
$$;
revoke all on function public.set_invoice_competence_month(uuid, date) from public, anon;
grant execute on function public.set_invoice_competence_month(uuid, date) to authenticated;

-- extraction_complete: signature and grants unchanged.
create or replace function public.extraction_complete(
  p_invoice uuid,
  p_claim_token uuid,
  p_result jsonb,
  p_model text
) returns public.invoice_status
  language plpgsql
  set search_path = ''
as $$
declare
  v public.invoice;
  h jsonb := p_result -> 'header';
  v_vat text := nullif(h ->> 'supplier_vat', '');
  v_name text := nullif(h ->> 'supplier_name', '');
  v_number text := nullif(h ->> 'number_raw', '');
  v_date date := nullif(h ->> 'invoice_date', '')::date;
  v_lock bigint;
  v_dup uuid;
  v_warn uuid;
  v_status public.invoice_status;
begin
  select * into v from public.invoice where id = p_invoice for update;
  if not found or v.status <> 'extracting' or v.claim_token is distinct from p_claim_token then
    raise exception 'stale_claim' using errcode = 'P0001';
  end if;

  insert into public.invoice_line (tenant_id, invoice_id, position, raw_description, supplier_code,
      qty, unit_raw, unit_price, line_amount, vat_rate, lot_code, expiry, field_confidence,
      checks, extracted, created_by)
    select v.tenant_id, p_invoice, e.ord::smallint, r.raw_description, r.supplier_code, r.qty,
           r.unit_raw, r.unit_price, r.line_amount, r.vat_rate, r.lot_code, r.expiry,
           coalesce(r.field_confidence, '{}'::jsonb), coalesce(r.checks, '{}'::text[]),
           coalesce(r.extracted, '{}'::jsonb), v.created_by
      from jsonb_array_elements(coalesce(p_result -> 'lines', '[]'::jsonb))
             with ordinality as e(elem, ord)
      cross join lateral jsonb_to_record(e.elem) as r(
        raw_description text, supplier_code text, qty numeric, unit_raw text, unit_price numeric,
        line_amount numeric, vat_rate numeric, lot_code text, expiry date,
        field_confidence jsonb, checks text[], extracted jsonb);

  if not v.duplicate_override then
    v_lock := app.invoice_dup_lock_key(v.tenant_id, v_vat, v_name, v_number, v_date);
    if v_lock is not null then
      -- Held until this transaction ends, so a concurrent extraction of the same invoice waits
      -- here and then sees this one's committed result.
      perform pg_advisory_xact_lock(v_lock);
      if v_vat is not null then
        v_dup := app.find_duplicate_invoice_in(v.tenant_id, v_vat, v_number, v_date, p_invoice);
      else
        v_warn := app.find_name_duplicate_invoice_in(
          v.tenant_id, v_name, v_number, v_date, p_invoice);
      end if;
    end if;
  end if;
  v_status := case when v_dup is not null then 'duplicate' else 'review' end;

  update public.invoice
     set status = v_status,
         duplicate_of = v_dup,
         duplicate_warning_of = v_warn,
         supplier_vat = v_vat,
         supplier_name = v_name,
         number_raw = v_number,
         invoice_date = v_date,
         due_date = nullif(h ->> 'due_date', '')::date,
         payment_terms = nullif(h ->> 'payment_terms', ''),
         net_total = (h ->> 'net_total')::numeric,
         vat_total = (h ->> 'vat_total')::numeric,
         gross_total = (h ->> 'gross_total')::numeric,
         -- 20261212100000: the suggested competence month (null when none was read).
         competence_month = nullif(h ->> 'competence_month', '')::date,
         utility_bill = coalesce((h ->> 'utility_bill')::boolean, false),
         totals_diff = (p_result ->> 'totals_diff')::numeric,
         gate_flags = coalesce(
           array(select jsonb_array_elements_text(p_result -> 'gate_flags')), '{}'::text[]),
         field_confidence = p_result -> 'field_confidence',
         extraction_json = p_result -> 'extraction_json',
         extraction_model = p_model,
         extraction_error = null,
         next_attempt_at = null,
         claim_token = null,
         extracted_at = now()
   where id = p_invoice;

  perform app.automap_invoice(p_invoice);
  return v_status;
end
$$;


create or replace function app.fixed_cost_centres(p_tenant uuid, p_month date)
  returns table (cost_centre_id uuid, name text, net_eur numeric)
  language sql stable
  set search_path = ''
as $$
  with inv as (
    -- No allocation without a net_total or with Σ lines 0: the line counts as before.
    select i.id, i.tenant_id,
           case when i.net_total is not null and t.lines <> 0 then i.net_total end as net_total,
           case when i.net_total is not null and t.lines <> 0 then t.lines end as lines
      from public.invoice i
      cross join lateral (
        select coalesce(sum(a.line_amount), 0) as lines
          from public.invoice_line a
         where a.tenant_id = i.tenant_id and a.invoice_id = i.id
           and a.split_at is null and a.superseded_at is null) t
     where i.tenant_id = p_tenant
       and i.status = 'approved'
       -- 20261212100000: the competence month when set, else the invoice date (as before).
       and coalesce(i.competence_month, i.invoice_date) >= p_month
       and coalesce(i.competence_month, i.invoice_date) < (p_month + interval '1 month')::date
  )
  select c.id, c.name,
         -- Multiply before dividing, so 769.23 × 800 / 769.23 is exactly 800.
         sum(coalesce(n.net * inv.net_total / inv.lines, n.net))
    from inv
    join public.invoice_line l on l.tenant_id = inv.tenant_id and l.invoice_id = inv.id
    -- The line net of the credited quantity, as in 20261209101900.
    cross join lateral (select l.line_amount - case when l.qty > 0 then l.credit_qty * l.line_amount / l.qty else 0 end as net) n
    join public.cost_centre c on c.tenant_id = l.tenant_id and c.id = l.cost_centre_id
   where not l.is_stock and l.split_at is null and l.superseded_at is null
     and c.counts_as_fixed
   group by c.id, c.name
$$;

revoke all on function app.fixed_cost_centres(uuid, date) from public, anon, authenticated, service_role;
