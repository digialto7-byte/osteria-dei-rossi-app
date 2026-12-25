-- MCP connector, invoice tools (docs/plans/2026-12-24-mcp-invoice-writes.md; founder 2026-12-24; lead V9 OK 2026-12-24 with five additions):
-- the read fattura_dettaglio and the two-step writes correggi_fattura, approva_fattura and segna_pagata.
--   app.connector_invoice_tools()        the three writes; app.connector_write_tools() and app.connector_tools() gain them.
--   app.connector_patch_shape(...)       keys, types and bounds of a patch, as the review routes' zod schemas (review-schemas.ts).
--   app.connector_invoice_body(...)      the strict body of each write (hidden text refused, ids only, never a name as a target).
--   app.connector_invoice_header / _lines / _blockers
--                                        one invoice as the tools show it. Quantities to receive, unit costs and credits are app.approval_lines',
--                                        the blockers app.approval_blockers': no formula of its own.
--   app.connector_invoice_detail(args)   fattura_dettaglio: header, lines (100 a page), blockers, look-alike, the approval preview of
--                                        public.invoice_approval_preview, the payable, the venue's locations and cost centres. Owner or admin first.
--   app.connector_invoice_state(...)     SHA-256 of everything a write starts from: the invoice, its lines, supplier, supplier items (packs),
--                                        ingredients, cost centres, active locations and payable.
--   app.connector_invoice_apply(...)     runs the EXISTING public procedures (review_set_supplier, set_invoice_competence_month, review_update_line,
--                                        review_update_header, approve_invoice, set_payable_status) under the per-call context, writes the connector
--                                        audit row and answers what was written. Its answer holds stable values only (no new id, time or sequence).
--   public.connector_write_prepare / public.connector_write_commit
--                                        20261208102300's text plus the invoice tools: prepare stores the digest of the state and of the preview;
--                                        commit locks the invoice, refuses if the state differs, runs the write, and rolls it back if the result is
--                                        not the preview (invoice_changed). A blocked approval answers approval_blocked with the blockers, no token.
--   app.connector_write_code             20261212100100's text plus the invoice codes; feature_disabled is now `forbidden` (it was invalid_request).
--   app.connector_dispatch               20261208102300's text plus the fattura_dettaglio branch.
--   public.audit_event                   invoice.corrected_by_connector, invoice.approved_by_connector, payable.paid_by_connector: created_by is the
--                                        member who granted the connector, after.grantId the grant. The procedures' own audit rows stay.
--   public.connector_grant.consent_version
--                                        which consent text the person accepted: 1 (every grant so far, a page that named only bookings as a write) or
--                                        2 (the page that names the invoice writes). The guard makes it immutable like the rest of the row.
--   public.connector_grant(…, version)   20261208101400's text plus the version of the text the page showed, 1 when the caller does not say (so an old page
--                                        never gives version 2). Dropped and created again: the signature gains a defaulted parameter.
--   public.connector_call_begin          20261208101700's text plus one refusal: the four invoice tools on a grant of version 1 are reconsent_required,
--                                        logged, before anything about an invoice is read (lead ruling 2026-12-25). It is the first statement of the read,
--                                        of prepare and of commit, so the rule lives in one place. Every other tool is unaffected.
-- No new path, ledger or RLS change.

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
                      'invoice.competence_month_set', 'ingredient.merged',
                      'invoice.corrected_by_connector', 'invoice.approved_by_connector', 'payable.paid_by_connector'));

create function app.connector_invoice_tools() returns text[] language sql immutable set search_path = '' as $$
  select array['correggi_fattura', 'approva_fattura', 'segna_pagata']
$$;
revoke all on function app.connector_invoice_tools() from public, anon, authenticated, service_role;

alter table public.connector_grant
  add column consent_version integer not null default 1 constraint connector_grant_consent_version_check check (consent_version between 1 and 2);

drop function public.connector_grant(uuid, text, text);
create function public.connector_grant(p_tenant uuid, p_client_id text, p_client_name text, p_consent_version integer default 1) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_member uuid;
  v_id uuid;
  v_granted timestamptz;
  v_expires timestamptz;
  r record;
begin
  if p_tenant is null or length(btrim(coalesce(p_client_id, ''))) not between 1 and 200
     or length(btrim(coalesce(p_client_name, ''))) not between 1 and 100
     or p_consent_version is null or p_consent_version not between 1 and 2 then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  if app.jwt_aal() <> 'aal2' then
    raise exception 'mfa_required' using errcode = 'P0001';
  end if;
  select u.id into v_member from public.app_user u
   where u.auth_id = auth.uid() and u.tenant_id = p_tenant and u.is_active and u.login_method = 'email'
     and u.role = any (app.connector_roles());
  if v_member is null then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if not app.connector_enabled(p_tenant) then
    raise exception 'connector_disabled' using errcode = 'P0001';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('connector-grant:' || auth.uid()::text, 0));
  if (select count(*) from public.connector_grant g where g.auth_id = auth.uid() and g.granted_at > clock_timestamp() - interval '1 hour')
     >= app.connector_grant_hourly_cap() then
    raise exception 'rate_limited' using errcode = 'P0001';
  end if;
  -- At most one live grant per login and client (review of PR 1): the hook takes the newest, so an older live one would be next in line after a
  -- revocation, in this venue or another (F6). Each earlier live grant is revoked here, by its own member row, with reason superseded.
  for r in select g.id, g.tenant_id, g.app_user_id from public.connector_grant g
            where g.auth_id = auth.uid() and g.client_id = btrim(p_client_id) and g.revoked_at is null and g.expires_at > clock_timestamp()
            for update loop
    update public.connector_grant set revoked_at = clock_timestamp(), revoked_by = r.app_user_id where id = r.id;
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
      values (r.tenant_id, 'connector_grant', r.id, 'connector_grant.revoked', jsonb_build_object('by', 'self', 'reason', 'superseded'), r.app_user_id);
  end loop;
  v_granted := clock_timestamp();
  v_expires := v_granted + make_interval(days => app.connector_grant_days());
  insert into public.connector_grant (tenant_id, auth_id, app_user_id, client_id, client_name, granted_at, expires_at, consent_version)
    values (p_tenant, auth.uid(), v_member, btrim(p_client_id), btrim(p_client_name), v_granted, v_expires, p_consent_version)
    returning id into v_id;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (p_tenant, 'connector_grant', v_id, 'connector_grant.created',
            jsonb_build_object('client', btrim(p_client_name), 'expires_at', v_expires), v_member);
  return jsonb_build_object('id', v_id, 'expiresAt', v_expires);
