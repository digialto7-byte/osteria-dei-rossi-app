-- MCP connector, catalogue write tools (docs/plans/2026-11-29-mcp-connector.md §14; founder 2026-12-01; lead OK 2026-12-01 with seven conditions):
-- crea_ingrediente, prezzo_ingrediente, crea_ricetta and nuova_versione_ricetta, each in two steps like crea_prenotazione, and the read ricette.
--   app.connector_write_tools()          the four write tools; app.connector_tools() gains them and ricette.
--   app.connector_hidden_text(jsonb)     true when any string or key at any depth holds a C0/C1 control or a character that hides or reorders text: bidi
--                                        marks and overrides, zero-width marks, BOM, line/paragraph separators, Arabic/Syriac format marks, interlinear
--                                        annotation marks and the Unicode tag characters (ASCII smuggling). Such input is REJECTED, never stripped (condition 4).
--   app.connector_write_body(tool, body) the strict shape of each tool's body (keys, required keys); the values are checked by the procedure itself.
--   app.create_ingredient(body)          the insert of POST /api/ingredients with the route's validation (name 1-120 after trim and unique, base unit, category
--                                        <= 60, shelf life 1-3650, is_stock), owner or admin first. Allergens are never accepted: a new row is null
--                                        ("da confermare", condition 6). The route itself is unchanged (follow-up: route -> app.create_ingredient).
--   app.connector_write_apply(tool, body)
--                                        runs the EXISTING procedure of the tool (create_ingredient + set_ingredient_manual_price, set_ingredient_manual_price
--                                        or set_ingredient_cost_basis, create_recipe, create_recipe_version) with their own role checks and audit rows,
--                                        writes the connector audit row, and answers what was written (a recipe with its lines and its cost, condition 5).
--   app.connector_write_pending          one row per prepared write: the body is kept here, keyed by the nonce, so the token stays short whatever the size of
--                                        the recipe (condition 7). Single use (used_at), 10 minutes, purged after one day by prepare and commit (at most 100
--                                        rows a call); the write limit counts its used rows (30 an hour per venue). Not a ledger.
--   public.connector_write_prepare(tool, body)
--                                        step 1: the call log, the live grant, the body, then the procedure for real inside a subtransaction that is ALWAYS
--                                        rolled back (so the preview is exactly what step 2 writes, with the recipe cost), the pending row, then the
--                                        transaction read-only. Answers the preview and a token: base64url({t, n, e}) "." hex(HMAC(key, grant "|" "w|" payload)).
--   public.connector_write_commit(tool, token)
--                                        step 2, the one writable catalogue path: the call log, the live grant, the token (MAC of THIS grant in the write
--                                        domain, expiry, tool), the write limit, the pending row (unused, of this grant and tool), then the procedure.
--   Context                              both run the procedure under the per-call app.connector_context row of connector_read (ADR-050 addendum 2): the
--                                        setting is set right before the procedure and cleared right after it, on success and on error (condition 1), and
--                                        a transaction holds at most one context row, so nothing else in the transaction can use it.
--   app.connector_ricette(args)          the read ricette through connector_read: the list (key, name, type, version, active) or one recipe's current version.
--   app.connector_dispatch               20261208101800's text plus the ricette branch; the four write tools fall to its "invalid_request" (no read).
--   app.connector_write_paths()          gains POST /rpc/connector_write_prepare (read-only after its log and pending rows) and POST /rpc/connector_write_commit.
--   public.audit_event                   four actions (lead OK 2026-12-01): ingredient.created_by_connector, ingredient.cost_set_by_connector,
--                                        recipe.created_by_connector, recipe.versioned_by_connector.
-- Codes: confirmation_invalid, rate_limited, name_taken, version_conflict, invalid_request, not_found, forbidden, internal.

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
                      'recipe.versioned_by_connector'));

create function app.connector_write_tools() returns text[] language sql immutable set search_path = '' as $$
  select array['crea_ingrediente', 'prezzo_ingrediente', 'crea_ricetta', 'nuova_versione_ricetta']
$$;
revoke all on function app.connector_write_tools() from public, anon, authenticated, service_role;

