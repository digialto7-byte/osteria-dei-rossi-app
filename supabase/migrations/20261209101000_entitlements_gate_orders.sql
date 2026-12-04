-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1, §3 point 1, ADR-039): orders.
-- Re-creates the table, order and menu procedures (fire_course checks orders only; its stock, batch and cost writes are integrity side effects and stay ungated) with ONE added line each,
-- `perform app.require_feature('<key>', '<procedure>');` right after the existing role check. Every body is copied unchanged from the newest
-- migration that defines it (named in the comment above each); grants are kept by create or replace.

-- add_order_line (orders), from 20261206220100_uscita_order_entry.sql.
create or replace function public.add_order_line(p_session uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_line uuid;
  v_item uuid;
  v_at timestamptz;
  v_qty numeric := 1;
  v_weight integer;
  v_unit text;
  v_pw integer;
  v_per100 numeric;
  v_course public.course;
  v_segue boolean := false;
  v_uscita smallint;
  v_note text;
  v_shared boolean := false;
  v_reply jsonb;
  s public.table_session;
  i public.menu_item;
  a record;
  v_keys uuid[];
  v_now timestamptz;
  v_price numeric;
  v_vat numeric;
  v_source text;
  v_row public.order_line;
begin
  perform app.require_table_operator();
  perform app.require_feature('orders', 'add_order_line');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  if p_session is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  perform app.menu_keys_ok(p_body,
    array['lineId', 'menuItemId', 'clientUpdatedAt', 'qty', 'course', 'uscita', 'segue', 'note', 'isShared', 'weightG'],
    array['lineId', 'menuItemId', 'clientUpdatedAt']);
  v_line := app.order_uuid(p_body -> 'lineId');
  v_item := app.order_uuid(p_body -> 'menuItemId');
  v_at := app.parse_client_time(p_body -> 'clientUpdatedAt');
  if p_body ? 'qty' then
    v_qty := app.order_qty(p_body -> 'qty');
  end if;
  if p_body ? 'course' then
    v_course := app.order_course(p_body -> 'course');
  end if;
  -- uscita (comanda per uscita) replaces the legacy segue: one or the other, never both.
  if p_body ? 'uscita' and p_body ? 'segue' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  if p_body ? 'uscita' then
    v_uscita := app.order_uscita(p_body -> 'uscita');
  end if;
  if p_body ? 'segue' then
    v_segue := app.menu_bool(p_body -> 'segue');
  end if;
  if p_body ? 'note' then
    v_note := app.order_note(p_body -> 'note');
  end if;
  if p_body ? 'isShared' then
    v_shared := app.menu_bool(p_body -> 'isShared');
  end if;

  -- A replay (or a collision) of the client's line id comes before every state check.
  v_reply := app.order_add_replay(v_tenant, v_line, p_session, v_item);
  if v_reply is not null then
    return v_reply;
  end if;
  -- The weight is judged against the tenant's maximum in force now (a queued offline op above a lowered maximum is rejected here).
  if p_body ? 'weightG' then
    v_weight := app.order_weight(p_body -> 'weightG', v_tenant);
  end if;

  select x.* into s from public.table_session x
   where x.tenant_id = v_tenant and x.id = p_session
     for share;
  if not found then
    raise exception 'session_not_found' using errcode = 'P0002';
  end if;
  if s.closed_at is not null then
    raise exception 'session_closed' using errcode = 'P0001';
  end if;

  select m.* into i from public.menu_item m where m.tenant_id = v_tenant and m.id = v_item;
  if not found then
    raise exception 'menu_item_not_found' using errcode = 'P0002';
  end if;

  -- Shared locks on the live batches of the dish, then the availability in a new statement (sees what a concurrent
  -- discard committed before releasing its lock).
  if i.recipe_key is not null then
    select array_agg(distinct n.batch_key) into v_keys from app.plate_batch_needs(v_tenant, array[i.recipe_key]) n;
    if v_keys is not null then
      perform app.lock_live_batches(v_tenant, v_keys);
    end if;
  end if;
  v_now := clock_timestamp();
  select v.* into a from app.menu_item_availability(v_tenant, array[i.id], v_now) v;
  if not a.available then
    raise exception 'item_unavailable' using errcode = 'P0001',
      detail = jsonb_build_object('menuItemId', i.id, 'reason', a.reason,
                                  'portionsLeft', trim_scale(a.portions_left))::text;
  end if;

  -- The price, frozen for good.
  select p.price, p.vat_rate, p.price_unit, p.portion_weight_g into v_price, v_vat, v_unit, v_pw
    from app.menu_item_sale_terms_at(v_tenant, array[i.id], v_now) p;
  if v_vat is null then
    raise exception 'price_missing' using errcode = 'P0001';
  end if;
  if v_unit = 'etto' then
    -- A weighted dish: the weight is required, the line is one plate (qty 1), and the reference portion weight must exist.
    if v_weight is null then
      raise exception 'weight_required' using errcode = 'P0001';
    end if;
    if v_qty <> 1 then
      raise exception 'qty_invalid' using errcode = 'P0001';
    end if;
    if v_pw is null then
      raise exception 'portion_weight_missing' using errcode = 'P0001';
    end if;
  elsif v_weight is not null then
    raise exception 'weight_not_allowed' using errcode = 'P0001';
  end if;
  if i.push_until > v_now and i.push_price is not null then
    v_price := i.push_price;
    v_source := 'push';
  else
    v_source := 'menu';
  end if;
  -- The per-etto price (the push price while it runs) is frozen on the line; the line price is the one rounding (D-4, L-1).
  if v_unit = 'etto' then
    v_per100 := v_price;
    v_price := app.weight_line_price(v_per100, v_weight);
  end if;

  -- The uscita: the one given; else legacy segue true -> 2; else the default of the final course. segue mirrors it in the same insert,
  -- so old bundles and every legacy reader keep seeing the truth.
  v_course := coalesce(v_course, i.course_default);
  if v_uscita is null then
    v_uscita := case when v_segue then 2 else app.uscita_default(v_course) end;
  end if;
  v_segue := v_uscita >= 2;

  begin
    insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, uscita, segue, note, is_shared,
                                   unit_price, vat_rate, price_source, client_updated_at,
                                   weight_g, price_per_100g, portion_weight_g,
                                   created_at, created_by, updated_at, updated_by)
      values (v_line, v_tenant, s.id, i.id, v_course, v_qty, v_uscita, v_segue, v_note, v_shared,
              v_price, v_vat, v_source, v_at,
              v_weight, v_per100, case when v_unit = 'etto' then v_pw end,
              v_now, v_user, v_now, v_user)
      returning * into v_row;
  exception when unique_violation then
    v_reply := app.order_add_replay(v_tenant, v_line, p_session, v_item);
    if v_reply is null then
      raise;
    end if;
    return v_reply;
  end;

  return jsonb_build_object(
    'created', true,
    'line', app.order_line_json(v_row),
    'item', jsonb_build_object('id', i.id, 'available', true, 'unavailableReason', null,
                               'portionsLeft', trim_scale(a.portions_left), 'lowStock', a.low_stock));
end
$$;

