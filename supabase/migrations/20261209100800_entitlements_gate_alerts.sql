-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1, §3 point 1, ADR-039): alerts.
-- Re-creates the alert and rule procedures with ONE added line each,
-- `perform app.require_feature('<key>', '<procedure>');` right after the existing role check. Every body is copied unchanged from the newest
-- migration that defines it (named in the comment above each); grants are kept by create or replace.

-- acknowledge_alert (alerts), from 20261022150300_alert_ack.sql.
create or replace function public.acknowledge_alert(p_alert uuid) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.alert;
  v_role public.app_role := (select app.role());
begin
  if coalesce(v_role::text, '') not in ('owner', 'chef') then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  perform app.require_feature('alerts', 'acknowledge_alert');

  -- FOR UPDATE: two taps at once queue; the second then sees the first's acknowledgement.
  select * into v
    from public.alert a
   where a.id = p_alert
     and a.tenant_id = (select app.tenant_id())
     and (v_role = 'owner'
          or ('chef'::public.app_role = any (a.audience_roles) and not a.cost_bearing))
     for update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;

  if v.acknowledged_at is null then
    v.acknowledged_at := now();
    v.acknowledged_by := (select app.app_user_id());
    update public.alert
       set acknowledged_at = v.acknowledged_at, acknowledged_by = v.acknowledged_by
     where id = v.id;
  end if;
  return jsonb_build_object('acknowledgedAt', v.acknowledged_at, 'acknowledgedBy', v.acknowledged_by);
end
$$;

-- raise_test_alert (alerts), from 20261022150300_alert_ack.sql.
create or replace function public.raise_test_alert(p_include_kitchen boolean default false) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid := (select app.tenant_id());
  v_id uuid;
  v_inserted boolean;
begin
  if coalesce((select app.role())::text, '') <> 'owner' then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  perform app.require_feature('alerts', 'raise_test_alert');

  select r.alert_id, r.inserted into v_id, v_inserted
    from app.raise_alert(v_tenant,
           case when coalesce(p_include_kitchen, false) then 'test_alert_kitchen' else 'test_alert' end,
           'tenant', v_tenant, '{}') r;
  return jsonb_build_object('alertId', v_id, 'inserted', v_inserted);
end
$$;

-- set_ingredient_rules (alerts), from 20261030100200_rules_settings_procedures.sql.
create or replace function public.set_ingredient_rules(p_ingredient uuid, p_patch jsonb)
  returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  i public.ingredient;
  v_min numeric;
  v_target numeric;
  v_item_given boolean := false;
  v_item uuid;
  v_cur uuid;
  v_new uuid;
  s public.supplier_item;
  v_changed boolean;
begin
  perform app.require_rules_writer();
  perform app.require_feature('alerts', 'set_ingredient_rules');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.rules_patch_ok(p_patch, array['minLevel', 'targetLevel', 'preferredSupplierItemId']);

  if p_patch ? 'preferredSupplierItemId' then
    v_item_given := true;
    if jsonb_typeof(p_patch -> 'preferredSupplierItemId') = 'string'
       and (p_patch ->> 'preferredSupplierItemId') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      v_item := (p_patch ->> 'preferredSupplierItemId')::uuid;
    elsif jsonb_typeof(p_patch -> 'preferredSupplierItemId') <> 'null' then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
  end if;

  select x.* into i from public.ingredient x
   where x.tenant_id = v_tenant and x.id = p_ingredient
     for update;
  if not found then
    raise exception 'ingredient_not_found' using errcode = 'P0002';
  end if;
  if not i.is_stock then
    raise exception 'ingredient_not_stock' using errcode = 'P0001';
  end if;

  v_min := case when p_patch ? 'minLevel' then app.rules_numeric(p_patch -> 'minLevel', 100000, 4) else i.min_level end;
  v_target := case when p_patch ? 'targetLevel' then app.rules_numeric(p_patch -> 'targetLevel', 100000, 4) else i.target_level end;
  if v_min is not null and v_target is not null and v_target < v_min then
    raise exception 'levels_invalid' using errcode = 'P0001';
  end if;

  select si.id into v_cur from public.supplier_item si
   where si.tenant_id = v_tenant and si.ingredient_id = i.id and si.is_preferred and si.is_active;
  if v_item_given and v_item is not null then
    select si.* into s from public.supplier_item si
     where si.tenant_id = v_tenant and si.id = v_item and si.ingredient_id = i.id;
    if not found then
      raise exception 'supplier_item_not_found' using errcode = 'P0002';
    end if;
    if not s.is_active then
      raise exception 'supplier_item_inactive' using errcode = 'P0001';
    end if;
  end if;

  v_changed := v_min is distinct from i.min_level or v_target is distinct from i.target_level
               or (v_item_given and v_item is distinct from v_cur);
  if not v_changed then
    return jsonb_build_object('ingredientId', i.id, 'changed', false, 'minLevel', trim_scale(i.min_level),
                              'targetLevel', trim_scale(i.target_level), 'preferredSupplierItemId', v_cur);
  end if;

  update public.ingredient set min_level = v_min, target_level = v_target
   where tenant_id = v_tenant and id = i.id;
  if v_item_given and v_item is distinct from v_cur then
    -- Unset every other flagged item of this tenant's ingredient first (the unique index allows one active preferred).
    update public.supplier_item set is_preferred = false
     where tenant_id = v_tenant and ingredient_id = i.id and is_preferred and id is distinct from v_item;
    if v_item is not null then
      update public.supplier_item set is_preferred = true where tenant_id = v_tenant and id = v_item;
    end if;
  end if;
  v_new := case when v_item_given then v_item else v_cur end;

  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
    values (v_tenant, 'ingredient', i.id, 'ingredient.rules_changed',
      jsonb_build_object('min_level', trim_scale(i.min_level), 'target_level', trim_scale(i.target_level),
                         'preferred_supplier_item_id', v_cur),
      jsonb_build_object('min_level', trim_scale(v_min), 'target_level', trim_scale(v_target),
                         'preferred_supplier_item_id', v_new),
      v_user);
  return jsonb_build_object('ingredientId', i.id, 'changed', true, 'minLevel', trim_scale(v_min),
                            'targetLevel', trim_scale(v_target), 'preferredSupplierItemId', v_new);
