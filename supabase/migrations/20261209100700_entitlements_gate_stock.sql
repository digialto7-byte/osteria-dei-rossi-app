-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1, §3 point 1, ADR-039): stock.
-- Re-creates the count, opening, transfer, waste and reversal procedures with ONE added line each,
-- `perform app.require_feature('<key>', '<procedure>');` right after the existing role check. Every body is copied unchanged from the newest
-- migration that defines it (named in the comment above each); grants are kept by create or replace.

-- count_cancel (stock), from 20261027100200_count_procedures.sql.
create or replace function public.count_cancel(p_session uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  s public.count_session;
  v_at timestamptz := now();
begin
  perform app.require_stock_writer();
  perform app.require_feature('stock', 'count_cancel');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  select x.* into s from public.count_session x
   where x.tenant_id = v_tenant and x.id = p_session
     for update;
  if not found then
    raise exception 'count_not_found' using errcode = 'P0002';
  end if;
  if s.status = 'closed' then
    raise exception 'count_closed' using errcode = 'P0001';
  elsif s.status = 'cancelled' then
    raise exception 'count_cancelled' using errcode = 'P0001';
  end if;

  update public.count_session
     set status = 'cancelled', cancelled_at = v_at, cancelled_by = v_user
   where tenant_id = v_tenant and id = s.id;

  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'count_session', s.id, 'count_session.cancelled',
            jsonb_build_object('type', s.type), v_user);

  return jsonb_build_object('sessionId', s.id, 'status', 'cancelled', 'cancelledAt', v_at);
end
$$;

