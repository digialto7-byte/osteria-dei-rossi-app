-- Manual ingredient price (docs/plans/2026-12-01-manual-ingredient-price.md): the basis 'manual', public.set_ingredient_manual_price, the extended
-- public.set_ingredient_cost_basis and app.ingredient_unit_costs. Owner and admin only; the manual price wins over invoices and the opening fallback until the basis is
-- switched back; valid_from is the server's transaction time; every change is audited; frozen costs are never rewritten. Fake data only; prices are invented.
begin;
create extension if not exists pgtap with schema extensions;
set local timezone = 'UTC';
select plan(34);

insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test'),
  ('b0000000-0000-4000-8000-00000000000b', 'owner-b@example.test'),
  ('c0000000-0000-4000-8000-00000000000c', 'chef-a@example.test'),
  ('d0000000-0000-4000-8000-00000000000d', 'waiter-a@example.test'),
  ('f0000000-0000-4000-8000-00000000000f', 'admin-a@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT11111111115');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo'),
  ('b1000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222', 'b0000000-0000-4000-8000-00000000000b', 'owner', 'Titolare B Demo'),
  ('c1000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'c0000000-0000-4000-8000-00000000000c', 'chef', 'Chef Demo'),
  ('d1000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'd0000000-0000-4000-8000-00000000000d', 'waiter', 'Cameriere Demo'),
  ('f1000000-0000-4000-8000-00000000000f', '11111111-1111-4111-8111-111111111111', 'f0000000-0000-4000-8000-00000000000f', 'admin', 'Supporto Demo');
insert into public.location (id, tenant_id, name) values
  ('10000000-0000-4000-8000-0000000000a1', '11111111-1111-4111-8111-111111111111', 'Dispensa (demo)');
-- 1 Zafferano: nothing. 2 Burro: two invoices. 3 Sale grosso: a carico only. 9 Olio B: tenant B.
insert into public.ingredient (id, tenant_id, name, base_unit, is_stock) values
  ('1a000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'Zafferano (demo)', 'kg', true),
  ('1a000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'Burro (demo)', 'kg', true),
  ('1a000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'Sale grosso (demo)', 'kg', true),
  ('1a000000-0000-4000-8000-000000000009', '22222222-2222-4222-8222-222222222222', 'Olio B (demo)', 'l', true);
insert into public.supplier (id, tenant_id, name, vat_number) values ('5a000000-0000-4000-8000-00000000005a', '11111111-1111-4111-8111-111111111111', 'Fornitore X (demo)', 'IT12345678903');
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, supplier_id) values
  ('e1000000-0000-4000-8000-0000000000e1', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/2026/e1000000-0000-4000-8000-0000000000e1.pdf', 'application/pdf', 2048, 'review', '5a000000-0000-4000-8000-00000000005a');
create temp table ctx as select app.business_date('11111111-1111-4111-8111-111111111111', now()) as today;
grant select on ctx to authenticated;

create function pg_temp.act_as(p_auth text, p_tenant text, p_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_auth, 'role', 'authenticated', 'tenant_id', p_tenant, 'app_role', p_role,
    'aal', case when p_role = 'admin' then 'aal2' else 'aal1' end)::text, true)
$$;
create function pg_temp.owner() returns void language sql as $$
  select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'owner') $$;
create function pg_temp.err(stmt text) returns text language plpgsql as $$
declare
  state text;
  msg text;
begin
  execute stmt;
  return 'ok';
exception when others then
  get stacked diagnostics state = returned_sqlstate, msg = message_text;
  return state || ' ' || msg;
end
$$;
create function pg_temp.carico(p_ing text, p_qty numeric, p_cost numeric, p_date date) returns uuid language plpgsql as $$
declare
  v_id uuid := gen_random_uuid();
begin
  perform public.opening_draft_put(jsonb_build_array(jsonb_build_object('id', v_id, 'locationId', '10000000-0000-4000-8000-0000000000a1', 'ingredientId', p_ing,
    'qty', p_qty, 'unitCostEur', p_cost)));
  return (public.post_opening_stock('10000000-0000-4000-8000-0000000000a1', p_date, gen_random_uuid(),
            jsonb_build_array(jsonb_build_object('id', v_id, 'ingredientId', p_ing, 'qty', p_qty, 'unitCostEur', p_cost))) ->> 'openingId')::uuid;
end
$$;
create sequence pg_temp.line_seq;
create function pg_temp.price(p_ing uuid, p_price numeric, p_on date) returns void language plpgsql as $$
declare
  v_n int := nextval('pg_temp.line_seq');
  v_line uuid := ('a2000000-0000-4000-8000-' || lpad(v_n::text, 12, '0'))::uuid;
begin
  insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price, line_amount, field_confidence, extracted)
    values (v_line, '11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', v_n, 'Riga demo', 1, p_price, p_price, '{}', '{}');
  insert into public.price_history (tenant_id, ingredient_id, supplier_id, invoice_line_id, unit_price, base_unit, effective_on, created_by)
    values ('11111111-1111-4111-8111-111111111111', p_ing, '5a000000-0000-4000-8000-00000000005a', v_line, p_price, 'kg', p_on, 'a1000000-0000-4000-8000-00000000000a');
end
$$;
-- "unit|avg|last|max|used" of one ingredient (null p_date: now).
create function pg_temp.cost(p_ing text, p_date date default null) returns text language sql as $$
  select coalesce(c.unit_cost::numeric(12, 4)::text, '-') || '|' || coalesce(c.avg_cost::numeric(12, 4)::text, '-') || '|' || coalesce(c.last_cost::numeric(12, 4)::text, '-')
      || '|' || coalesce(c.max_cost::numeric(12, 4)::text, '-') || '|' || c.purchases_used
    from app.ingredient_unit_costs('11111111-1111-4111-8111-111111111111', array[p_ing::uuid],
                                   case when p_date is null then null else app.venue_day_end(p_date, 'Europe/Rome') end) c
$$;
create function pg_temp.audits(p_ing text, p_action text) returns int language sql as $$
  select count(*)::int from public.audit_event a where a.entity_id = p_ing::uuid and a.action = p_action $$;
grant execute on function pg_temp.act_as(text, text, text), pg_temp.owner(), pg_temp.err(text), pg_temp.carico(text, numeric, numeric, date) to authenticated;

select pg_temp.price('1a000000-0000-4000-8000-000000000002', 10, (select today - 10 from ctx));
select pg_temp.price('1a000000-0000-4000-8000-000000000002', 12, (select today - 5 from ctx));
set local role authenticated;
select pg_temp.owner();
select pg_temp.carico('1a000000-0000-4000-8000-000000000003', 20, 0.80, (select today - 20 from ctx));
reset role;

-- 1. Roles, grants and validation -----------------------------------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef');
select is(left(pg_temp.err($$select public.set_ingredient_manual_price('1a000000-0000-4000-8000-000000000001', 2.5)$$), 5), '42501', 'the chef cannot set a manual price (42501)');
select is(left(pg_temp.err($$select public.set_ingredient_cost_basis('1a000000-0000-4000-8000-000000000002', 'manual')$$), 5), '42501', 'nor switch a basis to manual');
select is(left(pg_temp.err($$select public.set_ingredient_manual_price(null, null)$$), 5), '42501', 'the role check comes first, before any validation');
select pg_temp.act_as('d0000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'waiter');
select is(left(pg_temp.err($$select public.set_ingredient_manual_price('1a000000-0000-4000-8000-000000000001', 2.5)$$), 5), '42501', 'the waiter cannot set a manual price (42501)');
select is(left(pg_temp.err($$select public.set_ingredient_cost_basis('1a000000-0000-4000-8000-000000000002', 'manual')$$), 5), '42501', 'nor switch a basis');
reset role;
select is((select has_function_privilege('anon', 'public.set_ingredient_manual_price(uuid, numeric)', 'execute')::text || '|'
               || has_function_privilege('service_role', 'public.set_ingredient_manual_price(uuid, numeric)', 'execute')::text || '|'
               || has_function_privilege('authenticated', 'public.set_ingredient_manual_price(uuid, numeric)', 'execute')::text),
  'false|false|true', 'anon and service_role cannot execute set_ingredient_manual_price; authenticated can (the role check is inside)');
select is((select p.prosecdef::text || '|' || (p.proconfig = array['search_path=""'])::text from pg_proc p where p.oid = 'public.set_ingredient_manual_price(uuid, numeric)'::regprocedure),
  'true|true', 'set_ingredient_manual_price is a definer with an empty search_path');
select is((select bool_or(has_function_privilege(r, 'app.append_ingredient_cost_basis(uuid, uuid, public.cost_basis, numeric, public.cost_basis, numeric, timestamptz, text)', 'execute'))
             from unnest(array['anon', 'authenticated', 'service_role']) r), false, 'no API role executes app.append_ingredient_cost_basis');
set local role authenticated;
select pg_temp.owner();
select is((select string_agg(left(pg_temp.err(format('select public.set_ingredient_manual_price(%L, %s)', '1a000000-0000-4000-8000-000000000001', v)), 19), ',' order by o)
             from unnest(array['null', '0', '-1', '100000.01', '1.23456']) with ordinality x (v, o)),
  'P0001 price_invalid,P0001 price_invalid,P0001 price_invalid,P0001 price_invalid,P0001 price_invalid', 'null, 0, a negative, > 100000 and 5 decimals are price_invalid');
select is(pg_temp.err($$select public.set_ingredient_manual_price('1a000000-0000-4000-8000-000000000009', 2.5)$$), 'P0002 not_found', 'another tenant''s ingredient is not_found');
select is(pg_temp.err($$select public.set_ingredient_cost_basis('1a000000-0000-4000-8000-000000000001', 'manual')$$), 'P0001 manual_price_missing',
  'switching to manual with no typed price is manual_price_missing');
reset role;
select is((select count(*)::int from public.ingredient_cost_basis), 0, 'and the refusals wrote no basis row');

-- 2. A new ingredient: the manual price is its cost ------------------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.owner();
select is((select r ->> 'basis' || '|' || (r ->> 'unitPriceEur') from public.set_ingredient_manual_price('1a000000-0000-4000-8000-000000000001', 2.5) r), 'manual|2.5',
  'the owner sets 2,50 on an ingredient with no purchase: the basis is manual');
reset role;
select is(pg_temp.cost('1a000000-0000-4000-8000-000000000001'), '2.5000|-|-|-|0', 'its unit cost is 2.50 (avg, last, max and purchases still describe purchases only)');
select is(pg_temp.cost('1a000000-0000-4000-8000-000000000001', (select today - 1 from ctx)), '-|-|-|-|0', 'as of yesterday, before the price, it had no cost');
select is((select (b.valid_from = now())::text || '|' || b.created_by from public.ingredient_cost_basis b where b.ingredient_id = '1a000000-0000-4000-8000-000000000001'),
  'true|a1000000-0000-4000-8000-00000000000a', 'valid_from is the server''s transaction time and created_by the owner');
select is((select a.after::text || '|' || a.before::text || '|' || a.created_by from public.audit_event a
            where a.entity_id = '1a000000-0000-4000-8000-000000000001' and a.action = 'ingredient.manual_price_set'),
  '{"basis": "manual", "unitPrice": 2.5}|{"basis": "moving_average", "unitPrice": null}|a1000000-0000-4000-8000-00000000000a', 'one audit row: before, after and who');
set local role authenticated;
select pg_temp.owner();
select public.set_ingredient_manual_price('1a000000-0000-4000-8000-000000000001', 2.50);
reset role;
select is((select count(*)::int from public.ingredient_cost_basis where ingredient_id = '1a000000-0000-4000-8000-000000000001') || '|'
            || pg_temp.audits('1a000000-0000-4000-8000-000000000001', 'ingredient.manual_price_set'), '1|1', 'the same price again writes no row and no audit (a double tap)');

-- 3. An invoiced ingredient: manual wins over invoices until the basis is switched back ----------------------------------------------------------------------------------
select is(pg_temp.cost('1a000000-0000-4000-8000-000000000002'), '11.0000|11.0000|12.0000|12.0000|2', 'before: the moving average of 10 and 12');
set local role authenticated;
select pg_temp.act_as('f0000000-0000-4000-8000-00000000000f', '11111111-1111-4111-8111-111111111111', 'admin');
select public.set_ingredient_manual_price('1a000000-0000-4000-8000-000000000002', 9);
reset role;
select is(pg_temp.cost('1a000000-0000-4000-8000-000000000002'), '9.0000|11.0000|12.0000|12.0000|2', 'the admin sets 9: the unit cost is 9, the purchase figures are unchanged');
select pg_temp.price('1a000000-0000-4000-8000-000000000002', 14, (select today from ctx));
select is(split_part(pg_temp.cost('1a000000-0000-4000-8000-000000000002'), '|', 1), '9.0000', 'a new invoice at 14 does not move it: the manual price still counts');
set local role authenticated;
select pg_temp.owner();
select public.set_ingredient_cost_basis('1a000000-0000-4000-8000-000000000002', 'moving_average');
reset role;
select is(pg_temp.cost('1a000000-0000-4000-8000-000000000002'), '12.0000|12.0000|14.0000|14.0000|3', 'switching back to the average gives the invoice cost again');
select is((select a.before ->> 'basis' || '>' || (a.after ->> 'basis') from public.audit_event a
            where a.entity_id = '1a000000-0000-4000-8000-000000000002' and a.action = 'ingredient.cost_basis_changed'), 'manual>moving_average', 'and the switch is audited');
set local role authenticated;
select pg_temp.owner();
select is(public.set_ingredient_cost_basis('1a000000-0000-4000-8000-000000000002', 'manual') ->> 'unitPriceEur', '9.0000',
  'switching to manual again reuses the last typed price (9)');
reset role;
select is(split_part(pg_temp.cost('1a000000-0000-4000-8000-000000000002'), '|', 1), '9.0000', 'and the cost is 9 again');
select ok((select bool_and(valid_from > prev) from (select valid_from, lag(valid_from) over (order by valid_from) prev
    from public.ingredient_cost_basis where ingredient_id = '1a000000-0000-4000-8000-000000000002') x where prev is not null), 'valid_from strictly increases per ingredient');

-- 4. The opening fallback, the outflow stamp and frozen costs -----------------------------------------------------------------------------------------------------------
select is(split_part(pg_temp.cost('1a000000-0000-4000-8000-000000000003'), '|', 1), '0.8000', 'the salt costs its carico 0.80');
set local role authenticated;
select pg_temp.owner();
select public.post_waste('1a000000-0000-4000-8000-000000000003', 1, 'kg', 'spoilage', '10000000-0000-4000-8000-0000000000a1', null);
select public.set_ingredient_manual_price('1a000000-0000-4000-8000-000000000003', 1.5);
select public.post_waste('1a000000-0000-4000-8000-000000000003', 1, 'kg', 'spoilage', '10000000-0000-4000-8000-0000000000a1', null);
reset role;
select is(split_part(pg_temp.cost('1a000000-0000-4000-8000-000000000003'), '|', 1), '1.5000', 'a manual 1,50 wins over the carico');
select is((select string_agg(m.unit_cost::numeric(12, 2)::text, ',' order by m.unit_cost) from public.stock_movement m
            where m.ingredient_id = '1a000000-0000-4000-8000-000000000003' and m.type::text = 'waste'),
  '0.80,1.50', 'post_stock_outflow stamps 1,50 after the price; the waste stamped before keeps 0,80 (frozen, never rewritten)');
set local role authenticated;
select pg_temp.owner();
select public.set_ingredient_cost_basis('1a000000-0000-4000-8000-000000000003', 'last_price');
reset role;
select is(split_part(pg_temp.cost('1a000000-0000-4000-8000-000000000003'), '|', 1), '0.8000', 'switching back without purchases falls back to the carico again');
-- recipe costing inherits it
insert into public.recipe_key (id, tenant_id, type, current_version, name_norm, created_by) values
  ('ec000000-0000-4000-8000-0000000000e1', '11111111-1111-4111-8111-111111111111', 'plate', 1, 'risotto (demo)', 'a1000000-0000-4000-8000-00000000000a');
insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, created_by) values
  ('ed000000-0000-4000-8000-0000000000d1', '11111111-1111-4111-8111-111111111111', 'ec000000-0000-4000-8000-0000000000e1', 1, '2000-01-01T00:00Z', 'Risotto (demo)', 'a1000000-0000-4000-8000-00000000000a');
insert into public.recipe_line (tenant_id, recipe_id, position, ingredient_id, qty, unit, created_by) values
  ('11111111-1111-4111-8111-111111111111', 'ed000000-0000-4000-8000-0000000000d1', 1, '1a000000-0000-4000-8000-000000000001', 2, 'kg', 'a1000000-0000-4000-8000-00000000000a');
set local role authenticated;
select pg_temp.owner();
select is((select r.total_cost_eur::numeric(12, 2)::text || '|' || r.incomplete from public.recipe_costs() r where r.name = 'Risotto (demo)'), '5.00|false',
  'recipe_costs: 2 kg of saffron at the manual 2,50/kg costs 5,00 and is complete');
select is((select c.basis::text || '|' || c.unit_cost_eur from public.ingredient_costs() c where c.ingredient_id = '1a000000-0000-4000-8000-000000000001'), 'manual|2.5000',
  'public.ingredient_costs lists the basis manual and its price');
reset role;

-- 5. The history stays append-only and consistent ------------------------------------------------------------------------------------------------------------------------
select isnt(pg_temp.err($$update public.ingredient_cost_basis set unit_price = 1 where ingredient_id = '1a000000-0000-4000-8000-000000000001'$$), 'ok',
  'a basis row cannot be updated');
select is(left(pg_temp.err($$insert into public.ingredient_cost_basis (tenant_id, ingredient_id, basis, valid_from, created_by)
    values ('11111111-1111-4111-8111-111111111111', '1a000000-0000-4000-8000-000000000001', 'manual', now() + interval '1 day', 'a1000000-0000-4000-8000-00000000000a')$$), 5), '23514',
  'a manual row without a price breaks the check (and a price on another basis would too)');

select * from finish();
rollback;
