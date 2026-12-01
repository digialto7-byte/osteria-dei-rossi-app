-- Manual ingredient price (founder 2026-12-01; docs/plans/2026-12-01-manual-ingredient-price.md).
--
-- An ingredient's basis can now be 'manual': the unit cost is then the price the owner typed (EUR per base unit, net of VAT), also after invoices arrive, until the owner
-- switches the basis back. The price lives on the basis row itself (ingredient_cost_basis.unit_price, set exactly when basis = 'manual'), so the one append-only basis history
-- carries it: a new price is a new row, an as-of read takes the row then in force, and switching back to 'manual' later reuses the last typed price.
-- Writers are owner and admin only (app.require_cost_reader, the first statement, admits exactly those two); valid_from is the server's transaction time, never the client's;
-- every real change writes an audit row. Frozen costs (outflow stamps, consumption rows, order_line_cost, batch_cost) are stored rows and are never rewritten.

alter table public.ingredient_cost_basis
  add column unit_price numeric(12, 4),
  add constraint ingredient_cost_basis_manual_price_check
    check ((basis = 'manual') = (unit_price is not null) and (unit_price is null or (unit_price > 0 and unit_price <= 100000)));
comment on column public.ingredient_cost_basis.unit_price is 'EUR per base unit, net of VAT, typed by the owner; set exactly when basis = manual';

-- The audit actions of 20261208102000 plus the two of this feature.
alter table public.audit_event drop constraint audit_event_action_check;
alter table public.audit_event
  add constraint audit_event_action_check
    check (action in ('invoice.approved', 'invoice.rejected', 'invoice.duplicate_cleared',
                      'ingredient.allergens_confirmed', 'recipe.deactivated', 'recipe.reactivated',
                      'tenant.settings_changed', 'payable.status_changed', 'payable.payment_reversed',
                      'app_user.created', 'app_user.updated', 'app_user.deactivated',
                      'app_user.reactivated', 'app_user.pin_set', 'device_enrolment.created',
                      'venue_device.enrolled', 'venue_device.revoked', 'venue_device.unlocked',
                      'count_session.closed', 'count_session.cancelled', 'ingredient.critical_changed',
                      'staff_meal_rule.created', 'staff_meal_rule.updated',
                      'ingredient.rules_changed', 'supplier.delivery_changed', 'recipe.rules_changed',
                      'menu_item.created', 'menu_item.updated', 'dining_table.created',
                      'dining_table.updated', 'table_session.covers_changed', 'sale_settings.changed',
                      'tenant.demo_data_loaded', 'tenant.demo_data_removed', 'reservation_settings.changed',
                      'app_user.mfa_enrolled', 'app_user.mfa_unenrolled', 'app_user.mfa_reset',
                      'app_user.mfa_reset_failed', 'app_user.pin_set_failed', 'tenant.mfa_enforcement_changed',
                      'app_user.mfa_locked', 'invoice.imported_xml', 'invoice.replaced_by_xml',
                      'stock.opening_posted', 'stock.opening_reversed',
                      'tenant.connector_enabled', 'tenant.connector_disabled',
                      'connector_grant.created', 'connector_grant.revoked',
                      'reservation.created_by_connector',
                      'ingredient.cost_basis_changed', 'ingredient.manual_price_set'));

-- Appends one basis row (strictly later than the newest, at the transaction time) and its audit row. Callers hold the ingredient cost lock and have checked the role.
create function app.append_ingredient_cost_basis(
  p_tenant uuid, p_ingredient uuid, p_basis public.cost_basis, p_price numeric, p_prev_basis public.cost_basis, p_prev_price numeric, p_prev_from timestamptz,
  p_action text
) returns timestamptz
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_from timestamptz := greatest(now(), p_prev_from + interval '1 microsecond');
begin
  insert into public.ingredient_cost_basis (tenant_id, ingredient_id, basis, unit_price, valid_from, created_by)
    values (p_tenant, p_ingredient, p_basis, p_price, v_from, app.app_user_id());
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
    values (p_tenant, 'ingredient', p_ingredient, p_action,
            jsonb_build_object('basis', p_prev_basis, 'unitPrice', p_prev_price),
            jsonb_build_object('basis', p_basis, 'unitPrice', p_price),
            app.app_user_id());
  return v_from;