-- count_close (stock), from 20261027100200_count_procedures.sql.
create or replace function public.count_close(p_session uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  s public.count_session;
  v_ids uuid[];
  v_total integer;
  v_counted integer;
  v_with_diff integer := 0;
  v_diffs jsonb := '[]'::jsonb;
  v_at timestamptz := now();
  v_diff numeric;
  v_cost numeric;
  l record;
begin
  perform app.require_stock_writer();
  perform app.require_feature('stock', 'count_close');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  select x.* into s from public.count_session x
   where x.tenant_id = v_tenant and x.id = p_session
     for update;
  if not found then
    raise exception 'count_not_found' using errcode = 'P0002';
  end if;
  if s.status = 'closed' then
    raise exception 'count_closed' using errcode = 'P0001';
  elsif s.status = 'cancelled' then
    raise exception 'count_cancelled' using errcode = 'P0001';
  end if;

  select count(*), count(*) filter (where c.counted_qty is not null),
         array_agg(c.ingredient_id) filter (where c.counted_qty is not null)
    into v_total, v_counted, v_ids
    from public.count_line c
   where c.tenant_id = v_tenant and c.session_id = s.id;
  if v_counted = 0 then
    raise exception 'count_empty' using errcode = 'P0001';
  end if;

  perform app.lock_ingredient_stock(v_tenant, v_ids);

  -- The cost basis is read once, without the cost lock (a basis read, as M12's outflows).
  for l in
    select c.ingredient_id, c.counted_qty, c.expected_qty, k.unit_cost
      from public.count_line c
      left join app.ingredient_unit_costs(v_tenant, v_ids, null) k on k.ingredient_id = c.ingredient_id
     where c.tenant_id = v_tenant and c.session_id = s.id and c.counted_qty is not null
     order by c.position
  loop
    v_diff := l.counted_qty - l.expected_qty;
    if v_diff <> 0 then
      v_cost := l.unit_cost;
      perform count(*) from app.post_count_adjustment(v_tenant, v_user, l.ingredient_id, s.location_id, v_diff, s.id,
                                                      v_at, v_cost);
      v_with_diff := v_with_diff + 1;
      v_diffs := v_diffs || jsonb_build_object('ingredientId', l.ingredient_id, 'differenceQty', v_diff);
    end if;
  end loop;

  update public.count_session
     set status = 'closed', closed_at = v_at, closed_by = v_user
   where tenant_id = v_tenant and id = s.id;

  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'count_session', s.id, 'count_session.closed',
            jsonb_build_object('type', s.type, 'lines_counted', v_counted, 'lines_skipped', v_total - v_counted,
                               'lines_with_difference', v_with_diff), v_user);

  return jsonb_build_object('sessionId', s.id, 'closedAt', v_at, 'linesCounted', v_counted,
                            'linesSkipped', v_total - v_counted, 'linesWithDifference', v_with_diff,
                            'lines', v_diffs);
end
$$;

-- count_record_lines (stock), from 20261027101200_count_procedures_fixes.sql.
create or replace function public.count_record_lines(p_session uuid, p_lines jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  s public.count_session;
  e jsonb;
  v_ids uuid[] := '{}';
  v_id uuid;
  v_qty numeric;
  v_counted numeric;
  v_expected numeric;
  v_out jsonb := '[]'::jsonb;
  l public.count_line;
begin
  perform app.require_stock_writer();
  perform app.require_feature('stock', 'count_record_lines');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  if p_lines is null or jsonb_typeof(p_lines) <> 'array'
     or jsonb_array_length(p_lines) not between 1 and 200 then
    raise exception 'invalid_request' using errcode = '22023';
  end if;

  select x.* into s from public.count_session x
   where x.tenant_id = v_tenant and x.id = p_session
     for share;
  if not found then
    raise exception 'count_not_found' using errcode = 'P0002';
  end if;
  if s.status = 'closed' then
    raise exception 'count_closed' using errcode = 'P0001';
  elsif s.status = 'cancelled' then
    raise exception 'count_cancelled' using errcode = 'P0001';
  end if;

  for e in select x from jsonb_array_elements(p_lines) x loop
    begin
      -- jsonb_typeof of a missing key is NULL, which would pass every comparison: a missing key is invalid
      if coalesce(jsonb_typeof(e) <> 'object', true)
         or coalesce(jsonb_typeof(e->'ingredient_id') <> 'string', true)
         or coalesce(jsonb_typeof(e->'qty') not in ('number', 'null'), true)
         or coalesce(jsonb_typeof(e->'unit') not in ('string', 'null'), true) then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
      v_id := (e->>'ingredient_id')::uuid;
    exception when invalid_text_representation then
      raise exception 'invalid_request' using errcode = '22023';
    end;
    if v_id = any (v_ids) then
      raise exception 'duplicate_line' using errcode = 'P0001';
    end if;
    v_ids := v_ids || v_id;
    perform 1 from public.count_line c
     where c.tenant_id = v_tenant and c.session_id = s.id and c.ingredient_id = v_id;
    if not found then
      raise exception 'count_line_not_found' using errcode = 'P0002';
    end if;
  end loop;

  perform app.lock_ingredient_stock(v_tenant, v_ids);

  for e in select x from jsonb_array_elements(p_lines) x loop
    v_id := (e->>'ingredient_id')::uuid;
    if jsonb_typeof(e->'qty') = 'null' then
      update public.count_line c
         set expected_qty = null, counted_qty = null, entered_at = null, entered_by = null
       where c.tenant_id = v_tenant and c.session_id = s.id and c.ingredient_id = v_id
       returning * into l;
    else
      v_qty := (e->>'qty')::numeric;
      v_counted := app.count_qty_base(v_tenant, v_id, v_qty, e->>'unit');
      v_expected := app.location_on_hand(v_tenant, v_id, s.location_id);
      update public.count_line c
         set expected_qty = v_expected, counted_qty = v_counted, entered_at = now(), entered_by = v_user
       where c.tenant_id = v_tenant and c.session_id = s.id and c.ingredient_id = v_id
       returning * into l;
    end if;
    v_out := v_out || jsonb_build_object(
      'ingredientId', l.ingredient_id, 'expectedQty', l.expected_qty, 'countedQty', l.counted_qty,
      'differenceQty', l.counted_qty - l.expected_qty, 'enteredAt', l.entered_at);
  end loop;

  return jsonb_build_object('lines', v_out);
end
$$;

-- count_start (stock), from 20261027101200_count_procedures_fixes.sql.
create or replace function public.count_start(p_type text, p_location uuid default null) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_loc uuid;
  v_session uuid;
  s public.count_session;
begin
  perform app.require_stock_writer();
  perform app.require_feature('stock', 'count_start');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  if p_type is null or p_type not in ('daily', 'monthly') then
    raise exception 'type_invalid' using errcode = 'P0001';
  end if;
  v_loc := app.resolve_location(v_tenant, p_location);

  select x.* into s from public.count_session x
   where x.tenant_id = v_tenant and x.location_id = v_loc and x.status = 'open';
  if found then
    if s.type <> p_type then
      raise exception 'count_open_exists' using errcode = 'P0001';
    end if;
    return app.count_session_json(v_tenant, s.id, true) || jsonb_build_object('resumed', true);
  end if;

  if p_type = 'daily' then
    perform 1 from public.ingredient i
     where i.tenant_id = v_tenant and i.is_active and i.is_stock and i.is_critical;
    if not found then
      raise exception 'no_critical_ingredients' using errcode = 'P0001';
    end if;
  end if;

  begin
    insert into public.count_session (tenant_id, location_id, type, started_by)
      values (v_tenant, v_loc, p_type, v_user)
      returning id into v_session;
  exception when unique_violation then
    -- A concurrent start won the open slot: resume it if it has our type.
    select x.* into s from public.count_session x
     where x.tenant_id = v_tenant and x.location_id = v_loc and x.status = 'open';
    if not found or s.type <> p_type then
      raise exception 'count_open_exists' using errcode = 'P0001';
    end if;
    return app.count_session_json(v_tenant, s.id, true) || jsonb_build_object('resumed', true);
  end;

  insert into public.count_line (tenant_id, session_id, ingredient_id, position, created_by)
    select v_tenant, v_session, g.id, (row_number() over (order by g.name collate "C", g.id))::integer, v_user
      from public.ingredient g
     where g.tenant_id = v_tenant
       and ((p_type = 'daily' and g.is_active and g.is_stock and g.is_critical)
            or (p_type = 'monthly'
                and g.is_stock
                and (g.is_active or app.location_on_hand(v_tenant, g.id, v_loc) <> 0)));

  return app.count_session_json(v_tenant, v_session, true) || jsonb_build_object('resumed', false);
end
$$;

-- opening_draft_clear (stock), from 20261206210300_stock_opening_draft.sql.
create or replace function public.opening_draft_clear(p_location uuid) returns jsonb
  language plpgsql security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_n int;
begin
  perform app.require_opening_writer();
  perform app.require_feature('stock', 'opening_draft_clear');
  v_tenant := app.tenant_id();
  if p_location is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  if not exists (select 1 from public.location l where l.tenant_id = v_tenant and l.id = p_location) then
    raise exception 'location_not_found' using errcode = 'P0001';
  end if;
  delete from public.opening_draft_line d where d.tenant_id = v_tenant and d.location_id = p_location;
  get diagnostics v_n = row_count;
  return jsonb_build_object('removed', v_n);
end
$$;

-- opening_draft_put (stock), from 20261206210300_stock_opening_draft.sql.
create or replace function public.opening_draft_put(p_lines jsonb) returns jsonb
  language plpgsql security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_rows jsonb;
  v_loc uuid;
  v_dup uuid;
  v_out jsonb;
begin
  perform app.require_opening_writer();
  perform app.require_feature('stock', 'opening_draft_put');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and app.opening_max_lines() then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  -- The checked lines, typed once: {pos, id, location_id, ingredient_id, qty, unit_cost}, read back below with jsonb_to_recordset.
  select jsonb_agg(jsonb_build_object('pos', e.pos, 'id', v.id, 'location_id', v.location_id, 'ingredient_id', v.ingredient_id, 'qty', v.qty, 'unit_cost', v.unit_cost) order by e.pos)
    into v_rows
    from jsonb_array_elements(p_lines) with ordinality e(line, pos)
    cross join lateral app.opening_line_values(e.line, true) v;

  -- A repeated id in the call, or an id that belongs to another tenant's draft.
  if (select count(distinct p.id) <> count(*) from jsonb_to_recordset(v_rows) p(id uuid))
     or exists (select 1 from public.opening_draft_line d join jsonb_to_recordset(v_rows) p(id uuid) on p.id = d.id where d.tenant_id <> v_tenant) then
    raise exception 'invalid_request' using errcode = '22023';
  end if;

  -- Locations, in id order: an active one of the tenant; its advisory lock (no two writers push it past the bound); then the cut-off.
  for v_loc in select distinct p.location_id from jsonb_to_recordset(v_rows) p(location_id uuid) order by p.location_id loop
    perform app.resolve_location(v_tenant, v_loc);
    perform pg_advisory_xact_lock(hashtext('opening_draft'), hashtext(v_tenant::text || v_loc::text));
    perform app.opening_check_bookable(v_tenant, v_loc);
  end loop;

  -- Ingredients: the tenant's, and stock ingredients.
  if exists (select 1 from jsonb_to_recordset(v_rows) p(ingredient_id uuid)
              where not exists (select 1 from public.ingredient i where i.tenant_id = v_tenant and i.id = p.ingredient_id)) then
    raise exception 'ingredient_not_found' using errcode = 'P0002';
  end if;
  if exists (select 1 from jsonb_to_recordset(v_rows) p(ingredient_id uuid)
               join public.ingredient i on i.tenant_id = v_tenant and i.id = p.ingredient_id
              where not i.is_stock) then
    raise exception 'ingredient_not_stock' using errcode = 'P0001';
  end if;

  -- One line per ingredient and location: within the call, and against the draft's other lines (those this call does not rewrite).
  select p.ingredient_id into v_dup
    from jsonb_to_recordset(v_rows) p(pos int, id uuid, location_id uuid, ingredient_id uuid)
   where exists (select 1 from jsonb_to_recordset(v_rows) q(id uuid, location_id uuid, ingredient_id uuid)
                  where q.location_id = p.location_id and q.ingredient_id = p.ingredient_id and q.id <> p.id)
      or exists (select 1 from public.opening_draft_line d
                  where d.tenant_id = v_tenant and d.location_id = p.location_id and d.ingredient_id = p.ingredient_id and d.id <> p.id
                    and not exists (select 1 from jsonb_to_recordset(v_rows) q(id uuid) where q.id = d.id))
   order by p.pos
   limit 1;
  if v_dup is not null then
    raise exception 'opening_line_duplicate' using errcode = 'P0001', detail = v_dup::text;
  end if;

  begin
    insert into public.opening_draft_line (id, tenant_id, location_id, ingredient_id, qty, unit_cost, created_by, updated_by)
      select p.id, v_tenant, p.location_id, p.ingredient_id, p.qty, p.unit_cost, v_user, v_user
        from jsonb_to_recordset(v_rows) p(pos int, id uuid, location_id uuid, ingredient_id uuid, qty numeric, unit_cost numeric)
       order by p.pos
    on conflict (id) do update
      set location_id = excluded.location_id, ingredient_id = excluded.ingredient_id, qty = excluded.qty, unit_cost = excluded.unit_cost,
          updated_at = now(), updated_by = excluded.updated_by
      where public.opening_draft_line.tenant_id = v_tenant;
  exception when unique_violation then
    -- two lines of the call swapping ingredients, or a concurrent writer at the same location: the answer of the check above
    raise exception 'opening_line_duplicate' using errcode = 'P0001';
  end;

  if exists (select 1 from public.opening_draft_line d
              where d.tenant_id = v_tenant and d.location_id in (select p.location_id from jsonb_to_recordset(v_rows) p(location_id uuid))
              group by d.location_id
             having count(*) > app.opening_max_lines()) then
    raise exception 'opening_draft_full' using errcode = 'P0001';
  end if;

  select jsonb_agg(app.opening_draft_line_json(v_tenant, p.id) order by p.pos) into v_out
    from jsonb_to_recordset(v_rows) p(pos int, id uuid);
  return jsonb_build_object('lines', v_out);
end
$$;

-- opening_draft_remove (stock), from 20261206210300_stock_opening_draft.sql.
create or replace function public.opening_draft_remove(p_ids uuid[]) returns jsonb
  language plpgsql security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_n int;
begin
  perform app.require_opening_writer();
  perform app.require_feature('stock', 'opening_draft_remove');
  v_tenant := app.tenant_id();
  if p_ids is null or cardinality(p_ids) not between 1 and app.opening_max_lines() or array_position(p_ids, null) is not null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  delete from public.opening_draft_line d where d.tenant_id = v_tenant and d.id = any (p_ids);
  get diagnostics v_n = row_count;
  return jsonb_build_object('removed', v_n);
end
$$;

-- post_opening_stock (stock), from 20261206210400_post_opening_stock.sql.
create or replace function public.post_opening_stock(p_location uuid, p_effective_on date, p_request_id uuid, p_lines jsonb) returns jsonb
  language plpgsql security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_rows jsonb;
  v_dup uuid;
  v_loc uuid;
  v_prev public.stock_opening;
  v_opening uuid;
  v_n integer;
  v_total numeric;
begin
  perform app.require_opening_writer();
  perform app.require_feature('stock', 'post_opening_stock');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  -- 2. Shape.
  if p_location is null or p_effective_on is null or p_request_id is null or p_lines is null
     or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and app.opening_max_lines() then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  select jsonb_agg(jsonb_build_object('pos', e.pos, 'id', v.id, 'ingredient_id', v.ingredient_id, 'qty', v.qty, 'unit_cost', v.unit_cost) order by e.pos)
    into v_rows
    from jsonb_array_elements(p_lines) with ordinality e(line, pos)
    cross join lateral app.opening_line_values(e.line, false) v;
  v_n := jsonb_array_length(v_rows);
  if (select count(distinct p.id) from jsonb_to_recordset(v_rows) p(id uuid)) <> v_n then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  select p.ingredient_id into v_dup
    from jsonb_to_recordset(v_rows) p(pos int, ingredient_id uuid)
   group by p.ingredient_id
  having count(*) > 1
   order by min(p.pos)
   limit 1;
  if v_dup is not null then
    raise exception 'opening_line_duplicate' using errcode = 'P0001', detail = v_dup::text;
  end if;

  -- 3. Replay.
  perform pg_advisory_xact_lock(hashtext('opening_request'), hashtext(v_tenant::text || p_request_id::text));
  select * into v_prev from public.stock_opening o where o.tenant_id = v_tenant and o.request_id = p_request_id;
  if found then
    if v_prev.location_id <> p_location then
      raise exception 'opening_request_reused' using errcode = 'P0001';
    end if;
    return jsonb_build_object(
      'openingId', v_prev.id, 'locationId', v_prev.location_id, 'effectiveOn', v_prev.effective_on, 'lineCount', v_prev.line_count,
      'totalValueEur', (select coalesce(sum(round(m.qty * m.unit_cost, 2)), 0.00) from public.stock_movement m
                         where m.tenant_id = v_tenant and m.ref_type = 'opening' and m.ref_id = v_prev.id),
      'changed', false);
  end if;

  -- 4. The location.
  v_loc := app.resolve_location(v_tenant, p_location);

  -- 5. Lock the location's draft, then read it again: it must equal the lines exactly.
  perform 1 from public.opening_draft_line d where d.tenant_id = v_tenant and d.location_id = v_loc order by d.id for update;
  if (select count(*) from public.opening_draft_line d where d.tenant_id = v_tenant and d.location_id = v_loc) <> v_n
     or exists (select 1 from jsonb_to_recordset(v_rows) p(id uuid, ingredient_id uuid, qty numeric, unit_cost numeric)
                 where not exists (select 1 from public.opening_draft_line d
                                    where d.tenant_id = v_tenant and d.location_id = v_loc and d.id = p.id
                                      and d.ingredient_id = p.ingredient_id and d.qty = p.qty and d.unit_cost = p.unit_cost)) then
    raise exception 'opening_draft_changed' using errcode = 'P0001';
  end if;

  -- 6. The ingredients (the draft's foreign key keeps them in the tenant; a stock flag may have changed since the draft was written).
  if exists (select 1 from jsonb_to_recordset(v_rows) p(ingredient_id uuid)
              where not exists (select 1 from public.ingredient i where i.tenant_id = v_tenant and i.id = p.ingredient_id)) then
    raise exception 'ingredient_not_found' using errcode = 'P0002';
  end if;
  if exists (select 1 from jsonb_to_recordset(v_rows) p(ingredient_id uuid)
               join public.ingredient i on i.tenant_id = v_tenant and i.id = p.ingredient_id
              where not i.is_stock) then
    raise exception 'ingredient_not_stock' using errcode = 'P0001';
  end if;

  -- 7. The stock locks, in id order.
  perform app.lock_ingredient_stock(v_tenant, (select array_agg(p.ingredient_id) from jsonb_to_recordset(v_rows) p(ingredient_id uuid)));

  -- 8. After the locks: the cut-off, then the date.
  perform app.opening_check_bookable(v_tenant, v_loc);
  perform app.opening_check_date(v_tenant, v_loc, p_effective_on);

  -- 9-12. The operation, its movements, the draft, the audit row.
  insert into public.stock_opening (tenant_id, location_id, effective_on, request_id, line_count, created_by)
    values (v_tenant, v_loc, p_effective_on, p_request_id, v_n, v_user)
    returning id into v_opening;
  insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, reason_code, ref_type, ref_id, effective_on, created_by)
    select v_tenant, p.ingredient_id, null, v_loc, 'opening'::public.stock_movement_type, p.qty, p.unit_cost, null, 'opening', v_opening, p_effective_on, v_user
      from jsonb_to_recordset(v_rows) p(pos int, ingredient_id uuid, qty numeric, unit_cost numeric)
     order by p.pos;
  delete from public.opening_draft_line d
   where d.tenant_id = v_tenant and d.location_id = v_loc and d.id in (select p.id from jsonb_to_recordset(v_rows) p(id uuid));
  select coalesce(sum(round(p.qty * p.unit_cost, 2)), 0.00) into v_total from jsonb_to_recordset(v_rows) p(qty numeric, unit_cost numeric);
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'stock_opening', v_opening, 'stock.opening_posted', jsonb_build_object('lines', v_n, 'total_value_eur', v_total), v_user);

  return jsonb_build_object('openingId', v_opening, 'locationId', v_loc, 'effectiveOn', p_effective_on, 'lineCount', v_n,
                            'totalValueEur', v_total, 'changed', true);
end
$$;

-- post_transfer (stock), from 20261026100700_transfer_location_total.sql.
create or replace function public.post_transfer(
  p_ingredient uuid, p_qty numeric, p_unit text, p_from uuid, p_to uuid, p_lot uuid default null
) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_qty numeric;
  v_from uuid;
  v_to uuid;
  v_op uuid := gen_random_uuid();
  v_tz text;
  v_date date;
  v_total numeric;
  v_remaining numeric;
  v_slice numeric;
  v_id uuid;
  v_moves jsonb := '[]'::jsonb;
  b record;
begin
  perform app.require_stock_writer();
  perform app.require_feature('stock', 'post_transfer');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  v_qty := app.stock_qty_base(v_tenant, p_ingredient, p_qty, p_unit);
  v_from := app.resolve_location(v_tenant, p_from);
  v_to := app.resolve_location(v_tenant, p_to);
  if v_from = v_to then
    raise exception 'same_location' using errcode = 'P0001';
  end if;

  perform app.lock_ingredient_stock(v_tenant, array[p_ingredient]);

  if p_lot is not null then
    perform 1 from public.raw_lot l
     where l.tenant_id = v_tenant and l.id = p_lot and l.ingredient_id = p_ingredient;
    if not found then
      raise exception 'lot_not_found' using errcode = 'P0002';
    end if;
    perform 1 from app.fefo_buckets(v_tenant, p_ingredient, v_from) f where f.raw_lot_id = p_lot;
    if not found then
      raise exception 'lot_empty' using errcode = 'P0001';
    end if;
  end if;
  select coalesce(sum(f.qty), 0) into v_total from app.fefo_buckets(v_tenant, p_ingredient, v_from) f;
  if v_total < v_qty then
    raise exception 'insufficient_stock' using errcode = 'P0001';
  end if;
  -- The location total counts every bucket, a negative "senza lotto" one included: a transfer never takes a
  -- location below zero (Q5, ADR-011). The positive-lot check above says the lots can serve the slices; this one
  -- says the location really holds the quantity.
  if v_qty > app.location_on_hand(v_tenant, p_ingredient, v_from) then
    raise exception 'insufficient_stock' using errcode = 'P0001';
  end if;

  select t.timezone into v_tz from public.tenant t where t.id = v_tenant;
  v_date := app.venue_date(now(), v_tz);
  v_remaining := v_qty;
  for b in
    select f.raw_lot_id, f.qty
      from app.fefo_buckets(v_tenant, p_ingredient, v_from) f
     order by case when f.raw_lot_id = p_lot then 0 else 1 end, f.fefo_rank
  loop
    exit when v_remaining <= 0;
    v_slice := least(v_remaining, b.qty);
    insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost,
        reason_code, ref_type, ref_id, effective_on, created_by)
      values (v_tenant, p_ingredient, b.raw_lot_id, v_from, 'transfer', -v_slice, null, null, 'transfer', v_op,
              v_date, v_user)
      returning id into v_id;
    v_moves := v_moves || jsonb_build_object('id', v_id, 'rawLotId', b.raw_lot_id, 'locationId', v_from,
                                             'qty', -v_slice);
    insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost,
        reason_code, ref_type, ref_id, effective_on, created_by)
      values (v_tenant, p_ingredient, b.raw_lot_id, v_to, 'transfer', v_slice, null, null, 'transfer', v_op,
              v_date, v_user)
      returning id into v_id;
    v_moves := v_moves || jsonb_build_object('id', v_id, 'rawLotId', b.raw_lot_id, 'locationId', v_to,
                                             'qty', v_slice);
    v_remaining := v_remaining - v_slice;
  end loop;

  -- With the refusals above the source cannot end below zero (slices come from positive buckets only, and
  -- qty <= the location total). If it ever did, the contained negative_stock alert path of waste is not the
  -- answer for a transfer: refuse and roll back, so the ledger never shows an invented shortfall.
  if app.location_on_hand(v_tenant, p_ingredient, v_from) < 0 then
    raise exception 'transfer_left_negative' using errcode = 'XX000';
  end if;

  return jsonb_build_object('operationId', v_op, 'movements', v_moves,
    'fromOnHandQty', app.location_on_hand(v_tenant, p_ingredient, v_from),
    'toOnHandQty', app.location_on_hand(v_tenant, p_ingredient, v_to));
