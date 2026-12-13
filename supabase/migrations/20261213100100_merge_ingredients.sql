-- Merge two ingredients («Unisci ingredienti», docs/plans/2026-12-13-merge-ingredients.md; lead OK 2026-12-13).
--
-- An owner or admin picks a SOURCE and a TARGET ingredient. Afterwards everything uses the target and the source is retired:
--   * supplier items of the source point at the target (the target's own preferred item stays the only preferred one);
--   * invoice lines of invoices not yet approved or rejected are re-pointed; approved lines stay as posted;
--   * every recipe whose CURRENT version uses the source gets a new version with the target in its place (combined with
--     a target line already there when unit and yield match, else refused); old versions and frozen costs are untouched;
--   * the source's active staff meal rule is closed and copied onto the target (the rule's ingredient is immutable);
--   * allergens are never dropped: the source's are added to the target, whose confirmation is then cleared;
--   * the target takes the source's group when it has none;
--   * the source is never deleted: is_active = false, merged_into = target, merged_at; earlier merges into the source are
--     re-pointed at the target, so the pointer is always one hop.
-- Stock is never moved (ruling A): the merge is refused while the source has a non-zero total at any location. Ledgers
-- (stock_movement, raw_lot, price_history, ingredient_cost_basis, batch_input) are not written: history keeps resolving
-- through merged_into. The target keeps its own cost basis; the source's rows stay with the source.
-- Ingredients are SP5 'core' (create_recipe and create_recipe_version have no require_feature line), so neither procedure
-- has one; both are listed as core in the procedure catalogue test (464).

alter table public.ingredient
  add column merged_into uuid,
  add column merged_at timestamptz,
  add constraint ingredient_merged_into_fk foreign key (tenant_id, merged_into) references public.ingredient (tenant_id, id),
  -- A merged ingredient is inactive for good (it cannot be reactivated) and never points at itself.
  add constraint ingredient_merged_ck check (
    (merged_into is null) = (merged_at is null)
    and (merged_into is null or (not is_active and merged_into <> id)));
create index ingredient_merged_into_idx on public.ingredient (tenant_id, merged_into) where merged_into is not null;

comment on column public.ingredient.merged_into is
  'Set by merge_ingredients only (no column grant): the ingredient that replaced this one.';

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
                      'invoice.competence_month_set', 'ingredient.merged'));

-- The plan of a merge, written by nobody: what would move, what blocks it, what to warn about. Read by the preview and by
-- the merge itself (after its locks), so the two never disagree. p_tenant comes from the caller's token.
create function app.merge_ingredients_plan(p_tenant uuid, p_source uuid, p_target uuid) returns jsonb
  language plpgsql
  stable
  set search_path = ''
as $$
declare
  s public.ingredient;
  t public.ingredient;
  v_blockers jsonb := '[]';
  v_warnings jsonb := '[]';
  v_stock jsonb;
  v_recipes jsonb;
  v_conflicts jsonb;
  v_invalid jsonb;
  v_added public.allergen[];
  v_group text;
  v_staff text := 'none';
  r record;