end
$$;
revoke all on function public.connector_grant(uuid, text, text, integer) from public, anon, authenticated, service_role;
grant execute on function public.connector_grant(uuid, text, text, integer) to authenticated;

create or replace function public.connector_call_begin(p_tool text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  g record;
  latest record;
  v_code text;
  v_limits jsonb := app.connector_limits();
begin
  if not app.is_connector() then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  select * into g from app.connector_grant_live();
  if not found then
    -- Why not, for the error the route maps (no row is logged without a grant: a log row needs its tenant and grant).
    select c.id, c.tenant_id, c.revoked_at, c.expires_at into latest from public.connector_grant c
     where c.auth_id = auth.uid() and c.client_id = auth.jwt() ->> 'client_id' order by c.granted_at desc limit 1;
    v_code := case
      when latest.id is null or latest.revoked_at is not null then 'connector_not_granted'
      when not app.connector_enabled(latest.tenant_id) then 'connector_disabled'
      when latest.expires_at <= clock_timestamp() then 'connector_grant_expired'
      else 'connector_not_granted' end;
    return jsonb_build_object('ok', false, 'code', v_code);
  end if;

  perform pg_advisory_xact_lock(hashtextextended('connector-call:' || g.tenant_id::text, 0));
  if nullif(p_tool, '') is null or not (p_tool = any (app.connector_tools())) then
    v_code := 'invalid_request';
  elsif (select count(*) from app.connector_call c where c.grant_id = g.grant_id and c.created_at > clock_timestamp() - interval '1 minute')
        >= (v_limits ->> 'grantPerMinute')::int
     or (select count(*) from app.connector_call c where c.tenant_id = g.tenant_id and c.outcome = 'ok' and c.created_at > clock_timestamp() - interval '1 hour')
        >= (v_limits ->> 'tenantPerHour')::int
     or (select count(*) from app.connector_call c where c.tenant_id = g.tenant_id and c.outcome = 'ok' and c.created_at > clock_timestamp() - interval '1 day')
        >= (v_limits ->> 'tenantPerDay')::int then
    v_code := 'rate_limited';
  elsif (p_tool = 'fattura_dettaglio' or p_tool = any (app.connector_invoice_tools()))
        and (select c.consent_version from public.connector_grant c where c.id = g.grant_id) < 2 then
    v_code := 'reconsent_required';
  end if;

  insert into app.connector_call (tenant_id, auth_id, grant_id, tool, outcome)
    values (g.tenant_id, auth.uid(), g.grant_id, left(coalesce(nullif(p_tool, ''), '(none)'), 64), coalesce('refused:' || v_code, 'ok'));
  if v_code is not null then
    return jsonb_build_object('ok', false, 'code', v_code);
  end if;
  return jsonb_build_object('ok', true, 'tenantId', g.tenant_id, 'role', g.role, 'grantId', g.grant_id, 'expiresAt', g.expires_at);
end
$$;

create or replace function app.connector_write_tools() returns text[] language sql immutable set search_path = '' as $$
  select array['crea_ingrediente', 'prezzo_ingrediente', 'crea_ricetta', 'nuova_versione_ricetta', 'correggi_fattura', 'approva_fattura', 'segna_pagata']
$$;

create or replace function app.connector_tools() returns text[] language sql immutable set search_path = '' as $$
  select array['costi_contesto', 'oggi_riepilogo', 'kpi_periodo', 'prenotazioni_coperti', 'vendite_articoli', 'lista_spinta', 'magazzino',
               'costi_piatti', 'costi_ingredienti', 'fornitori', 'estratto_fornitore', 'fatture', 'scadenze', 'disponibilita', 'crea_prenotazione',
               'ricette', 'crea_ingrediente', 'prezzo_ingrediente', 'crea_ricetta', 'nuova_versione_ricetta', 'fattura_dettaglio', 'correggi_fattura',
               'approva_fattura', 'segna_pagata']
$$;

alter table app.connector_write_pending
  add column state_digest text,
  add column preview_digest text,
  drop constraint connector_write_pending_tool_check,
  add constraint connector_write_pending_tool_check check (tool in ('crea_ingrediente', 'prezzo_ingrediente', 'crea_ricetta', 'nuova_versione_ricetta',
                                                                    'correggi_fattura', 'approva_fattura', 'segna_pagata')),
  -- An invoice write without its digests could never be checked at the commit.
  add constraint connector_write_pending_digest_ck check (
    tool not in ('correggi_fattura', 'approva_fattura', 'segna_pagata') or (state_digest is not null and preview_digest is not null));

-- Checks one object against {key: type}; a type ending in ? takes null. Raises 22023 on an unknown key, a wrong type or a value out of bounds.
create function app.connector_patch_shape(p jsonb, p_spec jsonb) returns void
  language plpgsql
  immutable
  set search_path = ''
as $$
declare
  k text;
  v jsonb;
  t text;
  s text;
  n numeric;
  ok boolean;
begin
  if p is null or jsonb_typeof(p) <> 'object' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  for k, v in select * from jsonb_each(p) loop
    t := p_spec ->> k;
    if t is null then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    if jsonb_typeof(v) = 'null' then
      if t not like '%?' then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
      continue;
    end if;
    t := rtrim(t, '?');
    s := v #>> '{}';
    if t in ('amount', 'positive', 'total', 'percent') then
      ok := jsonb_typeof(v) = 'number';
      if ok then
        n := s::numeric;
        ok := n = round(n, 4) and n >= 0 and (t <> 'positive' or n > 0)
              and n <= case t when 'total' then 10000000 when 'percent' then 100 else 1000000 end;
      end if;
    elsif t in ('text30', 'text64') then
      ok := jsonb_typeof(v) = 'string' and length(btrim(s)) <= substr(t, 5)::int;
    elsif t = 'date' then
      ok := jsonb_typeof(v) = 'string' and s ~ '^\d{4}-\d{2}-\d{2}$' and s::date is not null;
    elsif t = 'month' then
      ok := jsonb_typeof(v) = 'string' and s ~ '^\d{4}-\d{2}-01$' and s::date is not null;
    elsif t = 'uuid' then
      ok := jsonb_typeof(v) = 'string' and s::uuid is not null;
    elsif t = 'boolean' then
      ok := jsonb_typeof(v) = 'boolean';
    elsif t = 'true' then
      ok := v = 'true'::jsonb;
    elsif t = 'measure' then
      ok := jsonb_typeof(v) = 'string' and s in ('kg', 'g', 'l', 'ml', 'pz');
    elsif t = 'unit' then
      ok := jsonb_typeof(v) = 'string' and s in ('kg', 'g', 'l', 'ml', 'pz', 'conf');
    elsif t = 'object' then
      ok := jsonb_typeof(v) = 'object';
    elsif t = 'array' then
      ok := jsonb_typeof(v) = 'array';
    else
      ok := false;
    end if;
    if not coalesce(ok, false) then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
  end loop;
end
$$;
revoke all on function app.connector_patch_shape(jsonb, jsonb) from public, anon, authenticated, service_role;

create function app.connector_invoice_body(p_tool text, p_body jsonb) returns jsonb
  language plpgsql
  immutable
  set search_path = ''
as $$
declare
  l jsonb;
begin
  if p_body is null or jsonb_typeof(p_body) <> 'object' or length(p_body::text) > 65536 or app.connector_hidden_text(p_body)
     or not p_body ? 'invoiceId' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  case p_tool
    when 'correggi_fattura' then
      perform app.connector_patch_shape(p_body, '{"invoiceId": "uuid", "supplierId": "uuid", "competenceMonth": "month?", "header": "object", "lines": "array"}');
      if p_body - 'invoiceId' = '{}'::jsonb then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
      if p_body ? 'header' then
        perform app.connector_patch_shape(p_body -> 'header',
          '{"number": "text64?", "date": "date?", "dueDate": "date?", "netTotal": "total?", "vatTotal": "total?", "grossTotal": "total?"}');
        if p_body -> 'header' = '{}'::jsonb then
          raise exception 'invalid_request' using errcode = '22023';
        end if;
      end if;
      if p_body ? 'lines' then
        if jsonb_array_length(p_body -> 'lines') not between 1 and 50
           or (select count(distinct x ->> 'lineId') from jsonb_array_elements(p_body -> 'lines') x) <> jsonb_array_length(p_body -> 'lines') then
          raise exception 'invalid_request' using errcode = '22023';
        end if;
        for l in select x from jsonb_array_elements(p_body -> 'lines') x loop
          perform app.connector_patch_shape(l,
            '{"lineId": "uuid", "qty": "amount", "unit": "unit?", "unitPrice": "amount?", "lineAmount": "amount", "vatRate": "percent?",
              "supplierCode": "text64?", "ingredientId": "uuid?", "pack": "object", "isStock": "boolean", "costCentreId": "uuid?",
              "creditQty": "amount", "lotCode": "text64?", "expiry": "date?", "reviewed": "true"}');
          if l - 'lineId' = '{}'::jsonb then
            raise exception 'invalid_request' using errcode = '22023';
          end if;
          if l ? 'pack' then
            perform app.connector_patch_shape(l -> 'pack', '{"count": "positive", "size": "positive", "unit": "measure", "label": "text30?"}');
          end if;
        end loop;
      end if;
    when 'approva_fattura' then
      perform app.connector_patch_shape(p_body, '{"invoiceId": "uuid", "locationId": "uuid"}');
    when 'segna_pagata' then
      perform app.connector_patch_shape(p_body, '{"invoiceId": "uuid", "paidOn": "date"}');
      if not p_body ? 'paidOn' then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
    else
      raise exception 'invalid_request' using errcode = '22023';
  end case;
  return p_body;
end
$$;
revoke all on function app.connector_invoice_body(text, jsonb) from public, anon, authenticated, service_role;

create function app.connector_digest(p jsonb) returns text
  language sql
  immutable
  set search_path = ''
as $$
  select encode(extensions.digest(convert_to(p::text, 'UTF8'), 'sha256'), 'hex')
$$;
revoke all on function app.connector_digest(jsonb) from public, anon, authenticated, service_role;

create function app.connector_invoice_header(p_tenant uuid, p_invoice uuid) returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select jsonb_build_object(
           'invoiceId', i.id, 'status', i.status, 'supplierId', i.supplier_id, 'supplier', s.name, 'supplierVat', i.supplier_vat,
           'printedSupplier', i.supplier_name, 'number', i.number_raw, 'date', i.invoice_date, 'dueDate', i.due_date,
           'netTotal', i.net_total, 'vatTotal', i.vat_total, 'grossTotal', i.gross_total,
           'linesTotal', (select coalesce(sum(l.line_amount), 0) from public.invoice_line l
                           where l.tenant_id = p_tenant and l.invoice_id = i.id and l.split_at is null and l.superseded_at is null),
           'totalsDiff', (select t.diff from app.totals_gate(i.id) t),
           'competenceMonth', i.competence_month, 'utilityBill', i.utility_bill, 'flags', to_jsonb(i.gate_flags))
    from public.invoice i
    left join public.supplier s on s.tenant_id = i.tenant_id and s.id = i.supplier_id
   where i.tenant_id = p_tenant and i.id = p_invoice
$$;
revoke all on function app.connector_invoice_header(uuid, uuid) from public, anon, authenticated, service_role;

-- The lines that are still in force (a split parent with its parts; the parts are what is received).
create function app.connector_invoice_lines(p_tenant uuid, p_invoice uuid) returns table (line_id uuid, ord bigint, item jsonb)
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select l.id, row_number() over (order by l.position, l.sub_position),
         jsonb_build_object(
           'lineId', l.id, 'position', l.position, 'subPosition', l.sub_position, 'isSplit', l.split_at is not null, 'description', l.raw_description,
           'supplierCode', l.supplier_code, 'qty', l.qty, 'unit', l.unit, 'printedUnit', l.unit_raw, 'unitPrice', l.unit_price,
           'lineAmount', l.line_amount, 'vatRate', l.vat_rate, 'isStock', l.is_stock, 'ingredientId', l.ingredient_id, 'ingredient', g.name,
           'suggestedIngredientId', l.suggested_ingredient_id, 'suggestedIngredient', sg.name,
           'packCount', si.pack_count, 'packSize', si.pack_qty, 'packUnit', si.pack_unit, 'packLabel', si.pack_label,
           'costCentreId', l.cost_centre_id, 'costCentre', c.name, 'creditQty', l.credit_qty, 'creditedAmount', a.credited_amount,
           'lotCode', l.lot_code, 'expiry', l.expiry, 'reviewed', l.reviewed_at is not null, 'checks', to_jsonb(l.checks),
           -- Approved: what the ledger holds, whatever the pack says today. Not decided yet: what an approval would post. Rejected: nothing.
           'receivedQty', case when i.status = 'approved' then m.qty when i.status in ('review', 'duplicate') then a.received_qty end,
           'baseUnit', case when i.status = 'approved' then r.base_unit when i.status in ('review', 'duplicate') then a.base_unit end,
           'unitCostEur', case when i.status = 'approved' then m.unit_cost when i.status in ('review', 'duplicate') then a.unit_price end)
    from public.invoice_line l
    join public.invoice i on i.tenant_id = l.tenant_id and i.id = l.invoice_id
    left join public.raw_lot r on r.tenant_id = p_tenant and r.invoice_line_id = l.id
    left join public.stock_movement m on m.tenant_id = p_tenant and m.raw_lot_id = r.id and m.type = 'receipt' and m.ref_type = 'invoice_line' and m.ref_id = l.id
    left join public.ingredient g on g.tenant_id = p_tenant and g.id = l.ingredient_id
    left join public.ingredient sg on sg.tenant_id = p_tenant and sg.id = l.suggested_ingredient_id
    left join public.supplier_item si on si.tenant_id = p_tenant and si.id = l.supplier_item_id
    left join public.cost_centre c on c.tenant_id = p_tenant and c.id = l.cost_centre_id
    left join app.approval_lines(p_invoice) a on a.line_id = l.id
   where l.tenant_id = p_tenant and l.invoice_id = p_invoice and l.superseded_at is null
$$;
revoke all on function app.connector_invoice_lines(uuid, uuid) from public, anon, authenticated, service_role;

-- app.approval_blockers' list with the look-alike resolved: what the person compares before "Non è un doppione" in the app.
create function app.connector_invoice_blockers(p_tenant uuid, p_blockers jsonb) returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('code', b.e -> 'code', 'lineIds', b.e -> 'lineIds', 'lookAlike',
           (select jsonb_build_object('invoiceId', i.id, 'number', i.number_raw, 'date', i.invoice_date, 'grossTotal', i.gross_total, 'status', i.status)
              from public.invoice i where i.tenant_id = p_tenant and i.id = (b.e ->> 'partnerId')::uuid)) order by b.ord), '[]'::jsonb)
    from jsonb_array_elements(p_blockers) with ordinality b (e, ord)