end
$$;

-- post_waste (stock), from 20261026100500_stock_procedures.sql.
create or replace function public.post_waste(
  p_ingredient uuid, p_qty numeric, p_unit text, p_reason text, p_location uuid default null,
  p_lot uuid default null
) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_stock_writer();
  perform app.require_feature('stock', 'post_waste');
  if p_reason is null or p_reason <> all (app.stock_reason_codes()) then
    raise exception 'reason_invalid' using errcode = 'P0001';
  end if;
  return app.run_stock_outflow('waste', p_ingredient, p_qty, p_unit, p_reason, p_location, p_lot, 'post_waste');
end
$$;

-- reverse_movement (stock), from 20261026100500_stock_procedures.sql.
create or replace function public.reverse_movement(p_movement uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  o public.stock_movement;
  r public.stock_movement;
  v_ings uuid[];
  v_op uuid := gen_random_uuid();
  v_tz text;
  v_date date;
  v_id uuid;
  v_moves jsonb := '[]'::jsonb;
begin
  perform app.require_stock_writer();
  perform app.require_feature('stock', 'reverse_movement');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  select m.* into o from public.stock_movement m where m.tenant_id = v_tenant and m.id = p_movement;
  if not found then
    raise exception 'movement_not_found' using errcode = 'P0002';
  end if;
  if o.ref_type = 'reversal' then
    raise exception 'movement_is_reversal' using errcode = 'P0001';
  end if;
  if o.type::text in ('receipt', 'count') or o.ref_type not in ('manual', 'transfer') then
    raise exception 'movement_not_reversible' using errcode = 'P0001';
  end if;
  if exists (select 1
               from public.stock_movement m
               join public.stock_movement x on x.tenant_id = m.tenant_id and x.reverses_id = m.id
              where m.tenant_id = v_tenant and m.ref_type = o.ref_type and m.ref_id = o.ref_id) then
    raise exception 'already_reversed' using errcode = 'P0001';
  end if;

  select array_agg(distinct m.ingredient_id) into v_ings
    from public.stock_movement m
   where m.tenant_id = v_tenant and m.ref_type = o.ref_type and m.ref_id = o.ref_id;
  perform app.lock_ingredient_stock(v_tenant, v_ings);

  -- Again, in a new statement after the lock: a concurrent reversal that committed meanwhile is visible now.
  if exists (select 1
               from public.stock_movement m
               join public.stock_movement x on x.tenant_id = m.tenant_id and x.reverses_id = m.id
              where m.tenant_id = v_tenant and m.ref_type = o.ref_type and m.ref_id = o.ref_id) then
    raise exception 'already_reversed' using errcode = 'P0001';
  end if;

  if o.type::text = 'transfer' then
    if exists (
      select 1
        from (select m.location_id, m.raw_lot_id, sum(m.qty) as q
                from public.stock_movement m
               where m.tenant_id = v_tenant and m.ref_type = o.ref_type and m.ref_id = o.ref_id and m.qty > 0
               group by m.location_id, m.raw_lot_id) d
       where (select coalesce(sum(x.qty), 0)
                from public.stock_movement x
               where x.tenant_id = v_tenant and x.ingredient_id = o.ingredient_id
                 and x.location_id = d.location_id and x.raw_lot_id is not distinct from d.raw_lot_id) < d.q) then
      raise exception 'transfer_already_used' using errcode = 'P0001';
    end if;
  end if;

  select t.timezone into v_tz from public.tenant t where t.id = v_tenant;
  v_date := app.venue_date(now(), v_tz);
  begin
    for r in
      select m.* from public.stock_movement m
       where m.tenant_id = v_tenant and m.ref_type = o.ref_type and m.ref_id = o.ref_id
       order by m.id
    loop
      insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost,
          reason_code, ref_type, ref_id, reverses_id, effective_on, created_by)
        values (v_tenant, r.ingredient_id, r.raw_lot_id, r.location_id, r.type, -r.qty, r.unit_cost, r.reason_code,
                'reversal', v_op, r.id, v_date, v_user)
        returning id into v_id;
      v_moves := v_moves || jsonb_build_object('id', v_id, 'rawLotId', r.raw_lot_id, 'locationId', r.location_id,
                                               'qty', -r.qty);
    end loop;
  exception when unique_violation then
    -- The unique index stock_movement_reverses_uq is the backstop: a row of this operation was reversed.
    raise exception 'already_reversed' using errcode = 'P0001';
  end;

  return jsonb_build_object('operationId', v_op, 'reversedOperationId', o.ref_id, 'movements', v_moves);