begin
  if p_source is null or p_target is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  select * into s from public.ingredient i where i.tenant_id = p_tenant and i.id = p_source;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  select * into t from public.ingredient i where i.tenant_id = p_tenant and i.id = p_target;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if s.id = t.id then
    raise exception 'merge_same_ingredient' using errcode = 'P0001';
  end if;

  if s.merged_into is not null then
    v_blockers := v_blockers || jsonb_build_object('code', 'merge_source_merged');
  end if;
  if t.merged_into is not null or not t.is_active then
    v_blockers := v_blockers || jsonb_build_object('code', 'merge_target_unavailable');
  end if;
  if s.base_unit <> t.base_unit then
    v_blockers := v_blockers || jsonb_build_object('code', 'merge_unit_mismatch');
  end if;
  if s.is_drink <> t.is_drink then
    v_blockers := v_blockers || jsonb_build_object('code', 'merge_drink_mismatch');
  end if;

  -- Stock: the source's total per location, from the ledger. Any non-zero total blocks (lead ruling A, 2026-12-13): a lot
  -- belongs to its ingredient, so stock is never moved by a merge; a count on the source brings it to zero first.
  select coalesce(jsonb_agg(jsonb_build_object('locationId', x.location_id, 'location', l.name, 'qty', trim_scale(x.qty))
                            order by l.name, x.location_id), '[]')
    into v_stock
    from (select m.location_id, sum(m.qty) as qty
            from public.stock_movement m
           where m.tenant_id = p_tenant and m.ingredient_id = s.id
           group by m.location_id
          having sum(m.qty) <> 0) x
    join public.location l on l.tenant_id = p_tenant and l.id = x.location_id;
  if jsonb_array_length(v_stock) > 0 then
    v_blockers := v_blockers || jsonb_build_object('code', 'merge_source_has_stock');
  end if;

  if exists (select 1 from public.count_line cl
               join public.count_session cs on cs.tenant_id = cl.tenant_id and cs.id = cl.session_id
              where cl.tenant_id = p_tenant and cl.ingredient_id = s.id and cs.status = 'open') then
    v_blockers := v_blockers || jsonb_build_object('code', 'merge_open_count');
  end if;
  if exists (select 1 from public.opening_draft_line d where d.tenant_id = p_tenant and d.ingredient_id = s.id) then
    v_blockers := v_blockers || jsonb_build_object('code', 'merge_opening_draft');
  end if;

  -- Recipes whose current version uses the source.
  select coalesce(jsonb_agg(jsonb_build_object('key', p.recipe_key, 'name', p.name, 'version', p.version,
                                               'isActive', p.is_active, 'combined', p.combined)
                            order by p.name, p.recipe_key) filter (where not p.conflict), '[]'),
         coalesce(jsonb_agg(p.name order by p.name) filter (where p.conflict), '[]')
    into v_recipes, v_conflicts
    from app.merge_recipe_plan(p_tenant, s.id, t.id) p;
  if jsonb_array_length(v_conflicts) > 0 then
    v_blockers := v_blockers || jsonb_build_object('code', 'merge_recipe_conflict', 'recipes', v_conflicts);
  end if;
  -- An active recipe's new version must pass the same line checks as a hand-made one; one that would not (for a reason
  -- unrelated to the merge, e.g. another line became a drink) is named instead of failing later.
  v_invalid := '[]';
  for r in select p.* from app.merge_recipe_plan(p_tenant, s.id, t.id) p where p.is_active and not p.conflict loop
    begin
      perform app.validate_recipe_lines(p_tenant, r.type, app.merge_recipe_lines(p_tenant, r.recipe_id, s.id, t.id));
    exception when sqlstate 'P0001' then
      v_invalid := v_invalid || to_jsonb(r.name);
    end;
  end loop;
  if jsonb_array_length(v_invalid) > 0 then
    v_blockers := v_blockers || jsonb_build_object('code', 'merge_recipe_invalid', 'recipes', v_invalid);
  end if;

  -- Staff meal rules cannot change ingredient (staff_meal_rule_guard): the source's active rule is closed and copied onto
  -- the target, which must have no rule of its own and be a stock item.
  if exists (select 1 from public.staff_meal_rule m where m.tenant_id = p_tenant and m.ingredient_id = s.id and m.is_active) then
    if t.is_stock and not exists (select 1 from public.staff_meal_rule m where m.tenant_id = p_tenant and m.ingredient_id = t.id) then
      v_staff := 'moved';
    else
      v_staff := 'conflict';
      v_blockers := v_blockers || jsonb_build_object('code', 'merge_staff_meal_conflict');
    end if;
  end if;

  -- Allergens are never dropped (lead ruling, 2026-12-13): what the source declares and the target does not is added to the
  -- target, whose confirmation the allergen guard then clears.
  select coalesce(array_agg(a order by a), '{}') into v_added
    from unnest(coalesce(s.allergens, '{}')) a
   where not (a = any (coalesce(t.allergens, '{}')));
  if cardinality(v_added) > 0 then
    v_warnings := v_warnings || jsonb_build_object('code', 'allergens_added', 'allergens', to_jsonb(v_added));
  end if;
  v_group := case when t.stock_group is null then s.stock_group end;
  if v_group is not null then
    v_warnings := v_warnings || jsonb_build_object('code', 'group_copied', 'group', v_group);
  end if;
  if s.is_stock <> t.is_stock then
    v_warnings := v_warnings || jsonb_build_object('code', 'stock_flag_differs');
  end if;

  return jsonb_build_object(
    'source', jsonb_build_object('id', s.id, 'name', s.name, 'baseUnit', s.base_unit),
    'target', jsonb_build_object('id', t.id, 'name', t.name, 'baseUnit', t.base_unit),
    'supplierItems', (select count(*) from public.supplier_item si where si.tenant_id = p_tenant and si.ingredient_id = s.id),
    'invoiceLines', (select count(*) from public.invoice_line il
                       join public.invoice i on i.tenant_id = il.tenant_id and i.id = il.invoice_id
                      where il.tenant_id = p_tenant and i.status not in ('approved', 'rejected')
                        and (il.ingredient_id = s.id or il.suggested_ingredient_id = s.id)),
    'recipes', v_recipes,
    'stockByLocation', v_stock,
    'staffMealRule', v_staff,
    'allergensAdded', to_jsonb(v_added),
    'groupCopied', v_group,
    'blockers', v_blockers,
    'warnings', v_warnings);
