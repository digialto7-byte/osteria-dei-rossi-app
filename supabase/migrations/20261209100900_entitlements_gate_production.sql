-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1, §3 point 1, ADR-039): production.
-- Re-creates the batch and staff-meal procedures with ONE added line each,
-- `perform app.require_feature('<key>', '<procedure>');` right after the existing role check. Every body is copied unchanged from the newest
-- migration that defines it (named in the comment above each); grants are kept by create or replace.

-- adjust_batch (production), from 20261029100200_batch_adjust_discard.sql.
create or replace function public.adjust_batch(p_batch uuid, p_counted numeric) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_tz text;
  v_expected numeric;
  v_delta numeric;
  v_move uuid;
  v_state public.batch_state;
  v_remaining numeric;
begin
  perform app.require_batch_writer();
  perform app.require_feature('production', 'adjust_batch');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  if p_counted is null or p_counted < 0 or p_counted > 10000 or round(p_counted, 4) <> p_counted then
    raise exception 'count_invalid' using errcode = 'P0001';
  end if;
  if p_batch is null then
    raise exception 'batch_not_found' using errcode = 'P0002';
  end if;

  perform app.lock_batch_rows(v_tenant, array[p_batch]);
  v_expected := app.batch_remaining(v_tenant, p_batch);
  v_delta := p_counted - v_expected;

  if v_delta <> 0 then
    select t.timezone into v_tz from public.tenant t where t.id = v_tenant;
    insert into public.batch_movement (tenant_id, batch_id, type, portions, reason_code, ref_type, ref_id, effective_on,
                                       created_by)
      values (v_tenant, p_batch, 'count', v_delta, null, 'batch_adjust', gen_random_uuid(),
              app.venue_date(now(), v_tz), v_user)
      returning id into v_move;
    v_state := app.batch_settle_state(v_tenant, p_batch, 'adjust');
  else
    select b.state into v_state from public.batch b where b.tenant_id = v_tenant and b.id = p_batch;
  end if;
  v_remaining := app.batch_remaining(v_tenant, p_batch);

  return jsonb_build_object('batchId', p_batch, 'movementId', v_move, 'delta', v_delta,
                            'portionsRemaining', v_remaining, 'state', v_state);
end
$$;