end
$$;

-- reverse_opening_stock (stock), from 20261206210500_reverse_opening_stock.sql.
create or replace function public.reverse_opening_stock(p_opening uuid, p_reason text) returns jsonb
  language plpgsql security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  o public.stock_opening;
  v_op uuid := gen_random_uuid();
  v_n integer;
  v_total numeric;
  v_restored jsonb;
begin
  perform app.require_opening_writer();
  perform app.require_feature('stock', 'reverse_opening_stock');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  if p_opening is null or p_reason is null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  if not (p_reason = any (app.opening_reversal_reasons())) then
    raise exception 'opening_reason_invalid' using errcode = 'P0001';
  end if;

  select * into o from public.stock_opening s where s.tenant_id = v_tenant and s.id = p_opening for update;
  if not found then
    raise exception 'opening_not_found' using errcode = 'P0002';
  end if;

  perform pg_advisory_xact_lock(hashtext('opening_draft'), hashtext(v_tenant::text || o.location_id::text));
  perform app.lock_ingredient_stock(v_tenant, (select array_agg(m.ingredient_id) from public.stock_movement m
                                                where m.tenant_id = v_tenant and m.ref_type = 'opening' and m.ref_id = o.id));

  -- After the locks, in new statements.
  perform app.opening_check_bookable(v_tenant, o.location_id);
  if exists (select 1 from public.stock_movement m
               join public.stock_movement x on x.tenant_id = m.tenant_id and x.reverses_id = m.id
              where m.tenant_id = v_tenant and m.ref_type = 'opening' and m.ref_id = o.id) then
    raise exception 'already_reversed' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.opening_draft_line d where d.tenant_id = v_tenant and d.location_id = o.location_id) then
    raise exception 'opening_draft_not_empty' using errcode = 'P0001';
  end if;

  begin
    insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, reason_code, ref_type, ref_id, reverses_id, effective_on, created_by)
      select v_tenant, m.ingredient_id, null, m.location_id, m.type, -m.qty, m.unit_cost, null, 'reversal', v_op, m.id, m.effective_on, v_user
        from public.stock_movement m
       where m.tenant_id = v_tenant and m.ref_type = 'opening' and m.ref_id = o.id
       order by m.id;
  exception when unique_violation then
    raise exception 'already_reversed' using errcode = 'P0001';
  end;

  with restored as (
    insert into public.opening_draft_line (id, tenant_id, location_id, ingredient_id, qty, unit_cost, created_by, updated_by)
      select gen_random_uuid(), v_tenant, m.location_id, m.ingredient_id, m.qty, m.unit_cost, v_user, v_user
        from public.stock_movement m
       where m.tenant_id = v_tenant and m.ref_type = 'opening' and m.ref_id = o.id
       order by m.id
    returning id
  )
  select coalesce(jsonb_agg(r.id order by r.id), '[]'::jsonb) into v_restored from restored r;

  select count(*)::int, coalesce(sum(round(m.qty * m.unit_cost, 2)), 0.00) into v_n, v_total
    from public.stock_movement m
   where m.tenant_id = v_tenant and m.ref_type = 'opening' and m.ref_id = o.id;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
    values (v_tenant, 'stock_opening', o.id, 'stock.opening_reversed',
            jsonb_build_object('reason_code', p_reason, 'lines', v_n, 'total_value_eur', v_total), v_user);

  return jsonb_build_object('openingId', o.id, 'reversalOperationId', v_op, 'restoredLineIds', v_restored);
end
$$;

-- set_ingredient_critical (stock), from 20261027100200_count_procedures.sql.
create or replace function public.set_ingredient_critical(p_ingredient uuid, p_critical boolean) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  i public.ingredient;
begin
  perform app.require_stock_writer();
  perform app.require_feature('stock', 'set_ingredient_critical');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  if p_critical is null then
    raise exception 'invalid_request' using errcode = '22023';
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
  if i.is_critical = p_critical then
    return jsonb_build_object('ingredientId', i.id, 'isCritical', i.is_critical, 'changed', false);
  end if;

  update public.ingredient set is_critical = p_critical where tenant_id = v_tenant and id = i.id;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
    values (v_tenant, 'ingredient', i.id, 'ingredient.critical_changed',
            jsonb_build_object('is_critical', i.is_critical), jsonb_build_object('is_critical', p_critical), v_user);
  return jsonb_build_object('ingredientId', i.id, 'isCritical', p_critical, 'changed', true);
end
$$;