end
$$;
revoke all on function app.append_ingredient_cost_basis(uuid, uuid, public.cost_basis, numeric, public.cost_basis, numeric, timestamptz, text)
  from public, anon, authenticated, service_role;

-- Change the basis of an ingredient (20261023110000 plus 'manual' and the audit row). 'manual' reuses the last price the owner typed for the ingredient and is refused with
-- manual_price_missing when there is none. The same basis again returns the row in force.
create or replace function public.set_ingredient_cost_basis(p_ingredient uuid, p_basis public.cost_basis)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_cur record;
  v_current public.cost_basis;
  v_price numeric;
  v_from timestamptz;
begin
  perform app.require_cost_reader(); -- owner or admin, first
  v_tenant := app.tenant_id();
  if p_basis is null then
    raise exception 'basis_invalid' using errcode = 'P0001';
  end if;
  perform 1 from public.ingredient i where i.tenant_id = v_tenant and i.id = p_ingredient;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;

  -- The ingredient cost lock alone (approve_invoice takes the same lock before its price rows).
  perform app.lock_ingredient_costs(v_tenant, array[p_ingredient]);

  select b.basis, b.unit_price, b.valid_from into v_cur
    from public.ingredient_cost_basis b
   where b.tenant_id = v_tenant and b.ingredient_id = p_ingredient
   order by b.valid_from desc
   limit 1;
  v_current := coalesce(v_cur.basis, 'moving_average');
  if v_current = p_basis then
    return jsonb_build_object('ingredientId', p_ingredient, 'basis', v_current,
      'validFrom', v_cur.valid_from, 'unitPriceEur', v_cur.unit_price);
  end if;

  if p_basis = 'manual' then
    select b.unit_price into v_price
      from public.ingredient_cost_basis b
     where b.tenant_id = v_tenant and b.ingredient_id = p_ingredient and b.basis = 'manual'
     order by b.valid_from desc
     limit 1;
    if v_price is null then
      raise exception 'manual_price_missing' using errcode = 'P0001';
    end if;
  end if;

  v_from := app.append_ingredient_cost_basis(v_tenant, p_ingredient, p_basis, v_price, v_current, v_cur.unit_price, v_cur.valid_from,
                                             'ingredient.cost_basis_changed');
  return jsonb_build_object('ingredientId', p_ingredient, 'basis', p_basis, 'validFrom', v_from, 'unitPriceEur', v_price);
end
$$;

-- Set the manual price of an ingredient (EUR per base unit, net of VAT, > 0, at most 100000, at most 4 decimals) and make 'manual' its basis, in one transaction.
-- The same price while the basis is already manual returns the row in force (a double tap).
create function public.set_ingredient_manual_price(p_ingredient uuid, p_unit_price numeric)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_cur record;
  v_from timestamptz;
begin
  perform app.require_cost_reader(); -- owner or admin, first
  v_tenant := app.tenant_id();
  if p_unit_price is null or p_unit_price <= 0 or p_unit_price > 100000 or round(p_unit_price, 4) <> p_unit_price then
    raise exception 'price_invalid' using errcode = 'P0001';
  end if;
  perform 1 from public.ingredient i where i.tenant_id = v_tenant and i.id = p_ingredient;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;

  perform app.lock_ingredient_costs(v_tenant, array[p_ingredient]);

  select b.basis, b.unit_price, b.valid_from into v_cur
    from public.ingredient_cost_basis b
   where b.tenant_id = v_tenant and b.ingredient_id = p_ingredient
   order by b.valid_from desc
   limit 1;
  if v_cur.basis = 'manual' and v_cur.unit_price = p_unit_price then
    return jsonb_build_object('ingredientId', p_ingredient, 'basis', 'manual', 'validFrom', v_cur.valid_from, 'unitPriceEur', v_cur.unit_price);
  end if;

  v_from := app.append_ingredient_cost_basis(v_tenant, p_ingredient, 'manual', p_unit_price,
                                             coalesce(v_cur.basis, 'moving_average'), v_cur.unit_price, v_cur.valid_from,
                                             'ingredient.manual_price_set');
  return jsonb_build_object('ingredientId', p_ingredient, 'basis', 'manual', 'validFrom', v_from, 'unitPriceEur', p_unit_price);