$$;
revoke all on function app.connector_invoice_blockers(uuid, jsonb) from public, anon, authenticated, service_role;

create function app.connector_invoice_detail(p_args jsonb) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  a jsonb := app.connector_args(p_args, '{id,locationId,page}');
  v_tenant uuid := app.tenant_id();
  v_id uuid := (a ->> 'id')::uuid;
  v_page integer := coalesce((a ->> 'page')::integer, 1);
  v_header jsonb;
  v_preview jsonb;
  v_count bigint;
begin
  -- Costs: the review screen's roles, first.
  perform app.require_invoice_reviewer();
  if v_id is null or v_page < 1 then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_header := app.connector_invoice_header(v_tenant, v_id);
  if v_header is null then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  v_preview := public.invoice_approval_preview(v_id, (a ->> 'locationId')::uuid);
  select count(*) into v_count from app.connector_invoice_lines(v_tenant, v_id);
  return v_header || jsonb_build_object(
    'blockers', app.connector_invoice_blockers(v_tenant, v_preview -> 'blockers'),
    'receiptDate', v_preview -> 'receiptDate',
    -- Only while it can still be approved; from then on the payable says it.
    'toPay', case when v_header ->> 'status' in ('review', 'duplicate') then v_preview -> 'payable' end,
    'payable', (select jsonb_build_object('id', p.id, 'status', p.status, 'amount', p.amount, 'creditedAmount', p.credited_amount,
                                          'dueDate', p.due_date, 'paidOn', p.paid_on)
                  from public.payable p where p.tenant_id = v_tenant and p.invoice_id = v_id),
    'locations', v_preview -> 'locations',
    'costCentres', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) order by c.name collate "C", c.id), '[]'::jsonb)
                      from public.cost_centre c where c.tenant_id = v_tenant and c.is_active),
    'page', v_page, 'pages', greatest(1, ceil(v_count / 100.0)::integer), 'linesCount', v_count,
    'lines', (select coalesce(jsonb_agg(l.item order by l.ord), '[]'::jsonb) from app.connector_invoice_lines(v_tenant, v_id) l
               where l.ord > (v_page - 1) * 100::bigint and l.ord <= v_page * 100::bigint));