end
$$;

-- Every recipe whose current version has a source line: combined = that version also has the target (the source lines are
-- folded into the first target line); conflict = they cannot be folded (another unit or yield, or more than 100 000).
create function app.merge_recipe_plan(p_tenant uuid, p_source uuid, p_target uuid)
  returns table (recipe_key uuid, recipe_id uuid, name text, version integer, type public.recipe_type, is_active boolean,
                 combined boolean, conflict boolean)
  language sql
  stable
  set search_path = ''
as $$
  select k.id, r.id, r.name, r.version, k.type, k.is_active, ft.id is not null,
         ft.id is not null and (
           exists (select 1 from public.recipe_line x
                    where x.tenant_id = p_tenant and x.recipe_id = r.id and x.ingredient_id = p_source
                      and (x.unit <> ft.unit or x.yield_factor <> ft.yield_factor))
           or ft.qty + (select sum(x.qty) from public.recipe_line x
                         where x.tenant_id = p_tenant and x.recipe_id = r.id and x.ingredient_id = p_source) > 100000)
    from public.recipe_key k
    join public.recipe r on r.tenant_id = k.tenant_id and r.recipe_key = k.id and r.version = k.current_version
    left join lateral (select l.id, l.unit, l.yield_factor, l.qty from public.recipe_line l
                        where l.tenant_id = p_tenant and l.recipe_id = r.id and l.ingredient_id = p_target
                        order by l.position limit 1) ft on true
   where k.tenant_id = p_tenant
     and exists (select 1 from public.recipe_line l
                  where l.tenant_id = p_tenant and l.recipe_id = r.id and l.ingredient_id = p_source)
$$;

-- The lines of a new version: the source replaced by the target, or folded into the first target line; positions 1..n.
create function app.merge_recipe_lines(p_tenant uuid, p_recipe uuid, p_source uuid, p_target uuid) returns jsonb
  language sql
  stable
  set search_path = ''
as $$
  with first_target as (
    select l.id from public.recipe_line l
     where l.tenant_id = p_tenant and l.recipe_id = p_recipe and l.ingredient_id = p_target
     order by l.position limit 1
  ), source_qty as (
    select coalesce(sum(l.qty), 0) as qty from public.recipe_line l
     where l.tenant_id = p_tenant and l.recipe_id = p_recipe and l.ingredient_id = p_source
  ), kept as (
    select l.*,
           case when l.id = (select id from first_target) then l.qty + (select qty from source_qty) else l.qty end as new_qty,
           case when l.ingredient_id = p_source then p_target else l.ingredient_id end as new_ingredient
      from public.recipe_line l
     where l.tenant_id = p_tenant and l.recipe_id = p_recipe
       and not (l.ingredient_id = p_source and exists (select 1 from first_target))
  )
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
           'position', k.rn, 'ingredientId', k.new_ingredient, 'recipeKey', k.sub_recipe_key,
           'qty', trim_scale(k.new_qty), 'unit', k.unit, 'yieldFactor', trim_scale(k.yield_factor))) order by k.rn), '[]')
    from (select kept.*, row_number() over (order by kept.position) as rn from kept) k
