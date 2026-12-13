-- Ingredient groups and drinks for resale (founder 2026-12-12).
--
-- stock_group: one of eight fixed groups, stored as a stable key with a CHECK (not an enum and not a lookup table): the
-- Italian and English names live in the i18n messages, so renaming a group is a string change, and adding one is a
-- one-line constraint change, with no casts in the procedures that copy ingredient rows. null = «Da assegnare».
--
-- is_drink: an explicit flag, set by a person (never derived from the group, so wine for cooking stays an ingredient
-- even in «Vino e alcolici»). A drink is a stock item: price, stock and purchases are tracked as before, but
-- app.validate_recipe_lines refuses it as a recipe line (recipe_invalid, field code ingredient_is_drink), so
-- create_recipe, create_recipe_version and import_recipes (row-tagged like every other line error) refuse it, and the
-- connector's crea_ricetta / nuova_versione_ricetta answer drink_not_ingredient. Existing recipe versions are not
-- touched (immutable): only a new version is checked.
--
-- category (free text) stays: the CSV import procedure and app.create_ingredient still read and write it. The screens
-- and /api/ingredients no longer show or edit it; its few hand-typed values are mapped to stock_group below.

alter table public.ingredient
  add column stock_group text
    constraint ingredient_stock_group_ck check (stock_group in
      ('carne_pesce', 'latticini', 'ortofrutta', 'dispensa', 'dolci', 'bevande', 'vino_alcolici', 'altro')),
  add column is_drink boolean not null default false;

comment on column public.ingredient.stock_group is
  'Fixed group key (labels in i18n). null = «Da assegnare».';
comment on column public.ingredient.is_drink is
  'Bought for resale: tracked as stock, never a recipe ingredient (app.validate_recipe_lines).';
comment on column public.ingredient.category is
  'Legacy free text, replaced by stock_group (2026-12-12). Still written by the CSV import and app.create_ingredient.';

grant insert (stock_group, is_drink), update (stock_group, is_drink) on public.ingredient to authenticated;

-- The hand-typed categories in live data; anything else stays null («Da assegnare»).
update public.ingredient
   set stock_group = case lower(btrim(category))
                       when 'carne' then 'carne_pesce'
                       when 'latticini' then 'latticini'
                       when 'vino' then 'vino_alcolici'
                       when 'caffè' then 'dispensa'
                       when 'caffe' then 'dispensa'
                       when 'pasta fresca' then 'dispensa'
                     end
 where category is not null
   and lower(btrim(category)) in ('carne', 'latticini', 'vino', 'caffè', 'caffe', 'pasta fresca');

-- As 20261023100300_recipe_versions.sql, plus: a drink for resale is refused with the field code ingredient_is_drink.
create or replace function app.validate_recipe_lines(p_tenant uuid, p_type public.recipe_type, p_lines jsonb)
  returns jsonb
  language plpgsql stable
  set search_path = ''
as $$
declare
  errs jsonb := '[]';
  warnings jsonb := '[]';
  l record;
  ing record;
  tgt record;
  v_unit public.recipe_unit;
  v_field text;