end
$$;
revoke all on function app.connector_invoice_detail(jsonb) from public, anon, authenticated, service_role;

create function app.connector_invoice_state(p_tenant uuid, p_invoice uuid) returns text
  language sql
  stable
  security definer
  set search_path = ''
as $$
  with l as (select * from public.invoice_line x where x.tenant_id = p_tenant and x.invoice_id = p_invoice)
  select app.connector_digest(jsonb_build_object(
    'invoice', (select to_jsonb(i) - 'extraction_json' - 'field_confidence' from public.invoice i where i.tenant_id = p_tenant and i.id = p_invoice),
    'lines', (select jsonb_agg(to_jsonb(l) - 'extracted' - 'field_confidence' - 'xml_details' order by l.id) from l),
    'supplier', (select jsonb_build_array(s.id, s.name, s.vat_number, s.payment_terms_days, s.is_active)
                   from public.supplier s join public.invoice i on i.tenant_id = s.tenant_id and i.supplier_id = s.id
                  where i.tenant_id = p_tenant and i.id = p_invoice),
    'items', (select jsonb_agg(jsonb_build_array(si.id, si.ingredient_id, si.pack_count, si.pack_qty, si.pack_unit, si.pack_label, si.is_active) order by si.id)
                from public.supplier_item si where si.tenant_id = p_tenant and si.id in (select l.supplier_item_id from l)),
    'ingredients', (select jsonb_agg(jsonb_build_array(g.id, g.name, g.base_unit, g.is_active, g.merged_into) order by g.id)
                      from public.ingredient g where g.tenant_id = p_tenant and g.id in (select l.ingredient_id from l)),
    'centres', (select jsonb_agg(jsonb_build_array(c.id, c.name, c.is_active) order by c.id)
                  from public.cost_centre c where c.tenant_id = p_tenant and c.id in (select l.cost_centre_id from l)),
    'locations', (select jsonb_agg(jsonb_build_array(x.id, x.name) order by x.id) from public.location x where x.tenant_id = p_tenant and x.is_active),
    'payable', (select to_jsonb(p) from public.payable p where p.tenant_id = p_tenant and p.invoice_id = p_invoice)))