end
$$;

-- set_recipe_rules (alerts), from 20261030100200_rules_settings_procedures.sql.
create or replace function public.set_recipe_rules(p_recipe_key uuid, p_patch jsonb)
  returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  k public.recipe_key;
  r public.recipe;
  v_min integer;
  v_target integer;
  v_prep integer;
  v_emin integer;
  v_etarget integer;
  v_changed boolean;
begin
  perform app.require_rules_writer();
  perform app.require_feature('alerts', 'set_recipe_rules');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.rules_patch_ok(p_patch, array['minPortions', 'targetPortions', 'prepTimeMin']);

  select x.* into k from public.recipe_key x
   where x.tenant_id = v_tenant and x.id = p_recipe_key
     for update;
  if not found then
    raise exception 'recipe_not_found' using errcode = 'P0002';
  end if;
  if k.type <> 'batch' then
    raise exception 'recipe_not_batch' using errcode = 'P0001';
  end if;
  select x.* into r from public.recipe x
   where x.tenant_id = v_tenant and x.recipe_key = k.id and x.version = k.current_version;

  v_min := case when p_patch ? 'minPortions' then app.rules_int(p_patch -> 'minPortions', 0, 10000, 'portions_invalid')
                else k.rule_min_portions end;
  v_target := case when p_patch ? 'targetPortions' then app.rules_int(p_patch -> 'targetPortions', 0, 10000, 'portions_invalid')
                   else k.rule_target_portions end;
  v_prep := case when p_patch ? 'prepTimeMin' then app.rules_int(p_patch -> 'prepTimeMin', 0, 1440, 'prep_time_invalid')
                 else k.rule_prep_time_min end;
  v_emin := coalesce(v_min, r.min_portions);
  v_etarget := coalesce(v_target, r.target_portions);
  if v_emin is not null and v_etarget is not null and v_etarget < v_emin then
    raise exception 'portions_invalid' using errcode = 'P0001';
  end if;

  v_changed := v_min is distinct from k.rule_min_portions or v_target is distinct from k.rule_target_portions
               or v_prep is distinct from k.rule_prep_time_min;
  if v_changed then
    update public.recipe_key set rule_min_portions = v_min, rule_target_portions = v_target, rule_prep_time_min = v_prep
     where tenant_id = v_tenant and id = k.id;
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
      values (v_tenant, 'recipe', k.id, 'recipe.rules_changed',
        jsonb_build_object('rule_min_portions', k.rule_min_portions, 'rule_target_portions', k.rule_target_portions,
                           'rule_prep_time_min', k.rule_prep_time_min),
        jsonb_build_object('rule_min_portions', v_min, 'rule_target_portions', v_target, 'rule_prep_time_min', v_prep),
        v_user);
  end if;
  return jsonb_build_object('recipeKey', k.id, 'changed', v_changed,
    'minPortions', v_emin, 'targetPortions', v_etarget, 'prepTimeMin', coalesce(v_prep, r.prep_time_min),
    'sources', jsonb_build_object(
      'min', case when v_min is not null then 'rule' when r.min_portions is not null then 'version' end,
      'target', case when v_target is not null then 'rule' when r.target_portions is not null then 'version' end,
      'prep', case when v_prep is not null then 'rule' when r.prep_time_min is not null then 'version' end));
end
$$;
