-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1, §3 point 1, ADR-039): costing and payables.
-- Re-creates the cost and payable write procedures with ONE added line each,
-- `perform app.require_feature('<key>', '<procedure>');` right after the existing role check. Every body is copied unchanged from the newest
-- migration that defines it (named in the comment above each); grants are kept by create or replace.

-- set_ingredient_manual_price (costing), from 20261208102200_manual_ingredient_price.sql.
create or replace function public.set_ingredient_manual_price(p_ingredient uuid, p_unit_price numeric)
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
  perform app.require_feature('costing', 'set_ingredient_manual_price');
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

-- set_ingredient_cost_basis (costing), from 20261208102200_manual_ingredient_price.sql.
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
  perform app.require_feature('costing', 'set_ingredient_cost_basis');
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

-- update_cost_settings (costing), from 20261023110000_cost_settings.sql.
create or replace function public.update_cost_settings(p_patch jsonb) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_errors jsonb := '[]';
  v_before jsonb;
  v_after jsonb;
  v_old record;
  e record;
  v_num numeric;
  v_lo numeric;
  v_hi numeric;
  v_current numeric;
begin
  perform app.require_cost_reader();
  perform app.require_feature('costing', 'update_cost_settings');
  v_tenant := app.tenant_id();

  if jsonb_typeof(p_patch) is distinct from 'object' then
    raise exception 'settings_invalid' using errcode = 'P0001',
      detail = jsonb_build_array(jsonb_build_object('field', '', 'code', 'invalid_value'))::text;
  end if;
  for e in select k.key, k.value from jsonb_each(p_patch) k order by k.key collate "C" loop
    if e.key not in ('avg_cost_n', 'price_variance_pct', 'sale_vat_pct') then
      v_errors := v_errors || jsonb_build_object('field', e.key, 'code', 'unknown_field');
    elsif jsonb_typeof(e.value) <> 'number' then
      v_errors := v_errors || jsonb_build_object('field', e.key, 'code', 'invalid_value');
    else
      v_num := (e.value #>> '{}')::numeric;
      select r.lo, r.hi into v_lo, v_hi
        from (values ('avg_cost_n', 1, 10), ('price_variance_pct', 1, 100), ('sale_vat_pct', 0, 30)) r (k, lo, hi)
       where r.k = e.key;
      if (e.key = 'avg_cost_n' and v_num <> trunc(v_num))
         or (e.key <> 'avg_cost_n' and round(v_num, 2) <> v_num) then
        v_errors := v_errors || jsonb_build_object('field', e.key, 'code', 'invalid_value');
      elsif v_num < v_lo or v_num > v_hi then
        v_errors := v_errors || jsonb_build_object('field', e.key, 'code', 'out_of_range');
      end if;
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception 'settings_invalid' using errcode = 'P0001', detail = v_errors::text;
  end if;

  -- The tenant row, then the effective values under the lock.
  perform 1 from public.tenant t where t.id = v_tenant for no key update;
  select * into v_old from app.cost_settings(v_tenant);

  v_before := '{}';
  v_after := '{}';
  for e in select k.key, trim_scale((k.value #>> '{}')::numeric) as num
             from jsonb_each(p_patch) k order by k.key collate "C"
  loop
    v_current := case e.key when 'avg_cost_n' then v_old.avg_cost_n
                            when 'price_variance_pct' then v_old.price_variance_pct
                            else v_old.sale_vat_pct end;
    if e.num <> v_current then
      v_before := v_before || jsonb_build_object(e.key, trim_scale(v_current));
      v_after := v_after || jsonb_build_object(e.key, e.num);
    end if;
  end loop;

  if v_after <> '{}'::jsonb then
    update public.tenant set settings = settings || v_after where id = v_tenant;
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
      values (v_tenant, 'tenant', v_tenant, 'tenant.settings_changed', v_before, v_after,
              app.app_user_id());
  end if;
  return public.cost_settings();
end
$$;

-- enter_fixed_costs (costing), from 20261023110000_cost_settings.sql.
create or replace function public.enter_fixed_costs(
  p_month date, p_rent numeric, p_labour numeric, p_utilities numeric
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_tz text;
  v_errors jsonb := '[]';
  v_field text;
  v_value numeric;
  v_row public.fixed_cost_period;
begin
  perform app.require_fixed_cost_reader();
  perform app.require_feature('costing', 'enter_fixed_costs');
  v_tenant := app.tenant_id();
  select t.timezone into v_tz from public.tenant t where t.id = v_tenant;

  if p_month is null or p_month <> date_trunc('month', p_month)::date then
    v_errors := v_errors || jsonb_build_object('field', 'month', 'code', 'month_not_first_day');
  elsif p_month > (date_trunc('month', app.venue_date(now(), v_tz)) + interval '1 month')::date then
    v_errors := v_errors || jsonb_build_object('field', 'month', 'code', 'month_too_far');
  end if;
  for v_field, v_value in
    select * from (values ('rent', p_rent), ('labour', p_labour), ('utilities', p_utilities)) f (n, v)
  loop
    if v_value is null or round(v_value, 2) <> v_value then
      v_errors := v_errors || jsonb_build_object('field', v_field, 'code', 'invalid_value');
    elsif v_value not between 0 and 1000000 then
      v_errors := v_errors || jsonb_build_object('field', v_field, 'code', 'out_of_range');
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception 'fixed_cost_invalid' using errcode = 'P0001', detail = v_errors::text;
  end if;

  -- Two taps at once: the second finds the first's row.
  perform pg_advisory_xact_lock(hashtext('fixed_cost'), hashtext(v_tenant::text || p_month::text));
  select * into v_row
    from public.fixed_cost_period f
   where f.tenant_id = v_tenant and f.month = p_month
   order by f.created_at desc, f.id desc
   limit 1;
  if not found or (v_row.rent, v_row.labour, v_row.utilities) is distinct from (p_rent, p_labour, p_utilities)
  then
    insert into public.fixed_cost_period (tenant_id, month, rent, labour, utilities, created_by)
      values (v_tenant, p_month, p_rent, p_labour, p_utilities, app.app_user_id())
      returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row.id, 'month', v_row.month, 'rent', v_row.rent,
    'labour', v_row.labour, 'utilities', v_row.utilities,
    'total', v_row.rent + v_row.labour + v_row.utilities);
end
$$;

-- set_payable_status (payables), from 20261024100400_set_payable_status_null.sql.
create or replace function public.set_payable_status(
  p_payable uuid,
  p_status public.payable_status,
  p_paid_on date default null,
  p_reason text default null,
  p_reversal boolean default false
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
  v_reason text;
  v_p public.payable%rowtype;
  v_tz text;
  v_action text;
  v_new_paid_on date;
begin
  perform app.require_payables_writer();
  perform app.require_feature('payables', 'set_payable_status');

  -- A null status is a bad request (400), not a NOT NULL violation of payable.status (23502, 500).
  -- After the role check, so a role that may not write still gets 42501 first.
  if p_status is null then
    raise exception 'invalid_request' using errcode = 'P0001';
  end if;

  if p_reason is not null and length(btrim(p_reason)) > 200 then
    raise exception 'invalid_request' using errcode = 'P0001';
  end if;
  v_reason := nullif(btrim(p_reason), '');
  if p_reason is not null and v_reason is null and not coalesce(p_reversal, false) then
    raise exception 'invalid_request' using errcode = 'P0001';
  end if;

  select p.* into v_p
    from public.payable p
   where p.id = p_payable and p.tenant_id = v_tenant
     for no key update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  select t.timezone into v_tz from public.tenant t where t.id = v_tenant;

  -- Paid date rules (plan §3.1.2): required for paid, refused otherwise, never in the future.
  if p_status = 'paid' and p_paid_on is null then
    raise exception 'paid_on_required' using errcode = 'P0001';
  end if;
  if p_status <> 'paid' and p_paid_on is not null then
    raise exception 'paid_on_not_allowed' using errcode = 'P0001';
  end if;
  if p_paid_on > app.venue_date(now(), v_tz) then
    raise exception 'paid_on_future' using errcode = 'P0001';
  end if;

  if coalesce(p_reversal, false) then
    if v_p.status <> 'paid' then
      raise exception 'payable_not_paid' using errcode = 'P0001';
    end if;
    if p_status <> 'open' then
      raise exception 'reversal_target_invalid' using errcode = 'P0001';
    end if;
    if v_reason is null then
      raise exception 'reason_required' using errcode = 'P0001';
    end if;
    v_action := 'payable.payment_reversed';
  else
    if p_status = v_p.status and p_paid_on is not distinct from v_p.paid_on then
      return jsonb_build_object('payableId', v_p.id, 'status', v_p.status,
                                'paidOn', v_p.paid_on, 'changed', false);
    end if;
    if v_p.status = 'paid' then
      raise exception 'payable_paid_locked' using errcode = 'P0001';
    end if;
    if not (p_status = any (app.payable_allowed_targets(v_p.status))) then
      raise exception 'payable_transition_invalid' using errcode = 'P0001';
    end if;
    v_action := 'payable.status_changed';
  end if;

  v_new_paid_on := case when p_status = 'paid' then p_paid_on end;

  perform set_config('app.payable_transition', 'on', true);
  update public.payable
     set status = p_status,
         paid_on = v_new_paid_on,
         paid_at = case when p_status = 'paid' then clock_timestamp() end
   where id = v_p.id;
  perform set_config('app.payable_transition', '', true);

  -- clock_timestamp(), not the transaction's now(): the history of a payable is ordered by this
  -- column, and a transaction that started earlier can take the row lock later.
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, reason,
                                  created_at, created_by)
  values (v_tenant, 'payable', v_p.id, v_action,
          jsonb_build_object('status', v_p.status, 'paid_on', v_p.paid_on),
          jsonb_build_object('status', p_status, 'paid_on', v_new_paid_on),
          v_reason, clock_timestamp(), app.app_user_id());

  return jsonb_build_object('payableId', v_p.id, 'status', p_status, 'paidOn', v_new_paid_on,
                            'changed', true);
end
$$;