$$;
revoke all on function app.connector_invoice_state(uuid, uuid) from public, anon, authenticated, service_role;

-- Every field of p_fields that differs, as [{field, from, to}] in the order given.
create function app.connector_invoice_changes(p_from jsonb, p_to jsonb, p_fields text[]) returns jsonb
  language sql
  immutable
  set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('field', f.k, 'from', coalesce(p_from -> f.k, 'null'), 'to', coalesce(p_to -> f.k, 'null')) order by f.ord), '[]'::jsonb)
    from unnest(p_fields) with ordinality f (k, ord)
   where coalesce(p_from -> f.k, 'null') <> coalesce(p_to -> f.k, 'null')
$$;
revoke all on function app.connector_invoice_changes(jsonb, jsonb, text[]) from public, anon, authenticated, service_role;

create function app.connector_invoice_header_patch(p_invoice uuid, p_header jsonb) returns void
  language sql
  volatile
  security definer
  set search_path = ''
as $$
  select public.review_update_header(p_invoice, (
    select jsonb_object_agg(case e.key when 'number' then 'number_raw' when 'date' then 'invoice_date' when 'dueDate' then 'due_date'
                                       when 'netTotal' then 'net_total' when 'vatTotal' then 'vat_total' when 'grossTotal' then 'gross_total' end, e.value)
      from jsonb_each(p_header) e))
$$;
revoke all on function app.connector_invoice_header_patch(uuid, jsonb) from public, anon, authenticated, service_role;

-- Between two steps of one correction: an invoice that has just become a duplicate takes no further step, so the refusal says so and names the look-alike.
create function app.connector_invoice_still_open(p_tenant uuid, p_invoice uuid) returns void
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
begin
  if exists (select 1 from public.invoice i where i.tenant_id = p_tenant and i.id = p_invoice and i.status = 'duplicate') then
    raise exception 'correction_makes_duplicate' using errcode = 'P0001',
      detail = app.connector_invoice_blockers(p_tenant, app.approval_blockers(p_invoice, null))::text;
  end if;
end
$$;
revoke all on function app.connector_invoice_still_open(uuid, uuid) from public, anon, authenticated, service_role;