-- call_uscita (orders), from 20261206220200_uscita_fire_call.sql.
create or replace function public.call_uscita(p_session uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_uscita smallint;
  v_n integer;
  v_inserted integer;
  c public.uscita_call;
  s public.table_session;
begin
  perform app.require_table_operator();
  perform app.require_feature('orders', 'call_uscita');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  if p_session is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  perform app.menu_keys_ok(p_body, array['uscita'], array['uscita']);
  v_uscita := app.order_uscita(p_body -> 'uscita');
  if v_uscita < 2 then
    raise exception 'invalid_request' using errcode = '22023';
  end if;

  -- Session FOR SHARE (a close takes it FOR UPDATE and waits for us), then the held lines FOR UPDATE in id order.
  select z.* into s from public.table_session z where z.tenant_id = v_tenant and z.id = p_session for share;
  if not found then
    raise exception 'session_not_found' using errcode = 'P0002';
  end if;
  if s.closed_at is not null then
    raise exception 'session_closed' using errcode = 'P0001';
  end if;
  perform 1
    from public.order_line l
   where l.tenant_id = v_tenant and l.table_session_id = p_session and l.uscita = v_uscita
     and l.fired_at is not null and l.voided_at is null
   order by l.id
     for update;

  for v_n in 1 .. 2 loop
    -- A call that exists (a new statement: one committed while we waited counts).
    select u.* into c from public.uscita_call u
     where u.tenant_id = v_tenant and u.table_session_id = p_session and u.uscita = v_uscita;
    if found then
      if c.called_by = v_user then
        return jsonb_build_object('changed', false, 'call', app.uscita_call_json(c), 'lines', app.uscita_lines_json(v_tenant, p_session, v_uscita));
      end if;
      return jsonb_build_object('conflict', jsonb_build_object('reason', 'already_called', 'uscita', v_uscita, 'calledAt', c.called_at));
    end if;
    -- Nothing held (every dish voided, or the send was refused): nothing is written.
    if not exists (select 1 from app.held_lines(v_tenant, p_session, v_uscita)) then
      return jsonb_build_object('conflict', jsonb_build_object('reason', 'nothing_waiting', 'uscita', v_uscita));
    end if;
    insert into public.uscita_call (tenant_id, table_session_id, uscita, called_at, called_by, cause)
      values (v_tenant, p_session, v_uscita, clock_timestamp(), v_user, 'call')
      on conflict on constraint uscita_call_once_uq do nothing
      returning * into c;
    get diagnostics v_inserted = row_count;
    if v_inserted = 1 then
      return jsonb_build_object('changed', true, 'call', app.uscita_call_json(c), 'lines', app.uscita_lines_json(v_tenant, p_session, v_uscita));
    end if;
    -- A concurrent call won the unique key: answer as for an existing call.
  end loop;
  raise exception 'uscita_call_lost' using errcode = 'XX000';
end
$$;

-- close_table (orders), from 20261110100200_close_table.sql.
create or replace function public.close_table(p_session uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_table_operator();
  perform app.require_feature('orders', 'close_table');
  return app.close_session_at(app.tenant_id(), app.app_user_id(), p_session, p_body, clock_timestamp());
end
$$;

-- create_dining_table (orders), from 20261031100400_dining_tables_coperto.sql.
create or replace function public.create_dining_table(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_name text;
  v_position integer := 0;
  v_id uuid;
  v_con text;
begin
  perform app.require_menu_writer();
  perform app.require_feature('orders', 'create_dining_table');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.menu_keys_ok(p_body, array['name', 'position'], array['name']);
  v_name := app.menu_text(p_body -> 'name', 40, 'name_invalid');
  if p_body ? 'position' then
    v_position := app.menu_int(p_body -> 'position', 0, 9999, 'position_invalid');
  end if;
  if exists (select 1 from public.dining_table o
              where o.tenant_id = v_tenant and o.is_active and o.name_norm = app.normalise_name(v_name)) then
    raise exception 'table_name_taken' using errcode = 'P0001';
  end if;
  begin
    insert into public.dining_table (tenant_id, name, position, created_by, updated_by)
      values (v_tenant, v_name, v_position, v_user, v_user)
      returning id into v_id;
  exception when unique_violation then
    get stacked diagnostics v_con = constraint_name;
    if v_con = 'dining_table_name_uq' then
      raise exception 'table_name_taken' using errcode = 'P0001';
    end if;
    raise;
  end;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'dining_table', v_id, 'dining_table.created',
            jsonb_build_object('name', v_name, 'position', v_position, 'is_active', true), v_user);
  return jsonb_build_object('table', (app.dining_tables_json(v_tenant, array[v_id])) -> 0);
end
$$;

-- create_menu_item (orders), from 20261130100100_weight_menu.sql.
create or replace function public.create_menu_item(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_name text;
  v_category text;
  v_course public.course;
  v_recipe uuid;
  v_price numeric;
  v_vat numeric;
  v_unit text := 'portion';
  v_pw integer;
  v_position integer := 0;
  v_available boolean := true;
  v_id uuid;
  v_con text;
begin
  perform app.require_menu_writer();
  perform app.require_feature('orders', 'create_menu_item');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.menu_keys_ok(p_body,
    array['name', 'category', 'course', 'recipeKey', 'price', 'vatRate', 'position', 'available', 'priceUnit', 'portionWeightG'],
    array['name', 'category', 'course', 'recipeKey', 'price', 'vatRate']);

  v_name := app.menu_text(p_body -> 'name', 80, 'name_invalid');
  v_category := app.menu_text(p_body -> 'category', 40, 'category_invalid');
  v_course := app.menu_course(p_body -> 'course');
  v_recipe := app.menu_uuid_or_null(p_body -> 'recipeKey');
  v_price := app.menu_price(p_body -> 'price');
  v_vat := app.menu_vat(p_body -> 'vatRate', 'vat_rate_invalid');
  if p_body ? 'priceUnit' then
    if jsonb_typeof(p_body -> 'priceUnit') <> 'string' then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    v_unit := p_body ->> 'priceUnit';
    if v_unit not in ('portion', 'etto') then
      raise exception 'price_unit_invalid' using errcode = 'P0001';
    end if;
  end if;
  if p_body ? 'portionWeightG' and jsonb_typeof(p_body -> 'portionWeightG') <> 'null' then
    v_pw := app.menu_int(p_body -> 'portionWeightG', 10, 3000, 'portion_weight_invalid');
  end if;
  -- P-2: a dish sold per etto needs the grams that make one portion of its recipe.
  if v_unit = 'etto' and v_pw is null then
    raise exception 'portion_weight_missing' using errcode = 'P0001';
  end if;
  if p_body ? 'position' then
    v_position := app.menu_int(p_body -> 'position', 0, 9999, 'position_invalid');
  end if;
  if p_body ? 'available' then
    v_available := app.menu_bool(p_body -> 'available');
  end if;

  if v_recipe is not null then
    perform app.menu_check_recipe(v_tenant, v_recipe);
    if exists (select 1 from public.menu_item o
                where o.tenant_id = v_tenant and o.is_active and o.recipe_key = v_recipe) then
      raise exception 'recipe_already_on_menu' using errcode = 'P0001';
    end if;
  end if;
  if exists (select 1 from public.menu_item o
              where o.tenant_id = v_tenant and o.is_active and o.name_norm = app.normalise_name(v_name)) then
    raise exception 'menu_item_name_taken' using errcode = 'P0001';
  end if;

  begin
    insert into public.menu_item (tenant_id, name, category, course_default, recipe_key, position, is_available,
                                  created_by, updated_by)
      values (v_tenant, v_name, v_category, v_course, v_recipe, v_position, v_available, v_user, v_user)
      returning id into v_id;
  exception when unique_violation then
    get stacked diagnostics v_con = constraint_name;
    if v_con = 'menu_item_recipe_uq' then
      raise exception 'recipe_already_on_menu' using errcode = 'P0001';
    elsif v_con = 'menu_item_name_uq' then
      raise exception 'menu_item_name_taken' using errcode = 'P0001';
    end if;
    raise;
  end;
  insert into public.menu_item_price (tenant_id, menu_item_id, price, price_unit, portion_weight_g, vat_rate, created_by)
    values (v_tenant, v_id, v_price, v_unit, v_pw, v_vat, v_user);

  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'menu_item', v_id, 'menu_item.created',
      jsonb_build_object('name', v_name, 'category', v_category, 'course_default', v_course::text,
                         'recipe_key', v_recipe, 'position', v_position, 'is_available', v_available,
                         'price', trim_scale(v_price), 'vat_rate', trim_scale(v_vat),
                         'price_unit', v_unit, 'portion_weight_g', v_pw),
      v_user);
  return jsonb_build_object('item', (app.menu_items_json(v_tenant, array[v_id])) -> 0);
end
$$;

-- create_table_group (orders), from 20261124100200_reservation_settings.sql.
create or replace function public.create_table_group(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_day_closer();
  perform app.require_feature('orders', 'create_table_group');
  return app.create_table_group_at(app.tenant_id(), app.app_user_id(), p_body);
end
$$;

-- deactivate_table_group (orders), from 20261124100200_reservation_settings.sql.
create or replace function public.deactivate_table_group(p_group uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_day_closer();
  perform app.require_feature('orders', 'deactivate_table_group');
  return app.deactivate_table_group_at(app.tenant_id(), app.app_user_id(), p_group);
end
$$;

-- fire_course (orders), from 20261206220200_uscita_fire_call.sql.
create or replace function public.fire_course(p_session uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_arr jsonb;
  v_ids uuid[];
  v_n integer;
  v_now timestamptz;
  v_to_fire uuid[] := '{}';
  v_fired uuid[];
  v_skipped jsonb := '[]'::jsonb;
  v_ings uuid[] := '{}';
  v_keys uuid[] := '{}';
  v_locked uuid[];
  v_recipe uuid;
  v_unbooked uuid[];
  v_hold boolean := false;
  v_held uuid[];
  s public.table_session;
  x public.order_line;
  m public.menu_item;
  n record;
  d record;
begin
  perform app.require_table_operator();
  perform app.require_feature('orders', 'fire_course');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  if p_session is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  perform app.menu_keys_ok(p_body, array['lineIds', 'hold'], array['lineIds']);
  -- Comanda per uscita: hold (a JSON boolean, absent = false) keeps the later uscite of this send waiting for their call.
  if p_body ? 'hold' then
    if jsonb_typeof(p_body -> 'hold') <> 'boolean' then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    v_hold := (p_body ->> 'hold')::boolean;
  end if;
  v_arr := p_body -> 'lineIds';
  if jsonb_typeof(v_arr) <> 'array' or jsonb_array_length(v_arr) not between 1 and 50 then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_ids := array(select app.order_uuid(e.value) from jsonb_array_elements(v_arr) e);
  if (select count(distinct u) from unnest(v_ids) u) <> cardinality(v_ids) then
    raise exception 'invalid_request' using errcode = '22023';
  end if;

  -- Session FOR SHARE (a close takes it FOR UPDATE and waits for us), then the lines FOR UPDATE in id order.
  select z.* into s from public.table_session z where z.tenant_id = v_tenant and z.id = p_session for share;
  if not found then
    raise exception 'session_not_found' using errcode = 'P0002';
  end if;
  if s.closed_at is not null then
    raise exception 'session_closed' using errcode = 'P0001';
  end if;
  perform 1
    from public.order_line l
   where l.tenant_id = v_tenant and l.table_session_id = p_session and l.id = any (v_ids)
   order by l.id
     for update;
  get diagnostics v_n = row_count;
  if v_n <> cardinality(v_ids) then
    raise exception 'line_not_found' using errcode = 'P0002';
  end if;

  -- The lines as they are now (a new statement: an edit committed while we waited is what the kitchen cooks).
  for x in
    select l.* from public.order_line l where l.tenant_id = v_tenant and l.id = any (v_ids) order by l.id
  loop
    if x.voided_at is not null then
      v_skipped := v_skipped || jsonb_build_object('lineId', x.id, 'reason', 'voided');
    elsif x.fired_at is not null then
      v_skipped := v_skipped || jsonb_build_object('lineId', x.id, 'reason', 'already_fired');
    else
      v_to_fire := v_to_fire || x.id;
    end if;
  end loop;

  if cardinality(v_to_fire) > 0 then
    v_now := clock_timestamp();
    update public.order_line set fired_at = v_now, fired_by = v_user
     where tenant_id = v_tenant and id = any (v_to_fire);

    -- What every line needs, to take all the locks first (stock locks, then batch rows).
    for x in
      select l.* from public.order_line l where l.tenant_id = v_tenant and l.id = any (v_to_fire) order by l.id
    loop
      select i.* into m from public.menu_item i where i.tenant_id = v_tenant and i.id = x.menu_item_id;
      if m.recipe_key is not null then
        select r.id into v_recipe
          from public.recipe r
          join public.recipe_key k on k.tenant_id = r.tenant_id and k.id = r.recipe_key and k.current_version = r.version
         where r.tenant_id = v_tenant and r.recipe_key = m.recipe_key;
        v_keys := v_keys || array(select b.batch_key from app.plate_batch_needs(v_tenant, array[m.recipe_key]) b);
        v_ings := v_ings || array(
          select r.ingredient_id
            from app.plate_raw_needs(v_tenant, v_recipe) r
            join public.ingredient g on g.tenant_id = v_tenant and g.id = r.ingredient_id and g.is_stock
           where round(app.order_line_portions(x.qty, x.weight_g, x.portion_weight_g) * r.need, 4) > 0);
      end if;
    end loop;
    perform app.lock_ingredient_stock(v_tenant, v_ings);
    v_locked := app.lock_fire_batches(v_tenant, v_keys);

    -- Depletion and cost, line by line in id order.
    for x in
      select l.* from public.order_line l where l.tenant_id = v_tenant and l.id = any (v_to_fire) order by l.id
    loop
      select i.* into m from public.menu_item i where i.tenant_id = v_tenant and i.id = x.menu_item_id;
      v_recipe := null;
      v_unbooked := '{}';
      if m.recipe_key is not null then
        select r.id into v_recipe
          from public.recipe r
          join public.recipe_key k on k.tenant_id = r.tenant_id and k.id = r.recipe_key and k.current_version = r.version
         where r.tenant_id = v_tenant and r.recipe_key = m.recipe_key;
        for n in
          select b.batch_key, b.need from app.plate_batch_needs(v_tenant, array[m.recipe_key]) b order by b.batch_key
        loop
          for d in
            select * from app.deplete_line_batches(v_tenant, v_user, x.id, n.batch_key, round(app.order_line_portions(x.qty, x.weight_g, x.portion_weight_g) * n.need, 4), v_now, v_locked)
          loop
            if d.shortage and d.batch_id is null then
              v_unbooked := v_unbooked || n.batch_key;
            end if;
          end loop;
        end loop;
        for n in
          select r.ingredient_id, round(app.order_line_portions(x.qty, x.weight_g, x.portion_weight_g) * r.need, 4) as q
            from app.plate_raw_needs(v_tenant, v_recipe) r
            join public.ingredient g on g.tenant_id = v_tenant and g.id = r.ingredient_id and g.is_stock
           order by r.ingredient_id
        loop
          continue when n.q <= 0;
          perform app.post_plate_raw_outflow(v_tenant, v_user, n.ingredient_id, n.q, x.id, v_now);
        end loop;
      end if;
      perform app.freeze_line_cost(v_tenant, v_user, x.id, v_recipe, v_unbooked, v_now);
    end loop;

    -- Without hold, a send is also the call of every later uscita it fired (what "Invia a seguire" meant: every op an old bundle
    -- queues). One row per uscita, the first one wins; no new lock beyond the unique index.
    if not v_hold then
      insert into public.uscita_call (tenant_id, table_session_id, uscita, called_at, called_by, cause)
        select distinct v_tenant, p_session, l.uscita, v_now, v_user, 'fire_now'
          from public.order_line l
         where l.tenant_id = v_tenant and l.id = any (v_to_fire) and l.uscita >= 2
        on conflict on constraint uscita_call_once_uq do nothing;
    end if;
  end if;

  -- The lines this call fired that are held now (plan 3.1), read in a new statement.
  select coalesce(array_agg(l.id order by l.id), '{}') into v_held
    from public.order_line l
   where l.tenant_id = v_tenant and l.id = any (v_to_fire) and app.line_held(v_tenant, l);

  v_fired := v_to_fire;
  return jsonb_build_object(
    'lines', coalesce((
      select jsonb_agg(app.order_line_json(l) order by l.course, l.created_at, l.id)
        from public.order_line l
       where l.tenant_id = v_tenant and l.id = any (v_ids)), '[]'::jsonb),
    'fired', to_jsonb(coalesce(v_fired, '{}'::uuid[])),
    'skipped', v_skipped,
    'held', to_jsonb(v_held));
end
$$;

-- open_table (orders), from 20261124100650_reservation_joined_tables.sql.
create or replace function public.open_table(p_table uuid, p_session uuid, p_covers integer) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  t public.dining_table;
  x public.table_session;
  v_open uuid;
  v_opened timestamptz;
  v_amount numeric;
  v_vat numeric;
  v_con text;
begin
  perform app.require_table_operator();
  perform app.require_feature('orders', 'open_table');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  if p_session is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  if p_covers is null or p_covers < 1 or p_covers > 99 then
    raise exception 'covers_invalid' using errcode = 'P0001';
  end if;

  select d.* into t from public.dining_table d
   where d.tenant_id = v_tenant and d.id = p_table
     for update;
  if not found then
    raise exception 'table_not_found' using errcode = 'P0002';
  end if;

  -- The client's id: a replay, a collision with another table or tenant, or a closed session.
  select s.* into x from public.table_session s where s.id = p_session;
  if found then
    if x.tenant_id <> v_tenant or x.dining_table_id <> t.id then
      raise exception 'session_id_conflict' using errcode = 'P0001';
    end if;
    if x.closed_at is not null then
      raise exception 'session_closed' using errcode = 'P0001';
    end if;
    return jsonb_build_object('created', false, 'session', app.table_session_json(v_tenant, x.id, false));
  end if;

  if not t.is_active then
    raise exception 'table_inactive' using errcode = 'P0001';
  end if;
  select s.id into v_open from public.table_session s
   where s.tenant_id = v_tenant and s.dining_table_id = t.id and s.closed_at is null;
  if found then
    raise exception 'table_already_open' using errcode = 'P0001',
      detail = jsonb_build_object('sessionId', v_open)::text;
  end if;
  -- A table of a seated combined booking belongs to the party at the lead table until that session closes (reservations A7b).
  if app.table_joined_to(v_tenant, t.id) is not null then
    raise exception 'table_joined' using errcode = 'P0001';
  end if;

  v_opened := clock_timestamp();
  select c.amount, c.vat_rate into v_amount, v_vat from app.coperto_settings(v_tenant) c;
  begin
    insert into public.table_session (id, tenant_id, dining_table_id, table_name, covers, opened_at, opened_by,
                                      business_date, coperto_amount, coperto_vat_rate, created_by, updated_by)
      values (p_session, v_tenant, t.id, t.name, p_covers, v_opened, v_user,
              app.business_date(v_tenant, v_opened), v_amount, v_vat, v_user, v_user);
  exception when unique_violation then
    get stacked diagnostics v_con = constraint_name;
    if v_con = 'table_session_open_uq' then
      select s.id into v_open from public.table_session s
       where s.tenant_id = v_tenant and s.dining_table_id = t.id and s.closed_at is null;
      raise exception 'table_already_open' using errcode = 'P0001',
        detail = jsonb_build_object('sessionId', v_open)::text;
    end if;
    raise exception 'session_id_conflict' using errcode = 'P0001';
  end;
  return jsonb_build_object('created', true, 'session', app.table_session_json(v_tenant, p_session, false));
end
$$;

-- remove_order_line (orders), from 20261101100400_edit_order_line.sql.
create or replace function public.remove_order_line(p_line uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_at timestamptz;
  v_session uuid;
  s public.table_session;
  x public.order_line;
  v_row public.order_line;
begin
  perform app.require_table_operator();
  perform app.require_feature('orders', 'remove_order_line');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  if p_line is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  perform app.menu_keys_ok(p_body, array['clientUpdatedAt'], array['clientUpdatedAt']);
  v_at := app.parse_client_time(p_body -> 'clientUpdatedAt');

  select l.table_session_id into v_session from public.order_line l where l.tenant_id = v_tenant and l.id = p_line;
  if not found then
    raise exception 'line_not_found' using errcode = 'P0002';
  end if;
  select z.* into s from public.table_session z where z.tenant_id = v_tenant and z.id = v_session for share;
  select l.* into x from public.order_line l where l.tenant_id = v_tenant and l.id = p_line for update;

  if x.voided_at is not null then
    -- The replay of this very removal; any other voided line is final.
    if x.void_reason = 'entry_removed' and x.voided_by = v_user and x.client_updated_at = v_at then
      return jsonb_build_object('changed', false, 'line', app.order_line_json(x));
    end if;
    return app.order_conflict('voided', x);
  end if;
  if x.fired_at is not null then
    return app.order_conflict('fired', x);
  end if;
  if s.closed_at is not null then
    return app.order_conflict('session_closed', x);
  end if;
  if v_at < x.client_updated_at or (v_at = x.client_updated_at and x.updated_by <> v_user) then
    return app.order_conflict('stale', x);
  end if;

  update public.order_line
     set voided_at = clock_timestamp(),
         voided_by = v_user,
         void_reason = 'entry_removed',
         client_updated_at = v_at,
         updated_at = clock_timestamp(),
         updated_by = v_user
   where tenant_id = v_tenant and id = x.id
   returning * into v_row;
  return jsonb_build_object('changed', true, 'line', app.order_line_json(v_row));
end
$$;

-- set_sale_settings (orders), from 20261031100400_dining_tables_coperto.sql.
create or replace function public.set_sale_settings(p_patch jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_amount numeric;
  v_vat numeric;
  s public.sale_settings;
  v_found boolean;
  v_id uuid;
begin
  perform app.require_menu_writer();
  perform app.require_feature('orders', 'set_sale_settings');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.menu_keys_ok(p_patch, array['copertoAmount', 'copertoVatRate'], array['copertoAmount', 'copertoVatRate']);

  if jsonb_typeof(p_patch -> 'copertoAmount') = 'number' then
    v_amount := (p_patch ->> 'copertoAmount')::numeric;
  elsif jsonb_typeof(p_patch -> 'copertoAmount') <> 'null' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  if jsonb_typeof(p_patch -> 'copertoVatRate') = 'number' then
    v_vat := (p_patch ->> 'copertoVatRate')::numeric;
  elsif jsonb_typeof(p_patch -> 'copertoVatRate') <> 'null' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  if (v_amount is null) <> (v_vat is null) then
    raise exception 'coperto_invalid' using errcode = 'P0001';
  end if;
  if v_amount is not null then
    if v_amount <= 0 or v_amount > 100 or v_amount <> round(v_amount, 2) then
      raise exception 'coperto_invalid' using errcode = 'P0001';
    end if;
    if not (v_vat = any (app.allowed_vat_rates())) then
      raise exception 'vat_rate_invalid' using errcode = 'P0001';
    end if;
  end if;

  -- One writer per tenant at a time: the settings row may not exist yet, so the tenant row is the lock.
  perform 1 from public.tenant t where t.id = v_tenant for no key update;
  select x.* into s from public.sale_settings x where x.tenant_id = v_tenant;
  v_found := found;
  if (not v_found and v_amount is null)
     or (v_found and s.coperto_amount is not distinct from v_amount and s.coperto_vat_rate is not distinct from v_vat) then
    return jsonb_build_object('changed', false, 'coperto',
      case when v_amount is null then null
           else jsonb_build_object('amount', trim_scale(v_amount), 'vatRate', trim_scale(v_vat)) end);
  end if;

  if v_found then
    update public.sale_settings
       set coperto_amount = v_amount, coperto_vat_rate = v_vat, updated_at = now(), updated_by = v_user
     where tenant_id = v_tenant
     returning id into v_id;
  else
    insert into public.sale_settings (tenant_id, coperto_amount, coperto_vat_rate, created_by, updated_by)
      values (v_tenant, v_amount, v_vat, v_user, v_user)
      returning id into v_id;
  end if;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
    values (v_tenant, 'sale_settings', v_id, 'sale_settings.changed',
      jsonb_build_object('coperto_amount', trim_scale(s.coperto_amount), 'coperto_vat_rate', trim_scale(s.coperto_vat_rate)),
      jsonb_build_object('coperto_amount', trim_scale(v_amount), 'coperto_vat_rate', trim_scale(v_vat)), v_user);
  return jsonb_build_object('changed', true, 'coperto',
    case when v_amount is null then null
         else jsonb_build_object('amount', trim_scale(v_amount), 'vatRate', trim_scale(v_vat)) end);
end
$$;

-- set_session_service (orders), from 20261120100400_session_service.sql.
create or replace function public.set_session_service(p_session uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_day_closer();
  perform app.require_feature('orders', 'set_session_service');
  return app.set_session_service_at(app.tenant_id(), app.app_user_id(), p_session, p_body, null);
end
$$;

-- update_dining_table (orders), from 20261031100400_dining_tables_coperto.sql.
create or replace function public.update_dining_table(p_table uuid, p_patch jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  t public.dining_table;
  v_name text;
  v_position integer;
  v_active boolean;
  v_before jsonb := '{}'::jsonb;
  v_after jsonb := '{}'::jsonb;
  v_con text;
begin
  perform app.require_menu_writer();
  perform app.require_feature('orders', 'update_dining_table');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.menu_keys_ok(p_patch, array['name', 'position', 'active'], null);

  -- The same row lock open_table takes first: a deactivation and an opening of one table are serialised.
  select x.* into t from public.dining_table x
   where x.tenant_id = v_tenant and x.id = p_table
     for update;
  if not found then
    raise exception 'table_not_found' using errcode = 'P0002';
  end if;

  v_name := case when p_patch ? 'name' then app.menu_text(p_patch -> 'name', 40, 'name_invalid') else t.name end;
  v_position := case when p_patch ? 'position' then app.menu_int(p_patch -> 'position', 0, 9999, 'position_invalid')
                     else t.position end;
  v_active := case when p_patch ? 'active' then app.menu_bool(p_patch -> 'active') else t.is_active end;

  if t.is_active and not v_active
     and exists (select 1 from public.table_session s
                  where s.tenant_id = v_tenant and s.dining_table_id = t.id and s.closed_at is null) then
    raise exception 'table_open' using errcode = 'P0001';
  end if;
  if v_active and (app.normalise_name(v_name) <> t.name_norm or not t.is_active)
     and exists (select 1 from public.dining_table o
                  where o.tenant_id = v_tenant and o.is_active and o.name_norm = app.normalise_name(v_name)
                    and o.id <> t.id) then
    raise exception 'table_name_taken' using errcode = 'P0001';
  end if;

  if v_name is distinct from t.name then
    v_before := v_before || jsonb_build_object('name', t.name);
    v_after := v_after || jsonb_build_object('name', v_name);
  end if;
  if v_position is distinct from t.position then
    v_before := v_before || jsonb_build_object('position', t.position);
    v_after := v_after || jsonb_build_object('position', v_position);
  end if;
  if v_active is distinct from t.is_active then
    v_before := v_before || jsonb_build_object('is_active', t.is_active);
    v_after := v_after || jsonb_build_object('is_active', v_active);
  end if;
  if v_before = '{}'::jsonb then
    return jsonb_build_object('changed', false, 'table', (app.dining_tables_json(v_tenant, array[t.id])) -> 0);
  end if;

  begin
    update public.dining_table
       set name = v_name, position = v_position, is_active = v_active, updated_at = now(), updated_by = v_user
     where tenant_id = v_tenant and id = t.id;
  exception when unique_violation then
    get stacked diagnostics v_con = constraint_name;
    if v_con = 'dining_table_name_uq' then
      raise exception 'table_name_taken' using errcode = 'P0001';
    end if;
    raise;
  end;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
    values (v_tenant, 'dining_table', t.id, 'dining_table.updated', v_before, v_after, v_user);
  return jsonb_build_object('changed', true, 'table', (app.dining_tables_json(v_tenant, array[t.id])) -> 0);
end
$$;

-- update_menu_item (orders), from 20261130100100_weight_menu.sql.
create or replace function public.update_menu_item(p_item uuid, p_patch jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  m public.menu_item;
  v_cur_price numeric;
  v_cur_vat numeric;
  v_cur_unit text;
  v_cur_pw integer;
  v_unit text;
  v_pw integer;
  v_name text;
  v_category text;
  v_course public.course;
  v_recipe uuid;
  v_price numeric;
  v_vat numeric;
  v_position integer;
  v_available boolean;
  v_active boolean;
  v_before jsonb := '{}'::jsonb;
  v_after jsonb := '{}'::jsonb;
  v_row_changed boolean := false;
  v_price_changed boolean := false;
  v_con text;
begin
  perform app.require_menu_writer();
  perform app.require_feature('orders', 'update_menu_item');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.menu_keys_ok(p_patch,
    array['name', 'category', 'course', 'recipeKey', 'price', 'vatRate', 'position', 'available', 'active', 'priceUnit', 'portionWeightG'], null);

  select x.* into m from public.menu_item x
   where x.tenant_id = v_tenant and x.id = p_item
     for update;
  if not found then
    raise exception 'menu_item_not_found' using errcode = 'P0002';
  end if;
  select pr.price, pr.vat_rate, pr.price_unit, pr.portion_weight_g into v_cur_price, v_cur_vat, v_cur_unit, v_cur_pw
    from app.menu_item_sale_terms_at(v_tenant, array[m.id], clock_timestamp()) pr;

  v_name := case when p_patch ? 'name' then app.menu_text(p_patch -> 'name', 80, 'name_invalid') else m.name end;
  v_category := case when p_patch ? 'category' then app.menu_text(p_patch -> 'category', 40, 'category_invalid')
                     else m.category end;
  v_course := case when p_patch ? 'course' then app.menu_course(p_patch -> 'course') else m.course_default end;
  v_recipe := case when p_patch ? 'recipeKey' then app.menu_uuid_or_null(p_patch -> 'recipeKey') else m.recipe_key end;
  v_price := case when p_patch ? 'price' then app.menu_price(p_patch -> 'price') else v_cur_price end;
  v_vat := case when p_patch ? 'vatRate' then app.menu_vat(p_patch -> 'vatRate', 'vat_rate_invalid') else v_cur_vat end;
  v_unit := coalesce(v_cur_unit, 'portion');
  if p_patch ? 'priceUnit' then
    if jsonb_typeof(p_patch -> 'priceUnit') <> 'string' then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    v_unit := p_patch ->> 'priceUnit';
    if v_unit not in ('portion', 'etto') then
      raise exception 'price_unit_invalid' using errcode = 'P0001';
    end if;
  end if;
  v_pw := v_cur_pw;
  if p_patch ? 'portionWeightG' then
    v_pw := case when jsonb_typeof(p_patch -> 'portionWeightG') = 'null' then null
                 else app.menu_int(p_patch -> 'portionWeightG', 10, 3000, 'portion_weight_invalid') end;
  end if;
  -- P-3: switching to or from weight needs a new price in the same request, so the history says what each number meant.
  if v_unit is distinct from coalesce(v_cur_unit, 'portion') and not (p_patch ? 'price') then
    raise exception 'price_required' using errcode = 'P0001';
  end if;
  -- A running push price is in the unit of the menu price it was compared with. Switching the unit under it would make add_order_line read it in
  -- the other unit (a per-etto 12,00 on a 1 200 g line, or a per-portion price on a portion), so the switch waits until the push is stopped.
  -- The item row is locked above, as by push_menu_item, so a push cannot start between this check and the price row below.
  if v_unit is distinct from coalesce(v_cur_unit, 'portion') and m.push_until is not null and m.push_until > clock_timestamp() then
    raise exception 'push_active' using errcode = 'P0001';
  end if;
  -- P-2: a dish sold per etto needs the grams that make one portion of its recipe.
  if v_unit = 'etto' and v_pw is null then
    raise exception 'portion_weight_missing' using errcode = 'P0001';
  end if;
  v_position := case when p_patch ? 'position' then app.menu_int(p_patch -> 'position', 0, 9999, 'position_invalid')
                     else m.position end;
  v_available := case when p_patch ? 'available' then app.menu_bool(p_patch -> 'available') else m.is_available end;
  v_active := case when p_patch ? 'active' then app.menu_bool(p_patch -> 'active') else m.is_active end;

  -- A new mapping must be an active plate; an unchanged mapping is kept even when the recipe was deactivated later.
  if v_recipe is not null and v_recipe is distinct from m.recipe_key then
    perform app.menu_check_recipe(v_tenant, v_recipe);
  end if;
  -- Uniqueness among active items is re-checked when the item is (re)activated or the key or the name changes.
  if v_active and v_recipe is not null and (v_recipe is distinct from m.recipe_key or not m.is_active)
     and exists (select 1 from public.menu_item o
                  where o.tenant_id = v_tenant and o.is_active and o.recipe_key = v_recipe and o.id <> m.id) then
    raise exception 'recipe_already_on_menu' using errcode = 'P0001';
  end if;
  if v_active and (app.normalise_name(v_name) <> m.name_norm or not m.is_active)
     and exists (select 1 from public.menu_item o
                  where o.tenant_id = v_tenant and o.is_active and o.name_norm = app.normalise_name(v_name)
                    and o.id <> m.id) then
    raise exception 'menu_item_name_taken' using errcode = 'P0001';
  end if;

  if v_name is distinct from m.name then
    v_before := v_before || jsonb_build_object('name', m.name);
    v_after := v_after || jsonb_build_object('name', v_name);
  end if;
  if v_category is distinct from m.category then
    v_before := v_before || jsonb_build_object('category', m.category);
    v_after := v_after || jsonb_build_object('category', v_category);
  end if;
  if v_course is distinct from m.course_default then
    v_before := v_before || jsonb_build_object('course_default', m.course_default::text);
    v_after := v_after || jsonb_build_object('course_default', v_course::text);
  end if;
  if v_recipe is distinct from m.recipe_key then
    v_before := v_before || jsonb_build_object('recipe_key', m.recipe_key);
    v_after := v_after || jsonb_build_object('recipe_key', v_recipe);
  end if;
  if v_position is distinct from m.position then
    v_before := v_before || jsonb_build_object('position', m.position);
    v_after := v_after || jsonb_build_object('position', v_position);
  end if;
  if v_available is distinct from m.is_available then
    v_before := v_before || jsonb_build_object('is_available', m.is_available);
    v_after := v_after || jsonb_build_object('is_available', v_available);
  end if;
  if v_active is distinct from m.is_active then
    v_before := v_before || jsonb_build_object('is_active', m.is_active);
    v_after := v_after || jsonb_build_object('is_active', v_active);
  end if;
  v_row_changed := v_before <> '{}'::jsonb;
  if v_price is distinct from v_cur_price then
    v_price_changed := true;
    v_before := v_before || jsonb_build_object('price', trim_scale(v_cur_price));
    v_after := v_after || jsonb_build_object('price', trim_scale(v_price));
  end if;
  if v_vat is distinct from v_cur_vat then
    v_price_changed := true;
    v_before := v_before || jsonb_build_object('vat_rate', trim_scale(v_cur_vat));
    v_after := v_after || jsonb_build_object('vat_rate', trim_scale(v_vat));
  end if;
  if v_unit is distinct from coalesce(v_cur_unit, 'portion') then
    v_price_changed := true;
    v_before := v_before || jsonb_build_object('price_unit', coalesce(v_cur_unit, 'portion'));
    v_after := v_after || jsonb_build_object('price_unit', v_unit);
  end if;
  -- The reference weight is a term of the price row like the unit: changing it writes a new row from now (review fix, Q-W15).
  if v_pw is distinct from v_cur_pw then
    v_price_changed := true;
    v_before := v_before || jsonb_build_object('portion_weight_g', v_cur_pw);
    v_after := v_after || jsonb_build_object('portion_weight_g', v_pw);
  end if;

  if not v_row_changed and not v_price_changed then
    return jsonb_build_object('changed', false, 'item', (app.menu_items_json(v_tenant, array[m.id])) -> 0);
  end if;

  if v_row_changed then
    begin
      update public.menu_item
         set name = v_name, category = v_category, course_default = v_course, recipe_key = v_recipe,
             position = v_position, is_available = v_available, is_active = v_active,
             updated_at = now(), updated_by = v_user
       where tenant_id = v_tenant and id = m.id;
    exception when unique_violation then
      get stacked diagnostics v_con = constraint_name;
      if v_con = 'menu_item_recipe_uq' then
        raise exception 'recipe_already_on_menu' using errcode = 'P0001';
      elsif v_con = 'menu_item_name_uq' then
        raise exception 'menu_item_name_taken' using errcode = 'P0001';
      end if;
      raise;
    end;
  end if;
  if v_price_changed then
    -- Strictly after every earlier row of the item, the M8 pattern.
    insert into public.menu_item_price (tenant_id, menu_item_id, price, price_unit, portion_weight_g, vat_rate, valid_from, created_by)
      values (v_tenant, m.id, v_price, v_unit, v_pw, v_vat,
              greatest(clock_timestamp(),
                       coalesce((select max(p.valid_from) from public.menu_item_price p
                                  where p.tenant_id = v_tenant and p.menu_item_id = m.id), '-infinity'::timestamptz)
                       + interval '1 microsecond'),
              v_user);
  end if;

  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
    values (v_tenant, 'menu_item', m.id, 'menu_item.updated', v_before, v_after, v_user);
  return jsonb_build_object('changed', true, 'item', (app.menu_items_json(v_tenant, array[m.id])) -> 0);
end
$$;

-- update_order_line (orders), from 20261206220100_uscita_order_entry.sql.
create or replace function public.update_order_line(p_line uuid, p_patch jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_at timestamptz;
  v_qty numeric;
  v_weight integer;
  v_course public.course;
  v_segue boolean;
  v_uscita smallint;
  v_note text;
  v_shared boolean;
  v_session uuid;
  v_same boolean;
  v_keys uuid[];
  v_now timestamptz;
  s public.table_session;
  x public.order_line;
  i public.menu_item;
  a record;
  v_row public.order_line;
begin
  perform app.require_table_operator();
  perform app.require_feature('orders', 'update_order_line');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  if p_line is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  perform app.menu_keys_ok(p_patch, array['clientUpdatedAt', 'qty', 'course', 'uscita', 'segue', 'note', 'isShared', 'weightG'],
                           array['clientUpdatedAt']);
  if not (p_patch ?| array['qty', 'course', 'uscita', 'segue', 'note', 'isShared', 'weightG']) then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_at := app.parse_client_time(p_patch -> 'clientUpdatedAt');
  if p_patch ? 'qty' then
    v_qty := app.order_qty(p_patch -> 'qty');
  end if;
  if p_patch ? 'weightG' then
    v_weight := app.order_weight(p_patch -> 'weightG', v_tenant);
  end if;
  if p_patch ? 'course' then
    v_course := app.order_course(p_patch -> 'course');
  end if;
  if p_patch ? 'uscita' and p_patch ? 'segue' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  if p_patch ? 'uscita' then
    v_uscita := app.order_uscita(p_patch -> 'uscita');
  end if;
  if p_patch ? 'segue' then
    v_segue := app.menu_bool(p_patch -> 'segue');
  end if;
  if p_patch ? 'note' then
    v_note := app.order_note(p_patch -> 'note');
  end if;
  if p_patch ? 'isShared' then
    v_shared := app.menu_bool(p_patch -> 'isShared');
  end if;

  -- The line's session (it never changes), then the locks: session FOR SHARE, line FOR UPDATE.
  select l.table_session_id into v_session from public.order_line l where l.tenant_id = v_tenant and l.id = p_line;
  if not found then
    raise exception 'line_not_found' using errcode = 'P0002';
  end if;
  select z.* into s from public.table_session z where z.tenant_id = v_tenant and z.id = v_session for share;
  select l.* into x from public.order_line l where l.tenant_id = v_tenant and l.id = p_line for update;

  if x.voided_at is not null then
    return app.order_conflict('voided', x);
  end if;
  if x.fired_at is not null then
    return app.order_conflict('fired', x);
  end if;
  if s.closed_at is not null then
    return app.order_conflict('session_closed', x);
  end if;

  -- A weighted line is one plate: its size is the weight, never the qty; a portion line has no weight.
  if x.weight_g is not null then
    if p_patch ? 'qty' then
      raise exception 'qty_invalid' using errcode = 'P0001';
    end if;
  elsif p_patch ? 'weightG' then
    raise exception 'weight_not_allowed' using errcode = 'P0001';
  end if;

  -- Legacy segue maps to an uscita: true -> 2, false -> the default of the line's course after the patch. segue then mirrors uscita.
  if p_patch ? 'segue' then
    v_uscita := case when v_segue then 2 else app.uscita_default(coalesce(v_course, x.course)) end;
  end if;
  if v_uscita is not null then
    v_segue := v_uscita >= 2;
  end if;

  v_same := (not (p_patch ? 'qty') or v_qty = x.qty)
        and (not (p_patch ? 'weightG') or v_weight = x.weight_g)
        and (not (p_patch ? 'course') or v_course = x.course)
        and (v_uscita is null or (v_uscita is not distinct from x.uscita and v_segue = x.segue))
        and (not (p_patch ? 'note') or v_note is not distinct from x.note)
        and (not (p_patch ? 'isShared') or v_shared = x.is_shared);
  if v_at < x.client_updated_at then
    return app.order_conflict('stale', x);
  end if;
  if v_at = x.client_updated_at then
    if v_same and x.updated_by = v_user then
      return jsonb_build_object('changed', false, 'line', app.order_line_json(x));
    end if;
    return app.order_conflict('stale', x);
  end if;

  -- A quantity or weight increase is checked like an add: shared locks on the live batches, then the availability.
  if (p_patch ? 'qty' and v_qty > x.qty) or (p_patch ? 'weightG' and v_weight > x.weight_g) then
    select m.* into i from public.menu_item m where m.tenant_id = v_tenant and m.id = x.menu_item_id;
    if i.recipe_key is not null then
      select array_agg(distinct n.batch_key) into v_keys from app.plate_batch_needs(v_tenant, array[i.recipe_key]) n;
      if v_keys is not null then
        perform app.lock_live_batches(v_tenant, v_keys);
      end if;
    end if;
    v_now := clock_timestamp();
    select v.* into a from app.menu_item_availability(v_tenant, array[i.id], v_now) v;
    if not a.available then
      raise exception 'item_unavailable' using errcode = 'P0001',
        detail = jsonb_build_object('menuItemId', i.id, 'reason', a.reason,
                                    'portionsLeft', trim_scale(a.portions_left))::text;
    end if;
  end if;

  if p_patch ? 'weightG' then
    -- The weight and the line price are written together (the price trigger checks the pair). Edits without a weight never name
    -- these columns, so they never re-run the price check (L-4).
    update public.order_line
       set weight_g = v_weight,
           unit_price = app.weight_line_price(x.price_per_100g, v_weight),
           course = case when p_patch ? 'course' then v_course else course end,
           uscita = case when v_uscita is not null then v_uscita else uscita end,
           segue = case when v_uscita is not null then v_segue else segue end,
           note = case when p_patch ? 'note' then v_note else note end,
           is_shared = case when p_patch ? 'isShared' then v_shared else is_shared end,
           client_updated_at = v_at,
           updated_at = clock_timestamp(),
           updated_by = v_user
     where tenant_id = v_tenant and id = x.id
     returning * into v_row;
  else
    update public.order_line
       set qty = case when p_patch ? 'qty' then v_qty else qty end,
           course = case when p_patch ? 'course' then v_course else course end,
           uscita = case when v_uscita is not null then v_uscita else uscita end,
           segue = case when v_uscita is not null then v_segue else segue end,
           note = case when p_patch ? 'note' then v_note else note end,
           is_shared = case when p_patch ? 'isShared' then v_shared else is_shared end,
           client_updated_at = v_at,
           updated_at = clock_timestamp(),
           updated_by = v_user
     where tenant_id = v_tenant and id = x.id
     returning * into v_row;
  end if;
  return jsonb_build_object('changed', not v_same, 'line', app.order_line_json(v_row));
end
$$;

-- update_table_session (orders), from 20261031100500_table_sessions.sql.
create or replace function public.update_table_session(p_session uuid, p_patch jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  s public.table_session;
  v_covers integer;
  v_bill boolean;
  v_total numeric;
begin
  perform app.require_table_operator();
  perform app.require_feature('orders', 'update_table_session');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.menu_keys_ok(p_patch, array['covers', 'billRequested'], null);
  if p_patch ? 'covers' then
    v_covers := app.menu_int(p_patch -> 'covers', 1, 99, 'covers_invalid');
  end if;
  if p_patch ? 'billRequested' then
    v_bill := app.menu_bool(p_patch -> 'billRequested');
  end if;

  select x.* into s from public.table_session x
   where x.tenant_id = v_tenant and x.id = p_session
     for update;
  if not found then
    raise exception 'session_not_found' using errcode = 'P0002';
  end if;
  if s.closed_at is not null then
    raise exception 'session_closed' using errcode = 'P0001';
  end if;

  if v_covers is not null and v_covers <> s.covers then
    update public.table_session set covers = v_covers, updated_at = now(), updated_by = v_user
     where tenant_id = v_tenant and id = s.id
     returning coperto_total into v_total;
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
      values (v_tenant, 'table_session', s.id, 'table_session.covers_changed',
        jsonb_build_object('covers', s.covers, 'coperto_total', trim_scale(s.coperto_total)),
        jsonb_build_object('covers', v_covers, 'coperto_total', trim_scale(v_total)), v_user);
  end if;
  if v_bill is not null and v_bill <> (s.bill_requested_at is not null) then
    -- No audit row: the columns record who and when.
    if v_bill then
      update public.table_session
         set bill_requested_at = clock_timestamp(), bill_requested_by = v_user, updated_at = now(), updated_by = v_user
       where tenant_id = v_tenant and id = s.id;
    else
      update public.table_session
         set bill_requested_at = null, bill_requested_by = null, updated_at = now(), updated_by = v_user
       where tenant_id = v_tenant and id = s.id;
    end if;
  end if;
  return jsonb_build_object('session', app.table_session_json(v_tenant, s.id, true));
end
$$;

-- void_line (orders), from 20261206220300_uscita_void.sql.
create or replace function public.void_line(p_line uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_reason text;
  v_at timestamptz;
  v_session uuid;
  v_now timestamptz;
  v_date date;
  v_tz text;
  v_waste text;
  v_batches uuid[];
  v_ings uuid[];
  v_held boolean;
  v_discard_reason text;
  s public.table_session;
  x public.order_line;
  v_row public.order_line;
  m record;
begin
  perform app.require_table_operator();
  perform app.require_feature('orders', 'void_line');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  if p_line is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  perform app.menu_keys_ok(p_body, array['reason', 'clientUpdatedAt'], array['reason', 'clientUpdatedAt']);
  if jsonb_typeof(p_body -> 'reason') <> 'string' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_reason := p_body ->> 'reason';
  if v_reason <> all (app.order_void_reason_codes()) then
    raise exception 'void_reason_invalid' using errcode = 'P0001';
  end if;
  v_at := app.parse_client_time(p_body -> 'clientUpdatedAt');
  v_waste := app.void_waste_reason(v_reason);

  -- The line's session (it never changes), then the locks: session FOR SHARE, line FOR UPDATE.
  select l.table_session_id into v_session from public.order_line l where l.tenant_id = v_tenant and l.id = p_line;
  if not found then
    raise exception 'line_not_found' using errcode = 'P0002';
  end if;
  select z.* into s from public.table_session z where z.tenant_id = v_tenant and z.id = v_session for share;
  select l.* into x from public.order_line l where l.tenant_id = v_tenant and l.id = p_line for update;

  if x.voided_at is not null then
    if x.void_reason = v_reason and x.voided_by = v_user and (x.fired_at is not null or x.client_updated_at = v_at) then
      return jsonb_build_object('changed', false, 'line', app.order_line_json(x));
    end if;
    return app.order_conflict('voided', x);
  end if;
  if s.closed_at is not null then
    return app.order_conflict('session_closed', x);
  end if;

  if x.fired_at is null then
    -- A draft: last write wins, no movement.
    if v_at < x.client_updated_at or (v_at = x.client_updated_at and x.updated_by <> v_user) then
      return app.order_conflict('stale', x);
    end if;
    update public.order_line
       set voided_at = clock_timestamp(),
           voided_by = v_user,
           void_reason = v_reason,
           client_updated_at = v_at,
           updated_at = clock_timestamp(),
           updated_by = v_user
     where tenant_id = v_tenant and id = x.id
     returning * into v_row;
    return jsonb_build_object('changed', true, 'line', app.order_line_json(v_row));
  end if;

  -- Comanda per uscita: is the sent line held (its uscita not called)? Read in a new statement, after the line lock: a call that committed
  -- while we waited counts (a call locks the same lines first, so a call and this void serialise).
  v_held := app.line_held(v_tenant, x);
  if v_held and v_reason <> 'not_prepared' then
    return app.order_conflict('held', x);
  end if;
  if not v_held and v_reason = 'not_prepared' then
    return app.order_conflict('uscita_called', x);
  end if;

  -- A fired line: reversal + waste for each movement it wrote and has not yet reversed (a held line voided not_prepared: the reversal
  -- only, so the stock comes back). Stock locks, then batch rows.
  select coalesce(array_agg(distinct b.batch_id), '{}') into v_batches
    from public.batch_movement b
   where b.tenant_id = v_tenant and b.type = 'consume' and b.ref_type = 'order_line' and b.ref_id = x.id
     and b.reverses_id is null;
  select coalesce(array_agg(distinct t.ingredient_id), '{}') into v_ings
    from public.stock_movement t
   where t.tenant_id = v_tenant and t.type = 'consumption' and t.ref_type = 'order_line' and t.ref_id = x.id
     and t.reverses_id is null;
  perform app.lock_ingredient_stock(v_tenant, v_ings);
  if cardinality(v_batches) > 0 then
    perform app.lock_batch_rows(v_tenant, v_batches);
  end if;

  v_now := clock_timestamp();
  select t.timezone into v_tz from public.tenant t where t.id = v_tenant;
  v_date := app.venue_date(v_now, v_tz);

  for m in
    select b.id, b.batch_id, b.portions
      from public.batch_movement b
     where b.tenant_id = v_tenant and b.type = 'consume' and b.ref_type = 'order_line' and b.ref_id = x.id
       and b.reverses_id is null
       and not exists (select 1 from public.batch_movement r where r.tenant_id = b.tenant_id and r.reverses_id = b.id)
     order by b.created_at, b.id
  loop
    insert into public.batch_movement (tenant_id, batch_id, type, portions, ref_type, ref_id, reverses_id, effective_on, created_by)
      values (v_tenant, m.batch_id, 'consume', -m.portions, 'order_void', x.id, m.id, v_date, v_user);
    if not v_held then
      insert into public.batch_movement (tenant_id, batch_id, type, portions, reason_code, ref_type, ref_id, effective_on, created_by)
        values (v_tenant, m.batch_id, 'waste', m.portions, v_waste, 'order_void', x.id, v_date, v_user);
    elsif (select b.state from public.batch b where b.tenant_id = v_tenant and b.id = m.batch_id) = 'discarded' then
      -- A batch the chef threw away since the send: the portion went with the discard, so it stays waste, for the discard's own reason
      -- (a plain reversal would re-open a batch whose portions no longer exist).
      select w.reason_code into v_discard_reason
        from public.batch_movement w
       where w.tenant_id = v_tenant and w.batch_id = m.batch_id and w.type = 'waste' and w.ref_type = 'batch_discard'
       order by w.created_at desc, w.id desc
       limit 1;
      insert into public.batch_movement (tenant_id, batch_id, type, portions, reason_code, ref_type, ref_id, effective_on, created_by)
        values (v_tenant, m.batch_id, 'waste', m.portions, v_discard_reason, 'order_void', x.id, v_date, v_user);
    end if;
  end loop;

  for m in
    select t.id, t.ingredient_id, t.raw_lot_id, t.location_id, t.qty, t.unit_cost
      from public.stock_movement t
     where t.tenant_id = v_tenant and t.type = 'consumption' and t.ref_type = 'order_line' and t.ref_id = x.id
       and t.reverses_id is null
       and not exists (select 1 from public.stock_movement r where r.tenant_id = t.tenant_id and r.reverses_id = t.id)
     order by t.created_at, t.id
  loop
    insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, ref_type, ref_id,
        reverses_id, effective_on, created_by)
      values (v_tenant, m.ingredient_id, m.raw_lot_id, m.location_id, 'consumption', -m.qty, m.unit_cost, 'order_void', x.id,
              m.id, v_date, v_user);
    if not v_held then
      insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, reason_code,
          ref_type, ref_id, effective_on, created_by)
        values (v_tenant, m.ingredient_id, m.raw_lot_id, m.location_id, 'waste', m.qty, m.unit_cost, v_waste, 'order_void', x.id,
                v_date, v_user);
    end if;
  end loop;

  -- The net effect is 0 (a not_prepared void: the portions come back, and a finished batch re-opens), so settling keeps the state rule
  -- (finished at or below zero) true; a discarded batch stays discarded.
  for m in select unnest(v_batches) as batch_id loop
    perform app.batch_settle_state(v_tenant, m.batch_id, 'consume');
  end loop;

  update public.order_line
     set voided_at = v_now,
         voided_by = v_user,
         void_reason = v_reason,
         updated_at = v_now,
         updated_by = v_user
   where tenant_id = v_tenant and id = x.id
   returning * into v_row;
  return jsonb_build_object('changed', true, 'line', app.order_line_json(v_row));
end
$$;