create or replace function app.connector_tools() returns text[] language sql immutable set search_path = '' as $$
  select array['costi_contesto', 'oggi_riepilogo', 'kpi_periodo', 'prenotazioni_coperti', 'vendite_articoli', 'lista_spinta', 'magazzino',
               'costi_piatti', 'costi_ingredienti', 'fornitori', 'estratto_fornitore', 'fatture', 'scadenze', 'disponibilita', 'crea_prenotazione',
               'ricette', 'crea_ingrediente', 'prezzo_ingrediente', 'crea_ricetta', 'nuova_versione_ricetta']
$$;

create or replace function app.connector_write_paths() returns text[] language sql immutable set search_path = '' as $$
  select array['POST /rpc/connector_call_begin', 'POST /rpc/connector_read', 'POST /rpc/connector_booking_prepare', 'POST /rpc/connector_booking_commit',
               'POST /rpc/connector_write_prepare', 'POST /rpc/connector_write_commit']
$$;

create function app.connector_hidden_text(p jsonb) returns boolean
  language sql
  immutable
  set search_path = ''
as $$
  with recursive w (v) as (
    select p
    union all
    select x.v
      from w
     cross join lateral (
       select e.value as v from jsonb_each(case when jsonb_typeof(w.v) = 'object' then w.v end) e
       union all
       select a.value from jsonb_array_elements(case when jsonb_typeof(w.v) = 'array' then w.v end) a
     ) x
  )
  select exists (select 1 from w where jsonb_typeof(w.v) = 'string'
                   and (w.v #>> '{}') ~ '[\x01-\x1f\x7f-\x9f\u00ad\u0600-\u0605\u061c\u06dd\u070f\u180e\u200b-\u200f\u2028-\u202e\u2060-\u2064\u2066-\u206f\ufeff\ufff9-\ufffb\U000e0000-\U000e007f]')
      or exists (select 1 from w cross join lateral jsonb_object_keys(case when jsonb_typeof(w.v) = 'object' then w.v end) k
                  where k ~ '[\x01-\x1f\x7f-\x9f\u00ad\u0600-\u0605\u061c\u06dd\u070f\u180e\u200b-\u200f\u2028-\u202e\u2060-\u2064\u2066-\u206f\ufeff\ufff9-\ufffb\U000e0000-\U000e007f]')
$$;
revoke all on function app.connector_hidden_text(jsonb) from public, anon, authenticated, service_role;

-- The keys of each tool's body (the recipe content is POST /api/recipes' contentShape). Raises 22023 on any other shape; the values are the procedures' business.
create function app.connector_write_body(p_tool text, p_body jsonb) returns jsonb
  language plpgsql
  immutable
  set search_path = ''
as $$
declare
  v_content text[] := array['name', 'outputQty', 'outputUnit', 'portionsPerBatch', 'shelfLifeHours', 'prepTimeMin', 'minPortions', 'targetPortions',
                            'salePrice', 'targetGpPct', 'lines'];
  v_allowed text[];
  v_required text[];
  v_line jsonb;
begin
  if p_body is null or jsonb_typeof(p_body) <> 'object' or length(p_body::text) > 65536 or app.connector_hidden_text(p_body) then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  case p_tool
    when 'crea_ingrediente' then
      v_allowed := array['name', 'baseUnit', 'category', 'isStock', 'defaultShelfLifeDays', 'unitPriceEur'];
      v_required := array['name', 'baseUnit'];
    when 'prezzo_ingrediente' then
      v_allowed := array['ingredientId', 'basis', 'unitPriceEur'];
      v_required := array['ingredientId', 'basis'];
      if (p_body ->> 'basis' = 'manual') <> (p_body ? 'unitPriceEur') or p_body ->> 'basis' not in ('manual', 'last_price', 'moving_average') then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
    when 'crea_ricetta' then
      v_allowed := array['type'] || v_content;
      v_required := array['type', 'name', 'lines'];
    when 'nuova_versione_ricetta' then
      v_allowed := array['recipeKey', 'baseVersion'] || v_content;
      v_required := array['recipeKey', 'baseVersion', 'name', 'lines'];
      if jsonb_typeof(p_body -> 'baseVersion') is distinct from 'number'
         or (p_body ->> 'baseVersion')::numeric <> trunc((p_body ->> 'baseVersion')::numeric) then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
    else
      raise exception 'invalid_request' using errcode = '22023';
  end case;
  if exists (select 1 from jsonb_object_keys(p_body) k where k <> all (v_allowed))
     or exists (select 1 from unnest(v_required) r where not p_body ? r or jsonb_typeof(p_body -> r) = 'null') then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  if p_body ? 'lines' then
    if jsonb_typeof(p_body -> 'lines') <> 'array' or jsonb_array_length(p_body -> 'lines') > 100 then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    for v_line in select x from jsonb_array_elements(p_body -> 'lines') x loop
      if jsonb_typeof(v_line) <> 'object'
         or exists (select 1 from jsonb_object_keys(v_line) k where k <> all (array['ingredientId', 'recipeKey', 'qty', 'unit', 'yieldFactor'])) then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
    end loop;
  end if;
  return p_body;
end
$$;
revoke all on function app.connector_write_body(text, jsonb) from public, anon, authenticated, service_role;

-- POST /api/ingredients as one procedure (createIngredientBody: name trimmed 1-120, baseUnit kg|l|pz, category trimmed <= 60 or null, isStock, shelf life an
-- integer 1-3650 or null; the name unique per venue after app.normalise_name). Errors: ingredient_invalid (P0001, detail [{field, code}]) and name_taken.
create function app.create_ingredient(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_errors jsonb := '[]';
  v_name text;
  v_category text;
  v_days numeric;
  v_row public.ingredient;
begin
  if app.role() is null or app.role() not in ('owner', 'admin') then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  v_tenant := app.tenant_id();
  if p_body is null or jsonb_typeof(p_body) <> 'object'
     or exists (select 1 from jsonb_object_keys(p_body) k where k <> all (array['name', 'baseUnit', 'category', 'isStock', 'defaultShelfLifeDays'])) then
    raise exception 'ingredient_invalid' using errcode = 'P0001', detail = '[{"field": "body", "code": "invalid"}]';
  end if;
  if jsonb_typeof(p_body -> 'name') = 'string' then
    v_name := btrim(p_body ->> 'name');
  end if;
  if v_name is null or length(v_name) not between 1 and 120 then
    v_errors := v_errors || '[{"field": "name", "code": "invalid"}]';
  end if;
  if jsonb_typeof(p_body -> 'baseUnit') is distinct from 'string' or p_body ->> 'baseUnit' not in ('kg', 'l', 'pz') then
    v_errors := v_errors || '[{"field": "baseUnit", "code": "invalid"}]';
  end if;
  if coalesce(jsonb_typeof(p_body -> 'category'), 'null') not in ('null', 'string')
     or length(btrim(p_body ->> 'category')) > 60 then
    v_errors := v_errors || '[{"field": "category", "code": "invalid"}]';
  elsif jsonb_typeof(p_body -> 'category') = 'string' then
    v_category := btrim(p_body ->> 'category');
  end if;
  if coalesce(jsonb_typeof(p_body -> 'isStock'), 'null') not in ('null', 'boolean') or jsonb_typeof(p_body -> 'isStock') = 'null' then
    v_errors := v_errors || '[{"field": "isStock", "code": "invalid"}]';
  end if;
  if coalesce(jsonb_typeof(p_body -> 'defaultShelfLifeDays'), 'null') not in ('null', 'number') then
    v_errors := v_errors || '[{"field": "defaultShelfLifeDays", "code": "invalid"}]';
  elsif jsonb_typeof(p_body -> 'defaultShelfLifeDays') = 'number' then
    v_days := (p_body ->> 'defaultShelfLifeDays')::numeric;
    if v_days <> trunc(v_days) or v_days not between 1 and 3650 then
      v_errors := v_errors || '[{"field": "defaultShelfLifeDays", "code": "invalid"}]';
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception 'ingredient_invalid' using errcode = 'P0001', detail = v_errors::text;
  end if;
  if exists (select 1 from public.ingredient i where i.tenant_id = v_tenant and app.normalise_name(i.name) = app.normalise_name(v_name)) then
    raise exception 'name_taken' using errcode = 'P0001';
  end if;
  insert into public.ingredient (tenant_id, name, base_unit, category, is_stock, allergens, default_shelf_life_days, created_by)
    values (v_tenant, v_name, (p_body ->> 'baseUnit')::public.base_unit, v_category, coalesce((p_body ->> 'isStock')::boolean, true), null,
            v_days::smallint, app.app_user_id())
    returning * into v_row;
  return jsonb_build_object('id', v_row.id, 'name', v_row.name, 'baseUnit', v_row.base_unit, 'category', v_row.category, 'isStock', v_row.is_stock,
                            'defaultShelfLifeDays', v_row.default_shelf_life_days, 'allergens', v_row.allergens);
end
$$;
revoke all on function app.create_ingredient(jsonb) from public, anon, authenticated, service_role;

-- One recipe version as the tools show it: the version's fields, its lines with names, the price fields of the body, and the cost now (null if not computable).
create function app.connector_recipe_view(p_tenant uuid, p_key uuid, p_version integer) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v jsonb;
  v_cost jsonb;
begin
  select jsonb_build_object(
           'key', k.id, 'type', k.type, 'version', r.version, 'isActive', k.is_active, 'name', r.name, 'outputQty', r.output_qty,
           'outputUnit', r.output_unit, 'portionsPerBatch', r.portions_per_batch, 'shelfLifeHours', r.shelf_life_hours, 'prepTimeMin', r.prep_time_min,
           'minPortions', r.min_portions, 'targetPortions', r.target_portions,
           -- The price row of THIS version (a new version without salePrice copies the previous one): what is written, not what was sent.
           'salePrice', pr.sale_price, 'targetGpPct', pr.target_gp_pct,
           'lines', coalesce((select jsonb_agg(jsonb_build_object(
                                'position', l.position, 'ingredientId', l.ingredient_id, 'recipeKey', l.sub_recipe_key,
                                'name', coalesce(i.name, (select sr.name from public.recipe sr
                                                            where sr.tenant_id = p_tenant and sr.recipe_key = l.sub_recipe_key
                                                            order by sr.version desc limit 1)),
                                'qty', l.qty, 'unit', l.unit, 'yieldFactor', l.yield_factor) order by l.position)
                                from public.recipe_line l
                                left join public.ingredient i on i.tenant_id = p_tenant and i.id = l.ingredient_id
                               where l.tenant_id = p_tenant and l.recipe_id = r.id), '[]'::jsonb))
    into v
    from public.recipe_key k
    join public.recipe r on r.tenant_id = k.tenant_id and r.recipe_key = k.id and r.version = coalesce(p_version, k.current_version)
    left join public.recipe_price pr on pr.tenant_id = r.tenant_id and pr.recipe_id = r.id
   where k.tenant_id = p_tenant and k.id = p_key;
  if v is null then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  begin
    select jsonb_build_object('totalCostEur', c -> 'totalCostEur', 'unitCostEur', c -> 'unitCostEur', 'costUnit', c -> 'costUnit', 'incomplete', c -> 'incomplete')
      into v_cost from public.recipe_cost_at(p_key, null) c;
  exception when others then
    v_cost := null;
  end;
  return v || jsonb_build_object('cost', v_cost);
end
$$;
revoke all on function app.connector_recipe_view(uuid, uuid, integer) from public, anon, authenticated, service_role;

-- The read ricette (connector_read, under its context): without key the list, with key one recipe's current version.
create function app.connector_ricette(p_args jsonb) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  a jsonb := app.connector_args(p_args, '{key}');
  v_tenant uuid := app.tenant_id();
begin
  if v_tenant is null or app.role() not in ('owner', 'admin') then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  if a ->> 'key' is not null then
    return app.connector_recipe_view(v_tenant, (a ->> 'key')::uuid, null);
  end if;
  return coalesce((select jsonb_agg(x.item order by x.name collate "C", x.id)
                     from (select k.id, r.name, jsonb_build_object('key', k.id, 'name', r.name, 'type', k.type, 'version', k.current_version,
                                                                    'isActive', k.is_active) as item
                             from public.recipe_key k
                             join public.recipe r on r.tenant_id = k.tenant_id and r.recipe_key = k.id and r.version = k.current_version
                            where k.tenant_id = v_tenant
                            order by r.name collate "C", k.id
                            limit 500) x), '[]'::jsonb);
end
$$;
revoke all on function app.connector_ricette(jsonb) from public, anon, authenticated, service_role;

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
    else
      raise exception 'invalid_request' using errcode = '22023';
  end case;
end
$$;
revoke all on function app.connector_dispatch(text, jsonb) from public, anon, authenticated, service_role;

-- Runs the tool's existing procedure under the caller's context (app.tenant_id, app.role, app.app_user_id of the grant's member), writes the connector audit
-- row, and answers what was written.
create function app.connector_write_apply(p_tool text, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
  v_user uuid := app.app_user_id();
  v jsonb;
  v_id uuid;
  v_before record;
  v_after record;
begin
  if v_tenant is null or v_user is null then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  case p_tool
    when 'crea_ingrediente' then
      v := app.create_ingredient(p_body - 'unitPriceEur');
      v_id := (v ->> 'id')::uuid;
      if p_body ? 'unitPriceEur' then
        perform public.set_ingredient_manual_price(v_id, (p_body -> 'unitPriceEur')::numeric);
      end if;
      select c.basis, c.unit_cost into v_after from app.ingredient_unit_costs(v_tenant, array[v_id], null) c;
      insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
        values (v_tenant, 'ingredient', v_id, 'ingredient.created_by_connector',
                jsonb_build_object('name', v ->> 'name', 'baseUnit', v ->> 'baseUnit', 'unitPrice', p_body -> 'unitPriceEur'), v_user);
      return v || jsonb_build_object('basis', v_after.basis, 'unitCostEur', v_after.unit_cost);
    when 'prezzo_ingrediente' then
      v_id := (p_body ->> 'ingredientId')::uuid;
      select c.basis, c.unit_cost into v_before from app.ingredient_unit_costs(v_tenant, array[v_id], null) c;
      if not found then
        raise exception 'not_found' using errcode = 'P0002';
      end if;
      if p_body ->> 'basis' = 'manual' then
        perform public.set_ingredient_manual_price(v_id, (p_body -> 'unitPriceEur')::numeric);
      else
        perform public.set_ingredient_cost_basis(v_id, (p_body ->> 'basis')::public.cost_basis);
      end if;
      select c.basis, c.unit_cost into v_after from app.ingredient_unit_costs(v_tenant, array[v_id], null) c;
      -- A call that changes nothing (the procedures then write nothing) writes no audit row either.
      if (v_before.basis, v_before.unit_cost) is distinct from (v_after.basis, v_after.unit_cost) then
        insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
          values (v_tenant, 'ingredient', v_id, 'ingredient.cost_set_by_connector',
                  jsonb_build_object('basis', v_before.basis, 'unitCost', v_before.unit_cost),
                  jsonb_build_object('basis', v_after.basis, 'unitPrice', p_body -> 'unitPriceEur'), v_user);
      end if;
      return jsonb_build_object('ingredientId', v_id, 'name', (select i.name from public.ingredient i where i.tenant_id = v_tenant and i.id = v_id),
                                'from', jsonb_build_object('basis', v_before.basis, 'unitCostEur', v_before.unit_cost),
                                'to', jsonb_build_object('basis', v_after.basis, 'unitCostEur', v_after.unit_cost));
    when 'crea_ricetta' then
      v := public.create_recipe((p_body ->> 'type')::public.recipe_type, p_body - 'type');
      v_id := (v ->> 'key')::uuid;
      insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
        values (v_tenant, 'recipe', v_id, 'recipe.created_by_connector',
                jsonb_build_object('name', btrim(p_body ->> 'name'), 'type', p_body ->> 'type', 'version', 1), v_user);
    when 'nuova_versione_ricetta' then
      v := public.create_recipe_version((p_body ->> 'recipeKey')::uuid, (p_body -> 'baseVersion')::integer, p_body - 'recipeKey' - 'baseVersion');
      v_id := (v ->> 'key')::uuid;
      insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
        values (v_tenant, 'recipe', v_id, 'recipe.versioned_by_connector', jsonb_build_object('version', (v ->> 'version')::integer), v_user);
    else
      raise exception 'invalid_request' using errcode = '22023';
  end case;
  return app.connector_recipe_view(v_tenant, v_id, (v ->> 'version')::integer) || jsonb_build_object('warnings', coalesce(v -> 'warnings', '[]'::jsonb));
end
$$;
revoke all on function app.connector_write_apply(text, jsonb) from public, anon, authenticated, service_role;

create function app.connector_write_code(p_state text, p_message text) returns text
  language sql
  immutable
  set search_path = ''
as $$
  select case
    when p_state = '42501' then 'forbidden'
    when p_state = 'P0002' then 'not_found'
    when p_state = '23505' or p_message in ('recipe_name_taken', 'name_taken') then 'name_taken'
    when p_message = 'version_conflict' then 'version_conflict'
    when p_state in ('P0001', '22023', '22P02', '22003', '22007', '22008', '23502', '23503', '23514', '2201E') then 'invalid_request'
    else 'internal' end
$$;
revoke all on function app.connector_write_code(text, text) from public, anon, authenticated, service_role;

create table app.connector_write_pending (
  nonce uuid primary key,
  tenant_id uuid not null references public.tenant (id) on delete cascade,
  grant_id uuid not null references public.connector_grant (id) on delete cascade,
  tool text not null check (tool in ('crea_ingrediente', 'prezzo_ingrediente', 'crea_ricetta', 'nuova_versione_ricetta')),
  body jsonb not null,
  expires_at timestamptz not null,
  used_at timestamptz,
  created_at timestamptz not null default clock_timestamp()
);
create index connector_write_pending_used_idx on app.connector_write_pending (tenant_id, used_at);
create index connector_write_pending_created_idx on app.connector_write_pending (created_at);
alter table app.connector_write_pending enable row level security;
revoke all on app.connector_write_pending from public, anon, authenticated, service_role;

-- Opens the per-call context of the grant (connector_read's row and setting), one per transaction; app.connector_write_context_close clears the setting.
create function app.connector_write_context(p_tenant uuid, p_user uuid, p_role public.app_role) returns void
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_token uuid := gen_random_uuid();
begin
  delete from app.connector_context c where c.xid in (select c2.xid from app.connector_context c2 where c2.created_at < clock_timestamp() - interval '1 day'
                                                        limit 100 for update skip locked);
  insert into app.connector_context (xid, token, tenant_id, app_user_id, role) values (pg_current_xact_id(), v_token, p_tenant, p_user, p_role);
  perform set_config('app.connector_ctx', v_token::text, true);
end
$$;
revoke all on function app.connector_write_context(uuid, uuid, public.app_role) from public, anon, authenticated, service_role;

create function public.connector_write_prepare(p_tool text, p_body jsonb) returns jsonb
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
    v_body := app.connector_write_body(p_tool, p_body);
  exception when others then
    return jsonb_build_object('ok', false, 'code', 'invalid_request');
  end;
  delete from app.connector_write_pending x where x.nonce in (
    select x2.nonce from app.connector_write_pending x2 where x2.created_at < clock_timestamp() - interval '1 day' limit 100 for update skip locked);

  perform app.connector_write_context(g.tenant_id, g.app_user_id, g.role);
  -- The procedure runs for real and its subtransaction is always rolled back (P0099): the preview is what step 2 writes, and nothing of it remains.
  begin
    v_preview := app.connector_write_apply(p_tool, v_body);
    raise exception 'preview' using errcode = 'P0099';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_message = message_text;
  end;
  perform set_config('app.connector_ctx', '', true);
  if v_state <> 'P0099' then
    return jsonb_build_object('ok', false, 'code', app.connector_write_code(v_state, v_message));
  end if;

  v_expires := date_trunc('second', clock_timestamp()) + interval '10 minutes';
  insert into app.connector_write_pending (nonce, tenant_id, grant_id, tool, body, expires_at)
    values (v_nonce, g.tenant_id, g.grant_id, p_tool, v_body, v_expires);
  perform set_config('transaction_read_only', 'on', true);
  v_payload := jsonb_build_object('t', p_tool, 'n', v_nonce, 'e', v_expires)::text;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'preview', v_preview,
    'expiresAt', v_expires,
    'confirmation', rtrim(translate(encode(convert_to(v_payload, 'UTF8'), 'base64'), E'+/\n', '-_'), '=') || '.'
                    || app.connector_booking_mac(g.grant_id, 'w|' || v_payload)));
end
$$;
revoke all on function public.connector_write_prepare(text, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.connector_write_prepare(text, jsonb) to authenticated;

create function public.connector_write_commit(p_tool text, p_token text) returns jsonb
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
    v_result := app.connector_write_apply(p_tool, p.body);
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_message = message_text;
  end;
  perform set_config('app.connector_ctx', '', true);
  if v_state is not null then
    return jsonb_build_object('ok', false, 'code', app.connector_write_code(v_state, v_message));
  end if;
  return jsonb_build_object('ok', true, 'data', v_result);
end
$$;
revoke all on function public.connector_write_commit(text, text) from public, anon, authenticated, service_role;
grant execute on function public.connector_write_commit(text, text) to authenticated;