-- discard_batch (production), from 20261029100200_batch_adjust_discard.sql.
create or replace function public.discard_batch(p_batch uuid, p_portions numeric, p_reason text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_tz text;
  v_remaining numeric;
  v_move uuid;
  v_state public.batch_state;
begin
  perform app.require_batch_writer();
  perform app.require_feature('production', 'discard_batch');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  if p_portions is null or p_portions <= 0 or p_portions > 10000 or round(p_portions, 4) <> p_portions then
    raise exception 'portions_invalid' using errcode = 'P0001';
  end if;
  if p_reason is null or not (p_reason = any (app.batch_waste_reason_codes())) then
    raise exception 'reason_invalid' using errcode = 'P0001';
  end if;
  if p_batch is null then
    raise exception 'batch_not_found' using errcode = 'P0002';
  end if;

  perform app.lock_batch_rows(v_tenant, array[p_batch]);
  v_remaining := app.batch_remaining(v_tenant, p_batch);
  if p_portions > v_remaining then
    raise exception 'portions_insufficient' using errcode = 'P0001';
  end if;

  select t.timezone into v_tz from public.tenant t where t.id = v_tenant;
  insert into public.batch_movement (tenant_id, batch_id, type, portions, reason_code, ref_type, ref_id, effective_on,
                                     created_by)
    values (v_tenant, p_batch, 'waste', -p_portions, p_reason, 'batch_discard', gen_random_uuid(),
            app.venue_date(now(), v_tz), v_user)
    returning id into v_move;
  v_state := app.batch_settle_state(v_tenant, p_batch, 'discard');

  return jsonb_build_object('batchId', p_batch, 'movementId', v_move, 'portions', p_portions, 'reasonCode', p_reason,
                            'portionsRemaining', app.batch_remaining(v_tenant, p_batch), 'state', v_state);
end
$$;

-- produce_batch (production), from 20261028100300_batch_procedures.sql.
create or replace function public.produce_batch(
  p_recipe_id uuid, p_output_qty numeric, p_inputs jsonb, p_portions integer default null,
  p_shelf_life_hours integer default null, p_location uuid default null
) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_batch_writer();
  perform app.require_feature('production', 'produce_batch');
  return app.produce_batch_core(app.tenant_id(), app.app_user_id(), p_recipe_id, p_output_qty, p_inputs, p_portions,
                                p_shelf_life_hours, p_location, now());
end
$$;

-- split_batch (production), from 20261029100300_batch_split.sql.
create or replace function public.split_batch(
  p_batch uuid, p_portions integer, p_hours_from_now integer, p_location uuid default null
) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_now timestamptz := now();
  v_tz text;
  v_date date;
  v_parent public.batch;
  v_cost public.batch_cost;
  v_remaining numeric;
  v_location uuid;
  v_shelf integer;
  v_use_by timestamptz;
  v_seq integer;
  v_child uuid := gen_random_uuid();
  v_lot text;
  v_output numeric;
  v_state public.batch_state;
begin
  perform app.require_batch_writer();
  perform app.require_feature('production', 'split_batch');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  if p_portions is null or p_portions < 1 or p_portions > 10000 then
    raise exception 'portions_invalid' using errcode = 'P0001';
  end if;
  if p_hours_from_now is null or p_hours_from_now < 1 or p_hours_from_now > 8760 then
    raise exception 'shelf_life_invalid' using errcode = 'P0001';
  end if;
  if p_batch is null then
    raise exception 'batch_not_found' using errcode = 'P0002';
  end if;

  -- 1-2. The parent row lock, then the remaining portions in a new statement.
  perform app.lock_batch_rows(v_tenant, array[p_batch]);
  select * into v_parent from public.batch b where b.tenant_id = v_tenant and b.id = p_batch;
  if v_parent.use_by <= v_now then
    raise exception 'batch_expired' using errcode = 'P0001';
  end if;
  v_remaining := app.batch_remaining(v_tenant, p_batch);
  if p_portions > floor(v_remaining) then
    raise exception 'portions_insufficient' using errcode = 'P0001';
  end if;

  -- The new shelf life, counted from the original production in whole elapsed hours.
  v_shelf := floor(extract(epoch from (v_now + make_interval(hours => p_hours_from_now) - v_parent.produced_at)) / 3600);
  v_use_by := app.batch_use_by(v_parent.produced_at, v_shelf);
  if v_shelf < 1 or v_shelf > 8760 or v_use_by <= v_now then
    raise exception 'shelf_life_invalid' using errcode = 'P0001';
  end if;
  -- No location given: the part stays where its parent is, so a tenant with several locations is never ambiguous.
  -- An id that is given must be an active location of the tenant (location_not_found).
  v_location := case when p_location is null then v_parent.location_id
                     else app.resolve_location(v_tenant, p_location) end;

  select * into v_cost from public.batch_cost c where c.tenant_id = v_tenant and c.batch_id = p_batch;
  if not found then
    raise exception 'batch_cost_missing' using errcode = 'P0001';
  end if;

  -- 3-4. The lot code on the split's Rome day, numbered under the same lot lock as production.
  select t.timezone into v_tz from public.tenant t where t.id = v_tenant;
  v_date := app.venue_date(v_now, v_tz);
  perform app.lock_batch_lot(v_tenant, v_date, v_parent.lot_recipe_code);
  v_seq := app.next_lot_seq(v_tenant, v_date, v_parent.lot_recipe_code);
  v_lot := to_char(v_date, 'YYMMDD') || '-' || v_parent.lot_recipe_code || '-' || v_seq;
  v_output := greatest(round(v_parent.output_qty * p_portions / v_parent.portions_initial, 4), 0.0001);

  -- 5. The child batch.
  insert into public.batch (id, tenant_id, recipe_key, recipe_id, recipe_version, lot_code, lot_date, lot_recipe_code,
      lot_seq, produced_at, produced_by, output_qty, output_unit, portions_computed, portions_initial, shelf_life_hours,
      use_by, state, location_id, split_from_batch_id, created_by)
    values (v_child, v_tenant, v_parent.recipe_key, v_parent.recipe_id, v_parent.recipe_version, v_lot, v_date,
      v_parent.lot_recipe_code, v_seq, v_parent.produced_at, v_parent.produced_by, v_output, v_parent.output_unit,
      p_portions, p_portions, v_shelf, v_use_by, 'fresh', v_location, p_batch, v_user);

  -- 6. The frozen cost per portion is copied, never recomputed (ADR-008); an incomplete cost stays incomplete.
  insert into public.batch_cost (batch_id, tenant_id, total_cost, unit_cost_frozen, incomplete, missing_ingredient_ids,
      cost_at, created_by)
    values (v_child, v_tenant,
      case when not v_cost.incomplete then round(v_cost.unit_cost_frozen * p_portions, 4) end,
      v_cost.unit_cost_frozen, v_cost.incomplete, v_cost.missing_ingredient_ids, v_cost.cost_at, v_user);

  -- 7. The pair of movements: -n on the parent, +n on the child, both pointing at the child.
  insert into public.batch_movement (tenant_id, batch_id, type, portions, ref_type, ref_id, effective_on, created_by)
    values (v_tenant, p_batch, 'split', -p_portions, 'batch_split', v_child, v_date, v_user),
           (v_tenant, v_child, 'split', p_portions, 'batch_split', v_child, v_date, v_user);

  -- 8. The parent's state.
  v_state := app.batch_settle_state(v_tenant, p_batch, 'split');

  return jsonb_build_object('batchId', p_batch, 'newBatchId', v_child, 'lotCode', v_lot, 'portions', p_portions,
                            'producedAt', v_parent.produced_at, 'useBy', v_use_by, 'shelfLifeHours', v_shelf,
                            'locationId', v_location, 'portionsRemaining', app.batch_remaining(v_tenant, p_batch),
                            'state', v_state);
end
$$;

-- set_staff_meal_rule (production), from 20261029100400_staff_meals.sql.
create or replace function public.set_staff_meal_rule(
  p_recipe_key uuid, p_ingredient_id uuid, p_default_count numeric, p_unit text default null,
  p_location uuid default null, p_is_active boolean default true
) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_count numeric;
  v_location uuid;
  v_old public.staff_meal_rule;
  v_new public.staff_meal_rule;
  v_created boolean;
begin
  perform app.require_batch_writer();
  perform app.require_feature('production', 'set_staff_meal_rule');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  -- The target: exactly one, of the right kind.
  if num_nonnulls(p_recipe_key, p_ingredient_id) <> 1 then
    raise exception 'staff_meal_target_invalid' using errcode = 'P0001';
  end if;
  if p_recipe_key is not null then
    perform 1 from public.recipe_key k where k.tenant_id = v_tenant and k.id = p_recipe_key and k.type = 'batch';
  else
    perform 1 from public.ingredient i where i.tenant_id = v_tenant and i.id = p_ingredient_id and i.is_stock;
  end if;
  if not found or (p_recipe_key is not null and p_location is not null) then
    raise exception 'staff_meal_target_invalid' using errcode = 'P0001';
  end if;

  -- The count: portions for a recipe, base units for an ingredient (converted from the given unit).
  if p_default_count is null or p_default_count <= 0 or round(p_default_count, 4) <> p_default_count then
    raise exception 'count_invalid' using errcode = 'P0001';
  end if;
  if p_recipe_key is not null then
    v_count := p_default_count;
  else
    begin
      v_count := app.stock_qty_base(v_tenant, p_ingredient_id, p_default_count, p_unit);
    exception when others then
      if sqlerrm = 'qty_invalid' then
        raise exception 'count_invalid' using errcode = 'P0001';
      end if;
      raise;
    end;
  end if;
  if v_count <= 0 or v_count > 1000 then
    raise exception 'count_invalid' using errcode = 'P0001';
  end if;

  -- An ingredient rule stores where the stock is taken from, resolved NOW: an explicit id is validated, null becomes
  -- the single active location, and null with two or more raises location_required. Left null it could never be
  -- confirmed (the confirmation would be ambiguous on every tap). A recipe rule has no location.
  if p_ingredient_id is not null then
    v_location := app.resolve_location(v_tenant, p_location);
  end if;

  -- All rule writes of a tenant are serialised on its row (NO KEY UPDATE does not block the foreign-key checks of
  -- other inserts), so two creators of the same target, or of the 50th and 51st rule, cannot race.
  perform 1 from public.tenant t where t.id = v_tenant for no key update;

  select * into v_old
    from public.staff_meal_rule r
   where r.tenant_id = v_tenant
     and ((p_recipe_key is not null and r.recipe_key = p_recipe_key)
          or (p_ingredient_id is not null and r.ingredient_id = p_ingredient_id))
     for update;
  v_created := not found;

  if v_created then
    if (select count(*) from public.staff_meal_rule r where r.tenant_id = v_tenant) >= 50 then
      raise exception 'rules_limit' using errcode = 'P0001';
    end if;
    insert into public.staff_meal_rule (tenant_id, recipe_key, ingredient_id, default_count, location_id, is_active,
                                        created_by, updated_by)
      values (v_tenant, p_recipe_key, p_ingredient_id, v_count, v_location, coalesce(p_is_active, true), v_user, v_user)
      returning * into v_new;
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
      values (v_tenant, 'staff_meal_rule', v_new.id, 'staff_meal_rule.created',
              jsonb_build_object('recipeKey', v_new.recipe_key, 'ingredientId', v_new.ingredient_id,
                                 'defaultCount', v_new.default_count, 'locationId', v_new.location_id,
                                 'isActive', v_new.is_active), v_user);
  else
    update public.staff_meal_rule
       set default_count = v_count, location_id = v_location, is_active = coalesce(p_is_active, true),
           updated_at = now(), updated_by = v_user
     where tenant_id = v_tenant and id = v_old.id
     returning * into v_new;
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
      values (v_tenant, 'staff_meal_rule', v_new.id, 'staff_meal_rule.updated',
              jsonb_build_object('defaultCount', v_old.default_count, 'locationId', v_old.location_id,
                                 'isActive', v_old.is_active),
              jsonb_build_object('defaultCount', v_new.default_count, 'locationId', v_new.location_id,
                                 'isActive', v_new.is_active), v_user);
  end if;

  return jsonb_build_object('ruleId', v_new.id, 'created', v_created,
                            'kind', case when v_new.recipe_key is not null then 'recipe' else 'ingredient' end,
                            'targetId', coalesce(v_new.recipe_key, v_new.ingredient_id),
                            'defaultCount', v_new.default_count, 'locationId', v_new.location_id,
                            'isActive', v_new.is_active);
end
$$;

-- confirm_staff_meal (production), from 20261029100400_staff_meals.sql.
create or replace function public.confirm_staff_meal(p_rule uuid, p_count numeric default null) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_batch_writer();
  perform app.require_feature('production', 'confirm_staff_meal');
  return app.confirm_staff_meal_core(app.tenant_id(), app.app_user_id(), p_rule, p_count, now());
end
$$;