end
$$;

revoke all on function public.set_ingredient_manual_price(uuid, numeric) from public, anon, authenticated, service_role;
grant execute on function public.set_ingredient_manual_price(uuid, numeric) to authenticated;

-- The reader (20261206210600 with the manual price): the basis row in force now also brings its unit_price, and a 'manual' basis costs exactly that price. Otherwise the
-- rule is unchanged (purchases, else the opening fallback). avg/last/max/purchases_used still describe purchases only. Every caller inherits it (see the plan §4).
create or replace function app.ingredient_unit_costs(p_tenant uuid, p_ids uuid[], p_at timestamptz)
  returns table (ingredient_id uuid, base_unit public.base_unit, basis public.cost_basis,
                 unit_cost numeric, avg_cost numeric, last_cost numeric, max_cost numeric,
                 purchases_used integer, last_purchase_on date)
  language plpgsql stable
  security definer
  set search_path = ''
as $$
declare
  v_n integer;
  v_tz text;
  v_date date;
begin
  select s.avg_cost_n into v_n from app.cost_settings(p_tenant) s; -- P0002 for an unknown tenant
  select t.timezone into v_tz from public.tenant t where t.id = p_tenant;
  v_date := case when p_at is null then null else app.venue_date(p_at, v_tz) end;

  return query
  select i.id, i.base_unit, coalesce(bs.basis, 'moving_average'::public.cost_basis),
         case when bs.basis = 'manual' then bs.unit_price
              when w.used > 0 then (case when bs.basis = 'last_price' then w.last_price else w.avg_price end)
              else op.opening_cost end,
         w.avg_price, w.last_price, mx.max_price, w.used::integer, w.last_on
    from public.ingredient i
    left join lateral (
      select b.basis, b.unit_price
        from public.ingredient_cost_basis b
       where b.tenant_id = p_tenant and b.ingredient_id = i.id
         and (p_at is null or b.valid_from <= p_at)
       order by b.valid_from desc
       limit 1
   ) bs on true
   cross join lateral (
      select avg(x.unit_price) as avg_price,
             count(*) as used,
             (array_agg(x.unit_price order by x.effective_on desc, x.seq desc))[1] as last_price,
             max(x.effective_on) as last_on
        from (select p.unit_price, p.effective_on, p.seq
                from public.price_history p
               where p.tenant_id = p_tenant and p.ingredient_id = i.id
                 and (v_date is null or p.effective_on <= v_date)
               order by p.effective_on desc, p.seq desc
               limit v_n) x
   ) w
   cross join lateral (
      select max(p.unit_price) as max_price
        from public.price_history p
       where p.tenant_id = p_tenant and p.ingredient_id = i.id
         and (v_date is null or p.effective_on <= v_date)
   ) mx
   left join lateral (
      select m.unit_cost as opening_cost
        from public.stock_movement m
       where m.tenant_id = p_tenant and m.ingredient_id = i.id and m.type::text = 'opening'
         and m.reverses_id is null
         and (v_date is null or m.effective_on <= v_date)
         and not exists (select 1 from public.stock_movement x where x.tenant_id = p_tenant and x.reverses_id = m.id)
       order by m.effective_on desc, m.created_at desc, m.id desc
       limit 1
   ) op on true
   where i.tenant_id = p_tenant and (p_ids is null or i.id = any (p_ids));
end
$$;

revoke all on function app.ingredient_unit_costs(uuid, uuid[], timestamptz) from public, anon, authenticated, service_role;