create function app.connector_invoice_correct(p_body jsonb, p_grant uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
  v_id uuid := (p_body ->> 'invoiceId')::uuid;
  v_before jsonb := app.connector_invoice_header(v_tenant, v_id);
  v_after jsonb;
  v_lines jsonb;
  v_others integer;
  v_header jsonb;
  v_changes jsonb;
  v_packs jsonb;
  l jsonb;
begin
  if v_before is null then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  select jsonb_object_agg(x.line_id, x.item) into v_lines from app.connector_invoice_lines(v_tenant, v_id) x;
  select count(*) into v_others from public.invoice_line x join public.invoice i on i.tenant_id = x.tenant_id and i.id = x.invoice_id
   where x.tenant_id = v_tenant and x.invoice_id <> v_id and i.status = 'review' and x.ingredient_id is not null;
  -- The packs that other invoices in review use now.
  select coalesce(jsonb_object_agg(si.id, jsonb_build_array(si.pack_count, si.pack_qty, si.pack_unit)), '{}'::jsonb) into v_packs
    from public.supplier_item si
   where si.tenant_id = v_tenant and exists (
           select 1 from public.invoice_line x join public.invoice i on i.tenant_id = x.tenant_id and i.id = x.invoice_id
            where x.tenant_id = v_tenant and x.supplier_item_id = si.id and x.invoice_id <> v_id and i.status = 'review' and x.superseded_at is null);

  -- The supplier and the header (number, date) can each move the invoice to duplicate, which locks it. With a new supplier: the header first, so the
  -- supplier's check sees the final number and date, then the lines (its change clears their mappings). Without one: the header last.
  if p_body ? 'supplierId' then
    if p_body ? 'header' then
      perform app.connector_invoice_header_patch(v_id, p_body -> 'header');
      perform app.connector_invoice_still_open(v_tenant, v_id);
    end if;
    perform public.review_set_supplier(v_id, (p_body ->> 'supplierId')::uuid, null);
    if p_body ?| array['competenceMonth', 'lines'] then
      perform app.connector_invoice_still_open(v_tenant, v_id);
    end if;
  end if;
  if p_body ? 'competenceMonth' then
    perform public.set_invoice_competence_month(v_id, (p_body ->> 'competenceMonth')::date);
  end if;
  for l in select x from jsonb_array_elements(coalesce(p_body -> 'lines', '[]'::jsonb)) x loop
    perform public.review_update_line(v_id, (l ->> 'lineId')::uuid, (
      select jsonb_object_agg(case e.key when 'unitPrice' then 'unit_price' when 'lineAmount' then 'line_amount' when 'vatRate' then 'vat_rate'
                                         when 'supplierCode' then 'supplier_code' when 'ingredientId' then 'ingredient_id' when 'isStock' then 'is_stock'
                                         when 'costCentreId' then 'cost_centre_id' when 'creditQty' then 'credit_qty' when 'lotCode' then 'lot_code'
                                         else e.key end, e.value)
        from jsonb_each(l - 'lineId') e));
  end loop;
  if p_body ? 'header' and not p_body ? 'supplierId' then
    perform app.connector_invoice_header_patch(v_id, p_body -> 'header');
  end if;

  v_after := app.connector_invoice_header(v_tenant, v_id);
  v_header := app.connector_invoice_changes(v_before, v_after,
    array['status', 'supplierId', 'supplier', 'supplierVat', 'number', 'date', 'dueDate', 'netTotal', 'vatTotal', 'grossTotal', 'competenceMonth']);
  select coalesce(jsonb_agg(jsonb_build_object('lineId', d.line_id, 'position', d.item -> 'position', 'description', d.item -> 'description',
                                               'changes', d.changes) order by d.ord), '[]'::jsonb) into v_changes
    from (select x.*, app.connector_invoice_changes(v_lines -> x.line_id::text, x.item,
                   array['qty', 'unit', 'unitPrice', 'lineAmount', 'vatRate', 'supplierCode', 'isStock', 'ingredient', 'packCount', 'packSize', 'packUnit',
                         'packLabel', 'costCentre', 'creditQty', 'lotCode', 'expiry', 'reviewed', 'receivedQty', 'baseUnit', 'unitCostEur']) as changes
            from app.connector_invoice_lines(v_tenant, v_id) x) d
   where d.changes <> '[]'::jsonb;

  -- The review procedures write no audit row for a header or a line, so this one keeps what changed (no document text). Nothing changed: no row.
  if v_header <> '[]'::jsonb or v_changes <> '[]'::jsonb then
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
      values (v_tenant, 'invoice', v_id, 'invoice.corrected_by_connector',
              jsonb_build_object('grantId', p_grant, 'header', v_header,
                                 'lines', (select coalesce(jsonb_agg(x - 'description'), '[]'::jsonb) from jsonb_array_elements(v_changes) x)),
              app.app_user_id());
  end if;
  return jsonb_build_object(
    'notice', case when v_after ->> 'status' = 'duplicate' then 'becomes_duplicate' when v_after ->> 'status' = 'approved' then 'approved_month_only' end,
    -- An approved invoice: the months whose fixed costs lose and gain it (app.fixed_cost_centres' month: the competence month, else the invoice date's).
    'monthTotals', case when v_after ->> 'status' = 'approved' then jsonb_build_object(
      'from', left(coalesce(v_before ->> 'competenceMonth', v_before ->> 'date'), 7), 'to', left(coalesce(v_after ->> 'competenceMonth', v_after ->> 'date'), 7)) end,
    'invoice', v_after, 'headerChanges', v_header, 'lineChanges', v_changes,
    'otherInvoicesLinesMapped', (select count(*) from public.invoice_line x join public.invoice i on i.tenant_id = x.tenant_id and i.id = x.invoice_id
                                  where x.tenant_id = v_tenant and x.invoice_id <> v_id and i.status = 'review' and x.ingredient_id is not null) - v_others,
    'otherInvoicesLinesRepacked', (select count(*) from public.invoice_line x
                                     join public.invoice i on i.tenant_id = x.tenant_id and i.id = x.invoice_id
                                     join public.supplier_item si on si.tenant_id = x.tenant_id and si.id = x.supplier_item_id
                                    where x.tenant_id = v_tenant and x.invoice_id <> v_id and i.status = 'review' and x.superseded_at is null
                                      and v_packs -> si.id::text <> jsonb_build_array(si.pack_count, si.pack_qty, si.pack_unit)),
    'blockers', case when v_after ->> 'status' = 'approved' then '[]'::jsonb
                     else app.connector_invoice_blockers(v_tenant, app.approval_blockers(v_id, null)) end);
end
$$;
revoke all on function app.connector_invoice_correct(jsonb, uuid) from public, anon, authenticated, service_role;

create function app.connector_invoice_approve(p_body jsonb, p_grant uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
  v_id uuid := (p_body ->> 'invoiceId')::uuid;
  v_location uuid := (p_body ->> 'locationId')::uuid;
  v_status text;
  v_blockers jsonb;
  p public.payable;
begin
  select i.status::text into v_status from public.invoice i where i.tenant_id = v_tenant and i.id = v_id;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if v_status not in ('review', 'duplicate') then
    raise exception 'invoice_not_in_review' using errcode = 'P0001';
  end if;
  -- approve_invoice raises the first blocker only; the person needs them all. It checks again under its own locks.
  v_blockers := app.approval_blockers(v_id, v_location);
  if v_blockers <> '[]'::jsonb then
    raise exception 'approval_blocked' using errcode = 'P0001', detail = app.connector_invoice_blockers(v_tenant, v_blockers)::text;
  end if;
  perform public.approve_invoice(v_id, v_location);
  select * into strict p from public.payable x where x.tenant_id = v_tenant and x.invoice_id = v_id;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'invoice', v_id, 'invoice.approved_by_connector',
            jsonb_build_object('grantId', p_grant, 'amount', p.amount, 'due_date', p.due_date), app.app_user_id());
  return jsonb_build_object(
    'notice', 'approval_final',
    'invoice', app.connector_invoice_header(v_tenant, v_id),
    'toPay', jsonb_build_object('grossAmount', p.gross_amount, 'creditedAmount', p.credited_amount, 'amount', p.amount, 'dueDate', p.due_date,
                                'dueDateSource', p.due_date_source),
    'receiptDate', app.receipt_date(v_id),
    -- Where the stock went and what each line posted: read from the ledger rows the approval wrote.
    'location', (select x.name from public.location x where x.tenant_id = v_tenant and x.id = (
                   select m.location_id from public.stock_movement m join public.invoice_line l on l.tenant_id = m.tenant_id and l.id = m.ref_id
                    where m.tenant_id = v_tenant and m.ref_type = 'invoice_line' and l.invoice_id = v_id limit 1)),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object(
                       'position', x.item -> 'position', 'subPosition', x.item -> 'subPosition', 'description', left(x.item ->> 'description', 120),
                       'isStock', x.item -> 'isStock', 'ingredient', x.item -> 'ingredient', 'qty', x.item -> 'qty', 'unit', x.item -> 'unit',
                       'receivedQty', x.item -> 'receivedQty', 'baseUnit', x.item -> 'baseUnit', 'unitCostEur', x.item -> 'unitCostEur',
                       'costCentre', x.item -> 'costCentre', 'lineAmount', x.item -> 'lineAmount', 'vatRate', x.item -> 'vatRate',
                       'creditQty', x.item -> 'creditQty', 'creditedAmount', x.item -> 'creditedAmount', 'lotCode', x.item -> 'lotCode',
                       'expiry', x.item -> 'expiry') order by x.ord), '[]'::jsonb)
                from app.connector_invoice_lines(v_tenant, v_id) x
               where not (x.item ->> 'isSplit')::boolean),
    'warnings', jsonb_build_object(
      -- The candidates and the threshold of app.price_variance_check, which raises the alert.
      'priceVariance', (select coalesce(jsonb_agg(jsonb_build_object('ingredient', g.name, 'newPriceEur', k.new_price, 'averageEur', round(k.baseline, 4),
                                                                     'changePct', round(k.change_pct, 1)) order by g.name collate "C", g.id), '[]'::jsonb)
                          from app.price_variance_candidates(v_tenant, v_id) k
                          join public.ingredient g on g.tenant_id = v_tenant and g.id = k.ingredient_id
                         where abs(k.change_pct) > (select s.price_variance_pct from app.cost_settings(v_tenant) s)),
      'declaredNotDuplicate', (select coalesce(jsonb_agg(jsonb_build_object('invoiceId', i.id, 'number', i.number_raw, 'date', i.invoice_date,
                                                                            'grossTotal', i.gross_total, 'status', i.status) order by i.id), '[]'::jsonb)
                                 from public.invoice_duplicate_decision d
                                 join public.invoice i on i.tenant_id = d.tenant_id and i.id = case when d.invoice_id = v_id then d.other_id else d.invoice_id end
                                where d.tenant_id = v_tenant and v_id in (d.invoice_id, d.other_id)),
      'stockLinesWithoutLot', (select count(*) from public.raw_lot r join public.invoice_line l on l.tenant_id = r.tenant_id and l.id = r.invoice_line_id
                                where r.tenant_id = v_tenant and l.invoice_id = v_id and r.lot_code is null)));