$$;

-- The body of a new version: every field of the current version (the sale price is carried over from it by
-- app.insert_recipe_version) and the merged lines.
create function app.merge_recipe_content(p_tenant uuid, p_recipe uuid, p_source uuid, p_target uuid) returns jsonb
  language sql
  stable
  set search_path = ''
as $$
  select jsonb_strip_nulls(jsonb_build_object(
      'name', r.name, 'outputQty', trim_scale(r.output_qty), 'outputUnit', r.output_unit,
      'portionsPerBatch', r.portions_per_batch, 'shelfLifeHours', r.shelf_life_hours, 'prepTimeMin', r.prep_time_min,
      'minPortions', r.min_portions, 'targetPortions', r.target_portions))
         || jsonb_build_object('lines', app.merge_recipe_lines(p_tenant, p_recipe, p_source, p_target))
    from public.recipe r
   where r.tenant_id = p_tenant and r.id = p_recipe
$$;

create function public.merge_ingredients_preview(p_source uuid, p_target uuid) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
begin
  perform app.require_master_writer();
  return app.merge_ingredients_plan(app.tenant_id(), p_source, p_target);
end
$$;

-- One transaction. Lock order (code review, 2026-12-13): the invoices in review that map the source, then the supplier items
-- of both ingredients (the prefix approve_invoice takes: invoice, items), then the recipe graph EXCLUSIVE, then the stock
-- locks of both ingredients, then both ingredient rows. approve_invoice takes invoice -> items -> cost locks -> graph (shared),
-- and fire/produce take graph (shared) -> cost -> stock, so an exclusive graph waiter must hold no cost lock (it would deadlock
-- with fire) and must not hold the graph while waiting for an item (it would deadlock with an approval): the merge takes no
-- cost lock at all (it reads and writes no cost) and takes the graph after the items. Stock writers take the graph before
-- their stock locks, or never. The ingredient rows are FOR NO KEY UPDATE: no key changes, so foreign-key inserts that
-- reference them (KEY SHARE) are not blocked. The plan is read after the locks, so nothing it checked can change before the
-- writes.
create function public.merge_ingredients(p_source uuid, p_target uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_plan jsonb;
  v_items integer;
  v_lines integer;
  v_recipes integer := 0;
  v_rule public.staff_meal_rule;
  t public.ingredient;
  r record;
begin
  perform app.require_master_writer();
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  -- Shape and existence before any lock (raises not_found / merge_same_ingredient).
  perform app.merge_ingredients_plan(v_tenant, p_source, p_target);

  perform 1 from public.invoice i
   where i.tenant_id = v_tenant and i.status not in ('approved', 'rejected')
     and exists (select 1 from public.invoice_line il
                  where il.tenant_id = i.tenant_id and il.invoice_id = i.id
                    and (il.ingredient_id = p_source or il.suggested_ingredient_id = p_source))
   order by i.id
     for no key update;
  perform 1 from public.supplier_item si
   where si.tenant_id = v_tenant and si.ingredient_id in (p_source, p_target)
   order by si.id
     for update;
  perform app.lock_recipe_graph(v_tenant);
  perform app.lock_ingredient_stock(v_tenant, array[p_source, p_target]);
  perform 1 from public.ingredient i
   where i.tenant_id = v_tenant and i.id in (p_source, p_target)
   order by i.id
     for no key update;

  v_plan := app.merge_ingredients_plan(v_tenant, p_source, p_target);
  if jsonb_array_length(v_plan -> 'blockers') > 0 then
    raise exception '%', v_plan -> 'blockers' -> 0 ->> 'code' using errcode = 'P0001',
      detail = coalesce((v_plan -> 'blockers' -> 0 -> 'recipes')::text, '');
  end if;
  select * into t from public.ingredient i where i.tenant_id = v_tenant and i.id = p_target;

  -- Supplier items: the target's own preferred item (if any) stays the only preferred one.
  update public.supplier_item si
     set ingredient_id = p_target,
         is_preferred = si.is_preferred and not exists (
           select 1 from public.supplier_item o
            where o.tenant_id = v_tenant and o.ingredient_id = p_target and o.is_preferred and o.is_active)
   where si.tenant_id = v_tenant and si.ingredient_id = p_source;
  get diagnostics v_items = row_count;

  -- Invoice lines still in review (approved and rejected lines are frozen and stay as posted).
  update public.invoice_line il
     set ingredient_id = case when il.ingredient_id = p_source then p_target else il.ingredient_id end,
         suggested_ingredient_id = case when il.suggested_ingredient_id = p_source then p_target
                                        else il.suggested_ingredient_id end
    from public.invoice i
   where il.tenant_id = v_tenant and i.tenant_id = il.tenant_id and i.id = il.invoice_id
     and i.status not in ('approved', 'rejected')
     and (il.ingredient_id = p_source or il.suggested_ingredient_id = p_source);
  get diagnostics v_lines = row_count;

  -- Recipes: a new version per recipe; old versions and their frozen costs are never touched.
  for r in select p.* from app.merge_recipe_plan(v_tenant, p_source, p_target) p order by p.recipe_key loop
    if r.is_active then
      perform app.write_recipe_version(r.recipe_key, app.merge_recipe_content(v_tenant, r.recipe_id, p_source, p_target),
                                       r.version);
    else
      -- An inactive recipe gets its new version too (write_recipe_version refuses inactive keys), so a later
      -- reactivation never brings the retired ingredient back.
      perform app.insert_recipe_version(r.recipe_key, r.version + 1,
                                        app.merge_recipe_content(v_tenant, r.recipe_id, p_source, p_target), r.recipe_id);
      update public.recipe_key k set current_version = r.version + 1 where k.tenant_id = v_tenant and k.id = r.recipe_key;
    end if;
    v_recipes := v_recipes + 1;
  end loop;

  if v_plan ->> 'staffMealRule' = 'moved' then
    select * into v_rule from public.staff_meal_rule m
     where m.tenant_id = v_tenant and m.ingredient_id = p_source and m.is_active;
    update public.staff_meal_rule m set is_active = false, updated_at = now(), updated_by = v_user where m.id = v_rule.id;
    insert into public.staff_meal_rule (tenant_id, ingredient_id, default_count, location_id, is_active, created_by, updated_by)
      values (v_tenant, p_target, v_rule.default_count, v_rule.location_id, true, v_user, v_user);
  end if;

  -- The target: added allergens (the allergen guard clears its confirmation) and the group, when it had none.
  if jsonb_array_length(v_plan -> 'allergensAdded') > 0 or v_plan ->> 'groupCopied' is not null then
    update public.ingredient i
       set allergens = case when jsonb_array_length(v_plan -> 'allergensAdded') > 0
                            then app.allergen_set(coalesce(t.allergens, '{}') || array(
                                   select jsonb_array_elements_text(v_plan -> 'allergensAdded')::public.allergen))
                            else i.allergens end,
           stock_group = coalesce(i.stock_group, v_plan ->> 'groupCopied')
     where i.tenant_id = v_tenant and i.id = p_target;
  end if;

  -- Earlier merges into the source point at the target (always one hop); then the source is retired, never deleted.
  update public.ingredient i set merged_into = p_target where i.tenant_id = v_tenant and i.merged_into = p_source;
  update public.ingredient i
     set is_active = false, merged_into = p_target, merged_at = now()
   where i.tenant_id = v_tenant and i.id = p_source;

  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'ingredient', p_source, 'ingredient.merged',
            jsonb_build_object('targetId', p_target, 'supplierItems', v_items, 'recipes', v_recipes, 'invoiceLines', v_lines,
                               'staffMealRule', v_plan ->> 'staffMealRule', 'allergensAdded', v_plan -> 'allergensAdded',
                               'groupCopied', v_plan -> 'groupCopied'),
            v_user);

  return jsonb_build_object('sourceId', p_source, 'targetId', p_target, 'supplierItems', v_items, 'recipes', v_recipes,
                            'invoiceLines', v_lines, 'staffMealRule', v_plan ->> 'staffMealRule',
                            'allergensAdded', v_plan -> 'allergensAdded', 'groupCopied', v_plan -> 'groupCopied');