begin
  for l in
    select e.value as line, (e.ord - 1)::int as i
      from jsonb_array_elements(p_lines) with ordinality as e(value, ord)
     order by e.ord
  loop
    v_unit := (l.line ->> 'unit')::public.recipe_unit;
    if l.line ->> 'ingredientId' is not null then
      v_field := 'lines.' || l.i || '.ingredientId';
      select i.base_unit, i.is_active, i.is_drink into ing from public.ingredient i
       where i.tenant_id = p_tenant and i.id = (l.line ->> 'ingredientId')::uuid;
      if not found then
        errs := errs || jsonb_build_object('field', v_field, 'code', 'unknown_ingredient');
      elsif ing.is_drink then
        errs := errs || jsonb_build_object('field', v_field, 'code', 'ingredient_is_drink');
      elsif not ing.is_active then
        errs := errs || jsonb_build_object('field', v_field, 'code', 'ingredient_inactive');
      elsif app.recipe_unit_dimension(v_unit) is distinct from
            (case ing.base_unit when 'kg' then 'mass' when 'l' then 'volume' else 'count' end) then
        errs := errs || jsonb_build_object('field', 'lines.' || l.i || '.unit', 'code', 'incompatible_units');
      end if;
    else
      v_field := 'lines.' || l.i || '.recipeKey';
      select k.type, k.is_active, v.output_unit into tgt
        from public.recipe_key k
        left join public.recipe v
          on v.tenant_id = k.tenant_id and v.recipe_key = k.id and v.version = k.current_version
       where k.tenant_id = p_tenant and k.id = (l.line ->> 'recipeKey')::uuid;
      if not found then
        errs := errs || jsonb_build_object('field', v_field, 'code', 'unknown_sub_recipe');
      elsif tgt.type = 'plate' or (tgt.type = 'batch' and p_type <> 'plate') then
        -- Nothing uses a plate; a batch is used only by plates, in portions.
        errs := errs || jsonb_build_object('field', v_field, 'code', 'line_target_not_allowed');
      elsif not tgt.is_active then
        errs := errs || jsonb_build_object('field', v_field, 'code', 'sub_recipe_inactive');
      elsif tgt.type = 'batch' then
        if v_unit <> 'porz' then
          errs := errs || jsonb_build_object('field', 'lines.' || l.i || '.unit', 'code', 'incompatible_units');
        end if;
      elsif app.recipe_unit_dimension(v_unit) is distinct from
            (case tgt.output_unit when 'kg' then 'mass' when 'l' then 'volume' else 'count' end) then
        errs := errs || jsonb_build_object('field', 'lines.' || l.i || '.unit', 'code', 'incompatible_units');
      end if;
    end if;
    if (l.line ->> 'yieldFactor')::numeric > 1 then
      warnings := warnings || jsonb_build_object('line', l.i + 1, 'code', 'yield_above_one');
    end if;
  end loop;
  if jsonb_array_length(errs) > 0 then
    raise exception 'recipe_invalid' using errcode = 'P0001', detail = errs::text;
  end if;
  return warnings;
end
$$;

-- As 20261208102300_connector_catalogue_write.sql, plus drink_not_ingredient for crea_ricetta / nuova_versione_ricetta.
create or replace function app.connector_write_code(p_state text, p_message text) returns text
  language sql
  immutable
  set search_path = ''
as $$
  select case
    when p_state = '42501' then 'forbidden'
    when p_state = 'P0002' then 'not_found'
    when p_state = '23505' or p_message in ('recipe_name_taken', 'name_taken') then 'name_taken'
    when p_message = 'version_conflict' then 'version_conflict'
    when p_message = 'recipe_drink_ingredient' then 'drink_not_ingredient'
    when p_state in ('P0001', '22023', '22P02', '22003', '22007', '22008', '23502', '23503', '23514', '2201E') then 'invalid_request'
    else 'internal' end
$$;

-- As 20261208102300_connector_catalogue_write.sql, plus: a recipe refused because a line is a drink for resale is re-raised
-- as recipe_drink_ingredient (same detail), which app.connector_write_code names drink_not_ingredient.
create or replace function app.connector_write_apply(p_tool text, p_body jsonb) returns jsonb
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
  v_msg text;
  v_det text;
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
    when 'crea_ricetta', 'nuova_versione_ricetta' then
      begin
        if p_tool = 'crea_ricetta' then
          v := public.create_recipe((p_body ->> 'type')::public.recipe_type, p_body - 'type');
        else
          v := public.create_recipe_version((p_body ->> 'recipeKey')::uuid, (p_body -> 'baseVersion')::integer, p_body - 'recipeKey' - 'baseVersion');
        end if;
      exception when sqlstate 'P0001' then
        get stacked diagnostics v_msg = message_text, v_det = pg_exception_detail;
        if v_msg = 'recipe_invalid' and v_det like '%"ingredient_is_drink"%' then
          raise exception 'recipe_drink_ingredient' using errcode = 'P0001', detail = v_det;
        end if;
        raise;
      end;
      v_id := (v ->> 'key')::uuid;
      if p_tool = 'crea_ricetta' then
        insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
          values (v_tenant, 'recipe', v_id, 'recipe.created_by_connector',
                  jsonb_build_object('name', btrim(p_body ->> 'name'), 'type', p_body ->> 'type', 'version', 1), v_user);
      else
        insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
          values (v_tenant, 'recipe', v_id, 'recipe.versioned_by_connector', jsonb_build_object('version', (v ->> 'version')::integer), v_user);
      end if;
    else
      raise exception 'invalid_request' using errcode = '22023';
  end case;
  return app.connector_recipe_view(v_tenant, v_id, (v ->> 'version')::integer) || jsonb_build_object('warnings', coalesce(v -> 'warnings', '[]'::jsonb));
end
$$;