end
$$;
revoke all on function app.connector_invoice_approve(jsonb, uuid) from public, anon, authenticated, service_role;

create function app.connector_invoice_pay(p_body jsonb, p_grant uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
  v_id uuid := (p_body ->> 'invoiceId')::uuid;
  v_header jsonb := app.connector_invoice_header(v_tenant, v_id);
  p public.payable;
begin
  if v_header is null then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  select * into p from public.payable x where x.tenant_id = v_tenant and x.invoice_id = v_id for no key update;
  if not found then
    raise exception 'no_payable' using errcode = 'P0001';
  end if;
  -- set_payable_status answers "unchanged" for the same date and payable_paid_locked for another one; here both are "already paid".
  if p.status = 'paid' then
    raise exception 'payable_already_paid' using errcode = 'P0001';
  end if;
  perform public.set_payable_status(p.id, 'paid', (p_body ->> 'paidOn')::date);
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'payable', p.id, 'payable.paid_by_connector',
            jsonb_build_object('grantId', p_grant, 'invoiceId', v_id, 'paid_on', p_body -> 'paidOn'), app.app_user_id());
  return (select jsonb_build_object('invoiceId', v_id, 'supplier', v_header -> 'supplier', 'number', v_header -> 'number', 'date', v_header -> 'date',
                                    'amount', x.amount, 'dueDate', x.due_date, 'fromStatus', p.status, 'toStatus', x.status, 'paidOn', x.paid_on)
            from public.payable x where x.tenant_id = v_tenant and x.id = p.id);
end
$$;
revoke all on function app.connector_invoice_pay(jsonb, uuid) from public, anon, authenticated, service_role;

create function app.connector_invoice_apply(p_tool text, p_body jsonb, p_grant uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  -- The role first, before anything about the invoice is read; the procedures check it again.
  perform app.require_invoice_reviewer();
  return case p_tool
    when 'correggi_fattura' then app.connector_invoice_correct(p_body, p_grant)
    when 'approva_fattura' then app.connector_invoice_approve(p_body, p_grant)
    when 'segna_pagata' then app.connector_invoice_pay(p_body, p_grant)
  end;
exception when unique_violation then
  -- A correction meets one unique rule: two preferred supplier items for one ingredient. No name is involved (name_taken).
  if p_tool = 'correggi_fattura' then
    raise exception 'mapping_conflict' using errcode = 'P0001';
  end if;
  -- An approval or a payment expects none: the generic error, not connector_write_code's name_taken.
  raise exception 'unexpected_unique_violation' using errcode = 'XX000';
end
$$;
revoke all on function app.connector_invoice_apply(text, jsonb, uuid) from public, anon, authenticated, service_role;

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
        'bookable', v_date >= app.business_date(v_tenant, clock_timestamp()),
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

create or replace function app.connector_write_code(p_state text, p_message text) returns text
  language sql
  immutable
  set search_path = ''
as $$
  select case
    when p_state = '42501' then 'forbidden'
    when p_state = 'P0002' then 'not_found'
    -- SP5: the venue's plan lacks the module.
    when p_message = 'feature_disabled' then 'forbidden'
    when p_message in ('invoice_changed', 'approval_blocked', 'no_payable', 'paid_on_future', 'correction_makes_duplicate', 'mapping_conflict') then p_message
    when p_message in ('payable_already_paid', 'payable_paid_locked') then 'already_paid'
    when p_message in ('invoice_not_in_review', 'invoice_already_approved', 'invoice_rejected', 'invoice_line_frozen') then 'invoice_not_editable'
    -- What the person can fix in the same correction: the review procedures' own codes, a closed list.
    when p_message in ('supplier_required', 'pack_required', 'cost_centre_required', 'non_stock_has_ingredient', 'line_split', 'split_child_locked',
                       'not_mapped', 'credit_qty_exceeds_qty', 'ingredient_merged') then p_message
    when p_state = '23505' or p_message in ('recipe_name_taken', 'name_taken') then 'name_taken'
    when p_message = 'version_conflict' then 'version_conflict'
    when p_message = 'recipe_drink_ingredient' then 'drink_not_ingredient'
    when p_state in ('P0001', '22023', '22P02', '22003', '22007', '22008', '23502', '23503', '23514', '2201E') then 'invalid_request'
    else 'internal' end
$$;

-- The refusal of a write; a blocked approval, and a correction stopped by a duplicate, also carry the blockers.
create function app.connector_write_refusal(p_state text, p_message text, p_detail text) returns jsonb
  language sql
  immutable
  set search_path = ''
as $$
  select jsonb_build_object('ok', false, 'code', app.connector_write_code(p_state, p_message))
         || case when p_state = 'P0001' and p_message in ('approval_blocked', 'correction_makes_duplicate') then jsonb_build_object('blockers', p_detail::jsonb) else '{}'::jsonb end
$$;
revoke all on function app.connector_write_refusal(text, text, text) from public, anon, authenticated, service_role;

create or replace function public.connector_write_prepare(p_tool text, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_begin jsonb;
  g record;
  v_body jsonb;
  v_preview jsonb;
  v_state text;
  v_message text;
  v_nonce uuid := gen_random_uuid();
  v_expires timestamptz;
  v_payload text;
  v_detail text;
  v_invoice boolean := p_tool = any (app.connector_invoice_tools());
  v_digest text;
begin
  if p_tool is null or p_tool <> all (app.connector_write_tools())
     or exists (select 1 from app.connector_context c where c.xid = pg_current_xact_id_if_assigned()) then
    return jsonb_build_object('ok', false, 'code', 'invalid_request');
  end if;
  v_begin := public.connector_call_begin(p_tool);
  if not coalesce((v_begin ->> 'ok')::boolean, false) then
    return v_begin;
  end if;
  select * into g from app.connector_grant_live() l where l.grant_id = (v_begin ->> 'grantId')::uuid;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'connector_not_granted');
  end if;
  begin
    v_body := case when v_invoice then app.connector_invoice_body(p_tool, p_body) else app.connector_write_body(p_tool, p_body) end;
  exception when others then
    return jsonb_build_object('ok', false, 'code', 'invalid_request');
  end;
  delete from app.connector_write_pending x where x.nonce in (
    select x2.nonce from app.connector_write_pending x2 where x2.created_at < clock_timestamp() - interval '1 day' limit 100 for update skip locked);

  perform app.connector_write_context(g.tenant_id, g.app_user_id, g.role);
  -- The procedure runs for real and its subtransaction is always rolled back (P0099): the preview is what step 2 writes, and nothing of it remains.
  begin
    if v_invoice then
      -- The state first, the preview after it: a change in between makes the commit refuse, never the reverse.
      v_digest := app.connector_invoice_state(g.tenant_id, (v_body ->> 'invoiceId')::uuid);
      v_preview := app.connector_invoice_apply(p_tool, v_body, g.grant_id);
    else
      v_preview := app.connector_write_apply(p_tool, v_body);
    end if;
    raise exception 'preview' using errcode = 'P0099';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_message = message_text, v_detail = pg_exception_detail;
  end;
  perform set_config('app.connector_ctx', '', true);
  if v_state <> 'P0099' then
    return app.connector_write_refusal(v_state, v_message, v_detail);
  end if;

  v_expires := date_trunc('second', clock_timestamp()) + interval '10 minutes';
  insert into app.connector_write_pending (nonce, tenant_id, grant_id, tool, body, expires_at, state_digest, preview_digest)
    values (v_nonce, g.tenant_id, g.grant_id, p_tool, v_body, v_expires, v_digest, case when v_invoice then app.connector_digest(v_preview) end);
  perform set_config('transaction_read_only', 'on', true);
  v_payload := jsonb_build_object('t', p_tool, 'n', v_nonce, 'e', v_expires)::text;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'preview', v_preview,
    'expiresAt', v_expires,
    'confirmation', rtrim(translate(encode(convert_to(v_payload, 'UTF8'), 'base64'), E'+/\n', '-_'), '=') || '.'
                    || app.connector_booking_mac(g.grant_id, 'w|' || v_payload)));