end
$$;

revoke all on function
  app.merge_ingredients_plan(uuid, uuid, uuid), app.merge_recipe_plan(uuid, uuid, uuid),
  app.merge_recipe_lines(uuid, uuid, uuid, uuid), app.merge_recipe_content(uuid, uuid, uuid, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.merge_ingredients_preview(uuid, uuid), public.merge_ingredients(uuid, uuid)
  from public, anon;
grant execute on function public.merge_ingredients_preview(uuid, uuid), public.merge_ingredients(uuid, uuid)
  to authenticated;

-- A merged ingredient is never mapped again (code review, 2026-12-13): an invoice line or a supplier item that names one is
-- refused, so a mapping that races the merge cannot later post stock to the retired source (ruling A). FOR SHARE waits for a
-- merge in flight (it holds the ingredient row FOR NO KEY UPDATE) and then reads its result.
create function app.ingredient_not_merged_guard() returns trigger
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_merged uuid;
begin
  if new.ingredient_id is not null and (tg_op = 'INSERT' or new.ingredient_id is distinct from old.ingredient_id) then
    -- Lock first, then look: a filter on merged_into in the locking query would skip the row without waiting.
    select i.merged_into into v_merged from public.ingredient i
     where i.tenant_id = new.tenant_id and i.id = new.ingredient_id
       for share;
    if v_merged is not null then
      raise exception 'ingredient_merged' using errcode = 'P0001';
    end if;
  end if;
  return new;
end
$$;
revoke all on function app.ingredient_not_merged_guard() from public, anon, authenticated, service_role;

create trigger invoice_line_ingredient_not_merged
  before insert or update of ingredient_id on public.invoice_line
  for each row execute function app.ingredient_not_merged_guard();
create trigger supplier_item_ingredient_not_merged
  before insert or update of ingredient_id on public.supplier_item
  for each row execute function app.ingredient_not_merged_guard();

-- As 20261023110100_ingredient_cost.sql, plus: a merged (retired) ingredient is not listed. The costs screen and the
-- connector's costi_ingredienti read this; the source's purchases stay readable through history and merged_into.
create or replace function public.ingredient_costs(p_date date default null)
  returns table (ingredient_id uuid, name text, base_unit public.base_unit, is_active boolean,
                 basis public.cost_basis, unit_cost_eur numeric, avg_eur numeric, last_eur numeric,
                 max_eur numeric, purchases_used integer, last_purchase_on date)
  language plpgsql stable
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_tz text;
begin
  perform app.require_cost_reader();
  v_tenant := app.tenant_id();
  select t.timezone into v_tz from public.tenant t where t.id = v_tenant;
  if p_date is not null and p_date > app.venue_date(now(), v_tz) then
    raise exception 'date_in_future' using errcode = 'P0001';
  end if;
  return query
  select c.ingredient_id, i.name, c.base_unit, i.is_active, c.basis,
         round(c.unit_cost, 4), round(c.avg_cost, 4), round(c.last_cost, 4), round(c.max_cost, 4),
         c.purchases_used, c.last_purchase_on
    from app.ingredient_unit_costs(v_tenant, null,
           case when p_date is null then null else app.venue_day_end(p_date, v_tz) end) c
    join public.ingredient i on i.tenant_id = v_tenant and i.id = c.ingredient_id
   where i.merged_into is null
   order by i.name collate "C", i.id;
end
$$;