end
$$;

create or replace function public.connector_write_commit(p_tool text, p_token text) returns jsonb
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
  p record;
  v_result jsonb;
  v_state text;
  v_message text;
  v_detail text;
begin
  if p_tool is null or p_tool <> all (app.connector_write_tools())
     or exists (select 1 from app.connector_context c where c.xid = pg_current_xact_id_if_assigned()) then
    return jsonb_build_object('ok', false, 'code', 'invalid_request');
  end if;
  v_begin := public.connector_call_begin(p_tool);
  if not coalesce((v_begin ->> 'ok')::boolean, false) then
    return v_begin;
  end if;
  select * into g from app.connector_grant_live() l where l.grant_id = (v_begin ->> 'grantId')::uuid;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'connector_not_granted');
  end if;

  -- The token: MAC of THIS grant in the write domain, the tool, the expiry. Any failure is the same code (no oracle).
  begin
    if p_token is null or length(p_token) > 4096 or p_token !~ '^[A-Za-z0-9_-]+\.[0-9a-f]{64}$' then
      raise exception 'bad' using errcode = 'P0097';
    end if;
    v_part := split_part(p_token, '.', 1);
    v_part := translate(v_part, '-_', '+/') || repeat('=', (4 - length(v_part) % 4) % 4);
    v_payload := convert_from(decode(v_part, 'base64'), 'UTF8');
    if extensions.digest(app.connector_booking_mac(g.grant_id, 'w|' || v_payload), 'sha256') <> extensions.digest(split_part(p_token, '.', 2), 'sha256') then
      raise exception 'bad' using errcode = 'P0097';
    end if;
    v_claim := v_payload::jsonb;
    if v_claim ->> 't' is distinct from p_tool or (v_claim ->> 'e')::timestamptz <= clock_timestamp() then
      raise exception 'bad' using errcode = 'P0097';
    end if;
  exception when others then
    return jsonb_build_object('ok', false, 'code', 'confirmation_invalid');
  end;

  -- The write limit: 30 catalogue writes an hour per venue, under a lock per venue (§14.2).
  perform pg_advisory_xact_lock(hashtextextended('connector-catalogue:' || g.tenant_id::text, 0));
  if (select count(*) from app.connector_write_pending x
       where x.tenant_id = g.tenant_id and x.used_at > clock_timestamp() - interval '1 hour') >= 30 then
    return jsonb_build_object('ok', false, 'code', 'rate_limited');
  end if;
  select * into p from app.connector_write_pending x
   where x.nonce = (v_claim ->> 'n')::uuid and x.tenant_id = g.tenant_id and x.grant_id = g.grant_id and x.tool = p_tool
   for update;
  if not found or p.used_at is not null or p.expires_at <= clock_timestamp() then
    return jsonb_build_object('ok', false, 'code', 'confirmation_invalid');
  end if;
  delete from app.connector_write_pending x where x.nonce in (
    select x2.nonce from app.connector_write_pending x2 where x2.created_at < clock_timestamp() - interval '1 day' limit 100 for update skip locked);

  perform app.connector_write_context(g.tenant_id, g.app_user_id, g.role);
  -- One block: the used mark, the procedure and the audit rows commit together, or none does (a refusal leaves the token unused).
  begin
    update app.connector_write_pending x set used_at = clock_timestamp() where x.nonce = p.nonce;
    if p_tool = any (app.connector_invoice_tools()) then
      -- The invoice row is locked first (as every review procedure does), so what is compared is what is written.
      perform 1 from public.invoice i where i.tenant_id = g.tenant_id and i.id = (p.body ->> 'invoiceId')::uuid for no key update;
      if app.connector_invoice_state(g.tenant_id, (p.body ->> 'invoiceId')::uuid) is distinct from p.state_digest then
        raise exception 'invoice_changed' using errcode = 'P0001';
      end if;
      v_result := app.connector_invoice_apply(p_tool, p.body, g.grant_id);
      -- What was written must be what was shown; anything else is rolled back.
      if app.connector_digest(v_result) is distinct from p.preview_digest then
        raise exception 'invoice_changed' using errcode = 'P0001';
      end if;
    else
      v_result := app.connector_write_apply(p_tool, p.body);
    end if;
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_message = message_text, v_detail = pg_exception_detail;
  end;
  perform set_config('app.connector_ctx', '', true);
  if v_state is not null then
    return app.connector_write_refusal(v_state, v_message, v_detail);
  end if;
  return jsonb_build_object('ok', true, 'data', v_result);
end
$$;
