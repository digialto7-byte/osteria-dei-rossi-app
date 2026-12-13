-- Merge two ingredients («Unisci ingredienti», docs/plans/2026-12-13-merge-ingredients.md): public.merge_ingredients_preview
-- and public.merge_ingredients. Roles (owner and admin only), tenant isolation, every refusal, supplier items re-pointed,
-- new recipe versions with the old ones untouched, the source retired with a pointer, ledgers untouched, one audit row,
-- and a second merge of the same source refused.
begin;
create extension if not exists pgtap with schema extensions;
select plan(88);

insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test'),
  ('ad000000-0000-4000-8000-0000000000ad', 'admin-a@example.test'),
  ('c0000000-0000-4000-8000-00000000000c', 'chef-a@example.test'),
  ('e0000000-0000-4000-8000-00000000000e', 'waiter-a@example.test'),
  ('b0000000-0000-4000-8000-00000000000b', 'owner-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000001');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111',
   'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo'),
  ('ad100000-0000-4000-8000-0000000000ad', '11111111-1111-4111-8111-111111111111',
   'ad000000-0000-4000-8000-0000000000ad', 'admin', 'Admin Demo'),
  ('c1000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111',
   'c0000000-0000-4000-8000-00000000000c', 'chef', 'Chef Demo'),
  ('e1000000-0000-4000-8000-00000000000e', '11111111-1111-4111-8111-111111111111',
   'e0000000-0000-4000-8000-00000000000e', 'waiter', 'Cameriere Demo'),
  ('b1000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222',
   'b0000000-0000-4000-8000-00000000000b', 'owner', 'Titolare B');

create function pg_temp.uid(n int) returns uuid language sql immutable as $$
  select ('ee000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.act_as(auth_id uuid, tenant uuid, app_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object(
    'sub', auth_id, 'role', 'authenticated', 'tenant_id', tenant, 'app_role', app_role,
    'aal', case app_role when 'admin' then 'aal2' else 'aal1' end)::text, true)
$$;
create function pg_temp.owner() returns void language sql as $$
  select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'owner') $$;
-- 'ok', or 'SQLSTATE message | detail'.
create function pg_temp.run(stmt text) returns text language plpgsql as $$
declare
  state text;
  msg text;
  det text;
begin
  execute stmt;
  return 'ok';
exception when others then
  get stacked diagnostics state = returned_sqlstate, msg = message_text, det = pg_exception_detail;
  return state || ' ' || msg || coalesce(' | ' || nullif(det, ''), '');
end
$$;
create function pg_temp.merge(s int, t int) returns text language sql as $$
  select pg_temp.run(format('select public.merge_ingredients(%L, %L)', pg_temp.uid(s), pg_temp.uid(t))) $$;
create function pg_temp.preview(s int, t int) returns jsonb language sql as $$
  select public.merge_ingredients_preview(pg_temp.uid(s), pg_temp.uid(t)) $$;
create function pg_temp.sub(p_name text, p_lines jsonb) returns jsonb language sql as $$
  select jsonb_build_object('name', p_name, 'outputQty', 1, 'outputUnit', 'kg', 'lines', p_lines) $$;
create function pg_temp.line(p_ing int, p_qty numeric, p_unit text default 'g') returns jsonb language sql as $$
  select jsonb_build_object('ingredientId', pg_temp.uid(p_ing), 'qty', p_qty, 'unit', p_unit) $$;
create function pg_temp.key_of(p_name text) returns uuid language sql as $$
  select recipe_key from public.recipe where name = p_name order by version limit 1 $$;
grant execute on function pg_temp.uid(int), pg_temp.act_as(uuid, uuid, text), pg_temp.owner(), pg_temp.run(text),
  pg_temp.merge(int, int), pg_temp.preview(int, int), pg_temp.sub(text, jsonb), pg_temp.line(int, numeric, text),
  pg_temp.key_of(text) to authenticated;

insert into public.location (id, tenant_id, name) values
  (pg_temp.uid(801), '11111111-1111-4111-8111-111111111111', 'Cucina (demo)'),
  (pg_temp.uid(802), '22222222-2222-4222-8222-222222222222', 'Cucina B (demo)');
insert into public.supplier (id, tenant_id, name) values
  (pg_temp.uid(701), '11111111-1111-4111-8111-111111111111', 'Caseificio (demo)');

-- 1 source and 2 target (kg); 3 litres; 4 a drink in kg; 5 another tenant; 6 with stock; 7 in an open count;
-- 8 in a draft opening; 9 and 10 a recipe conflict pair; 11 inactive target; 12 merged earlier into 1.
insert into public.ingredient (id, tenant_id, name, base_unit, allergens, is_drink, is_active) values
  (pg_temp.uid(1), '11111111-1111-4111-8111-111111111111', 'Parmigiano (demo)', 'kg', '{latte,uova}', false, true),
  (pg_temp.uid(2), '11111111-1111-4111-8111-111111111111', 'Parmigiano Reggiano (demo)', 'kg', '{latte}', false, true),
  (pg_temp.uid(3), '11111111-1111-4111-8111-111111111111', 'Latte intero (demo)', 'l', '{latte}', false, true),
  (pg_temp.uid(4), '11111111-1111-4111-8111-111111111111', 'Caramelle da banco (demo)', 'kg', '{}', true, true),
  (pg_temp.uid(5), '22222222-2222-4222-8222-222222222222', 'Pecorino B (demo)', 'kg', '{latte}', false, true),
  (pg_temp.uid(6), '11111111-1111-4111-8111-111111111111', 'Burro (demo)', 'kg', '{latte}', false, true),
  (pg_temp.uid(7), '11111111-1111-4111-8111-111111111111', 'Farina 00 (demo)', 'kg', '{glutine}', false, true),
  (pg_temp.uid(8), '11111111-1111-4111-8111-111111111111', 'Zucchero (demo)', 'kg', '{}', false, true),
  (pg_temp.uid(9), '11111111-1111-4111-8111-111111111111', 'Sale fino (demo)', 'kg', '{}', false, true),
  (pg_temp.uid(10), '11111111-1111-4111-8111-111111111111', 'Sale (demo)', 'kg', '{}', false, true),
  (pg_temp.uid(11), '11111111-1111-4111-8111-111111111111', 'Grana vecchio (demo)', 'kg', '{latte}', false, false),
  (pg_temp.uid(12), '11111111-1111-4111-8111-111111111111', 'Parmigiano grattugiato (demo)', 'kg', '{latte}', false, true),
  (pg_temp.uid(13), '11111111-1111-4111-8111-111111111111', 'Burro chiarificato (demo)', 'kg', '{latte}', false, true),
  (pg_temp.uid(14), '11111111-1111-4111-8111-111111111111', 'Uova (demo)', 'pz', '{uova}', false, true),
  (pg_temp.uid(15), '11111111-1111-4111-8111-111111111111', 'Uova fresche (demo)', 'pz', '{uova}', false, true),
  (pg_temp.uid(16), '11111111-1111-4111-8111-111111111111', 'Uova bio (demo)', 'pz', '{uova}', false, true),
  (pg_temp.uid(17), '11111111-1111-4111-8111-111111111111', 'Pepe (demo)', 'kg', '{}', false, true),
  (pg_temp.uid(18), '11111111-1111-4111-8111-111111111111', 'Pepe nero (demo)', 'kg', '{}', false, true),
  (pg_temp.uid(19), '11111111-1111-4111-8111-111111111111', 'Noce moscata (demo)', 'kg', '{}', false, true);
-- 1 has a group, 2 none (copied); 2's allergens are confirmed by the owner (cleared by the merge, which adds uova).
update public.ingredient set stock_group = 'latticini' where id = pg_temp.uid(1);
update public.ingredient set allergens_confirmed_at = now(), allergens_confirmed_by = 'a1000000-0000-4000-8000-00000000000a'
 where id = pg_temp.uid(2);
-- Staff meal rules: 1 has one (moved to 2); 14 and 15 both have one (conflict).
insert into public.staff_meal_rule (tenant_id, ingredient_id, default_count, created_by, updated_by) values
  ('11111111-1111-4111-8111-111111111111', pg_temp.uid(1), 0.2, 'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a'),
  ('11111111-1111-4111-8111-111111111111', pg_temp.uid(14), 2, 'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a'),
  ('11111111-1111-4111-8111-111111111111', pg_temp.uid(15), 2, 'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a');
-- Invoices: one received (in review flow) with a line and a suggestion on 1; one rejected with a line on 1 (frozen).
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes) values
  (pg_temp.uid(301), '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/2026/' || pg_temp.uid(301) || '.pdf', 'application/pdf', 2048);
insert into public.invoice (id, tenant_id, status, file_path, file_mime, file_size_bytes) values
  (pg_temp.uid(302), '11111111-1111-4111-8111-111111111111', 'rejected',
   '11111111-1111-4111-8111-111111111111/2026/' || pg_temp.uid(302) || '.pdf', 'application/pdf', 2048);
insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price, line_amount,
    field_confidence, extracted, ingredient_id, suggested_ingredient_id, mapping_source) values
  (pg_temp.uid(311), '11111111-1111-4111-8111-111111111111', pg_temp.uid(301), 1, 'Parmigiano 24 mesi', 1, 20, 20, '{}', '{}',
   pg_temp.uid(1), null, 'manual'),
  (pg_temp.uid(312), '11111111-1111-4111-8111-111111111111', pg_temp.uid(301), 2, 'Parmigiano scaglie', 1, 22, 22, '{}', '{}',
   null, pg_temp.uid(1), null),
  (pg_temp.uid(321), '11111111-1111-4111-8111-111111111111', pg_temp.uid(302), 1, 'Parmigiano', 1, 20, 20, '{}', '{}',
   pg_temp.uid(1), null, 'manual');

-- Supplier items: 1 and 2 each have a preferred one; 12 has one too.
insert into public.supplier_item (id, tenant_id, supplier_id, ingredient_id, supplier_code, pack_qty, pack_unit, is_preferred) values
  (pg_temp.uid(601), '11111111-1111-4111-8111-111111111111', pg_temp.uid(701), pg_temp.uid(1), 'P-1', 1, 'kg', true),
  (pg_temp.uid(602), '11111111-1111-4111-8111-111111111111', pg_temp.uid(701), pg_temp.uid(1), 'P-1B', 1, 'kg', false),
  (pg_temp.uid(603), '11111111-1111-4111-8111-111111111111', pg_temp.uid(701), pg_temp.uid(2), 'PR-2', 1, 'kg', true),
  (pg_temp.uid(604), '11111111-1111-4111-8111-111111111111', pg_temp.uid(701), pg_temp.uid(12), 'PG-12', 1, 'kg', false);

-- Stock for 6 (an opening movement); an open count with 7; a draft opening line for 8.
insert into public.stock_movement (tenant_id, ingredient_id, location_id, type, qty, unit_cost, ref_type, ref_id,
    effective_on, created_by) values
  ('11111111-1111-4111-8111-111111111111', pg_temp.uid(6), pg_temp.uid(801), 'opening', 2.5, 9, 'opening', pg_temp.uid(901),
   current_date, 'a1000000-0000-4000-8000-00000000000a');
insert into public.count_session (id, tenant_id, location_id, type, started_by) values
  (pg_temp.uid(501), '11111111-1111-4111-8111-111111111111', pg_temp.uid(801), 'daily', 'a1000000-0000-4000-8000-00000000000a');
insert into public.count_line (tenant_id, session_id, ingredient_id, position, created_by) values
  ('11111111-1111-4111-8111-111111111111', pg_temp.uid(501), pg_temp.uid(7), 1, 'a1000000-0000-4000-8000-00000000000a');
insert into public.opening_draft_line (id, tenant_id, location_id, ingredient_id, qty, unit_cost, created_by, updated_by) values
  (pg_temp.uid(401), '11111111-1111-4111-8111-111111111111', pg_temp.uid(801), pg_temp.uid(8), 1, 1,
   'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a');

-- Grants and shape.
select ok(has_function_privilege('authenticated', 'public.merge_ingredients(uuid, uuid)', 'execute')
          and has_function_privilege('authenticated', 'public.merge_ingredients_preview(uuid, uuid)', 'execute'),
  'authenticated may call both');
select ok(not has_function_privilege('anon', 'public.merge_ingredients(uuid, uuid)', 'execute')
          and not has_function_privilege('anon', 'public.merge_ingredients_preview(uuid, uuid)', 'execute'),
  'anon may call neither');
select ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc
            where oid = 'public.merge_ingredients(uuid, uuid)'::regprocedure),
  'merge_ingredients is security definer with an empty search_path');
select ok(not has_column_privilege('authenticated', 'public.ingredient', 'merged_into', 'UPDATE')
          and not has_column_privilege('authenticated', 'public.ingredient', 'merged_into', 'INSERT'),
  'no API role writes merged_into');
select throws_ok(format('update public.ingredient set merged_into = %L where id = %L', pg_temp.uid(2), pg_temp.uid(9)),
  '23514', null, 'an active ingredient cannot carry a merge pointer');

set local role authenticated;

-- Roles: chef and waiter refused before anything else; anon has no grant.
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef');
select matches(pg_temp.merge(1, 2), '^42501 ', 'a chef cannot merge');
select matches(pg_temp.run(format('select public.merge_ingredients_preview(%L, %L)', pg_temp.uid(1), pg_temp.uid(2))),
  '^42501 ', 'a chef cannot preview');
select pg_temp.act_as('e0000000-0000-4000-8000-00000000000e', '11111111-1111-4111-8111-111111111111', 'waiter');
select matches(pg_temp.merge(1, 2), '^42501 ', 'a waiter cannot merge');
select matches(pg_temp.merge(1, 1), '^42501 ', 'the role check comes first (even for a bad pair)');
reset role;
set local role anon;
select throws_ok(format('select public.merge_ingredients(%L, %L)', pg_temp.uid(1), pg_temp.uid(2)), '42501', null,
  'anon cannot merge');
reset role;
set local role authenticated;

-- Refusals (owner).
select pg_temp.owner();
select matches(pg_temp.merge(1, 1), '^P0001 merge_same_ingredient', 'same ingredient');
select matches(pg_temp.merge(1, 5), '^P0002 ', 'a target of another tenant is not found');
select matches(pg_temp.merge(5, 1), '^P0002 ', 'a source of another tenant is not found');
select matches(pg_temp.merge(1, 3), '^P0001 merge_unit_mismatch', 'a different base unit');
select matches(pg_temp.merge(4, 2), '^P0001 merge_drink_mismatch', 'drink vs non-drink');
select matches(pg_temp.merge(1, 11), '^P0001 merge_target_unavailable', 'an inactive target');
select matches(pg_temp.merge(6, 2), '^P0001 merge_source_has_stock', 'a source with stock on hand');
select matches(pg_temp.merge(7, 2), '^P0001 merge_open_count', 'a source in an open count');
select matches(pg_temp.merge(8, 2), '^P0001 merge_opening_draft', 'a source in a draft opening');
select matches(pg_temp.merge(14, 15), '^P0001 merge_staff_meal_conflict', 'both have a staff meal rule');
select is(pg_temp.merge(13, 6), 'ok', 'stock on the target does not block');
select is(pg_temp.merge(16, 15), 'ok', 'a target''s own staff meal rule does not block when the source has none');

-- The preview lists every blocker without raising.
select is(pg_temp.preview(6, 9) -> 'blockers' -> 0 ->> 'code', 'merge_source_has_stock', 'the preview names the stock blocker');
select is((pg_temp.preview(6, 9) -> 'stockByLocation' -> 0 ->> 'qty')::numeric, 2.5, 'with the quantity per location');
select is(jsonb_array_length(pg_temp.preview(8, 9) -> 'blockers'), 1, 'one blocker for the draft opening');

-- Recipes: R1 uses 1; R2 uses 1 and 2 in the same unit (combined); R3 is inactive and uses 1; R4 used 1 in v1 only;
-- R5 uses 9 and 10 in different units (conflict).
select is(pg_temp.run(format('select public.create_recipe(%L, %L)', 'sub',
  pg_temp.sub('Sugo al parmigiano (demo)', jsonb_build_array(pg_temp.line(1, 50), pg_temp.line(3, 0.1, 'l'))))), 'ok', 'R1');
select is(pg_temp.run(format('select public.create_recipe(%L, %L)', 'sub',
  pg_temp.sub('Crema di formaggi (demo)', jsonb_build_array(pg_temp.line(2, 30), pg_temp.line(1, 20))))), 'ok', 'R2');
select is(pg_temp.run(format('select public.create_recipe(%L, %L)', 'sub',
  pg_temp.sub('Fonduta vecchia (demo)', jsonb_build_array(pg_temp.line(1, 80))))), 'ok', 'R3');
select is(pg_temp.run(format('select public.set_recipe_active(%L, false)', pg_temp.key_of('Fonduta vecchia (demo)'))),
  'ok', 'R3 deactivated');
select is(pg_temp.run(format('select public.create_recipe(%L, %L)', 'sub',
  pg_temp.sub('Besciamella (demo)', jsonb_build_array(pg_temp.line(1, 10))))), 'ok', 'R4 v1');
select is(pg_temp.run(format('select public.create_recipe_version(%L, 1, %L)', pg_temp.key_of('Besciamella (demo)'),
  pg_temp.sub('Besciamella (demo)', jsonb_build_array(pg_temp.line(3, 0.5, 'l'))))), 'ok', 'R4 v2 without 1');
select is(pg_temp.run(format('select public.create_recipe(%L, %L)', 'sub',
  pg_temp.sub('Salamoia (demo)', jsonb_build_array(pg_temp.line(9, 1, 'kg'), pg_temp.line(10, 200))))), 'ok', 'R5');

select matches(pg_temp.merge(9, 10), '^P0001 merge_recipe_conflict \| .*Salamoia \(demo\)', 'a conflict names the recipe');

-- Earlier merge: 12 into 1 (no recipes, one supplier item).
select is(pg_temp.merge(12, 1), 'ok', '12 merged into 1');
select is((select merged_into from public.ingredient where id = pg_temp.uid(12)), pg_temp.uid(1), '12 points at 1');
select matches(pg_temp.merge(12, 2), '^P0001 merge_source_merged', 'an already merged source is refused');

-- R6 uses 17 and 19; 19 is deactivated afterwards, so R6's new version would not be valid: the merge names R6.
select is(pg_temp.run(format('select public.create_recipe(%L, %L)', 'sub',
  pg_temp.sub('Salsa al pepe (demo)', jsonb_build_array(pg_temp.line(17, 5), pg_temp.line(19, 1))))), 'ok', 'R6');
select is(pg_temp.run(format('update public.ingredient set is_active = false where id = %L', pg_temp.uid(19))), 'ok',
  '19 deactivated');
select is(pg_temp.preview(17, 18) -> 'blockers',
  '[{"code": "merge_recipe_invalid", "recipes": ["Salsa al pepe (demo)"]}]'::jsonb,
  'the preview names the recipe whose new version would be invalid');
select is(pg_temp.merge(17, 18), 'P0001 merge_recipe_invalid | ["Salsa al pepe (demo)"]',
  'the merge refuses it with the recipe in DETAIL');

-- Preview of 1 -> 2.
select is((pg_temp.preview(1, 2) ->> 'supplierItems')::int, 3, 'preview: three supplier items move');
select is(jsonb_array_length(pg_temp.preview(1, 2) -> 'recipes'), 3, 'preview: R1, R2 and R3 get a new version');
select is((select count(*)::int from jsonb_array_elements(pg_temp.preview(1, 2) -> 'recipes') r
            where (r ->> 'combined')::boolean), 1, 'preview: one recipe combines two lines');
select is(jsonb_array_length(pg_temp.preview(1, 2) -> 'blockers'), 0, 'preview: no blockers');
select is(pg_temp.preview(1, 2) -> 'allergensAdded', '["uova"]'::jsonb, 'preview: uova is added to the target');
select is(pg_temp.preview(1, 2) ->> 'groupCopied', 'latticini', 'preview: the group is copied');
select is(pg_temp.preview(1, 2) ->> 'staffMealRule', 'moved', 'preview: the staff meal rule moves');
select is((pg_temp.preview(1, 2) ->> 'invoiceLines')::int, 2, 'preview: two invoice lines in review are re-pointed');
select ok(pg_temp.preview(1, 2) -> 'warnings' @> '[{"code": "allergens_added"}, {"code": "group_copied"}]',
  'preview: both as warnings');

-- Ledger and history counts before.
reset role;
create temp table before_counts as
  select (select count(*) from public.stock_movement) as movements,
         (select count(*) from public.recipe) as recipes,
         (select count(*) from public.recipe_line) as lines,
         (select coalesce(sum(qty), 0) from public.stock_movement where tenant_id = '11111111-1111-4111-8111-111111111111') as total;
create temp table r1_v1_lines as
  select l.* from public.recipe_line l join public.recipe r on r.id = l.recipe_id
   where r.name = 'Sugo al parmigiano (demo)' and r.version = 1;
grant select on before_counts, r1_v1_lines to authenticated;
set local role authenticated;

-- The admin merges 1 into 2.
select pg_temp.act_as('ad000000-0000-4000-8000-0000000000ad', '11111111-1111-4111-8111-111111111111', 'admin');
select is(pg_temp.merge(1, 2), 'ok', 'an admin merges 1 into 2');
reset role;

-- Supplier items.
select is((select count(*)::int from public.supplier_item where ingredient_id = pg_temp.uid(2)), 4,
  'every supplier item of 1 (and of 12) now points at 2');
select is((select count(*)::int from public.supplier_item where ingredient_id = pg_temp.uid(2) and is_preferred), 1,
  'the target keeps exactly one preferred item (its own)');
select ok((select is_preferred from public.supplier_item where id = pg_temp.uid(603)), 'the target''s preferred item stays preferred');

-- Invoice lines: review lines re-pointed, the rejected (frozen) line untouched.
select is((select ingredient_id from public.invoice_line where id = pg_temp.uid(311)), pg_temp.uid(2), 'review line re-pointed');
select is((select suggested_ingredient_id from public.invoice_line where id = pg_temp.uid(312)), pg_temp.uid(2),
  'review suggestion re-pointed');
select is((select ingredient_id from public.invoice_line where id = pg_temp.uid(321)), pg_temp.uid(1), 'rejected line untouched');

-- Target: allergens added (confirmation cleared), group copied; staff meal rule moved.
select is((select allergens from public.ingredient where id = pg_temp.uid(2)), '{uova,latte}'::public.allergen[],
  'the target declares the source''s allergens too');
select is((select allergen_status from public.ingredient where id = pg_temp.uid(2)), 'declared', 'and must be confirmed again');
select is((select stock_group from public.ingredient where id = pg_temp.uid(2)), 'latticini', 'the target takes the group');
select ok((select not is_active from public.staff_meal_rule where ingredient_id = pg_temp.uid(1)), 'the source''s rule is closed');
select is((select default_count from public.staff_meal_rule where ingredient_id = pg_temp.uid(2) and is_active), 0.2::numeric,
  'and copied onto the target');

-- The source is retired with a pointer; the earlier merge now points one hop at the target.
select is((select is_active from public.ingredient where id = pg_temp.uid(1)), false, 'the source is inactive');
select is((select merged_into from public.ingredient where id = pg_temp.uid(1)), pg_temp.uid(2), 'the source points at the target');
select ok((select merged_at is not null from public.ingredient where id = pg_temp.uid(1)), 'merged_at is set');
select is((select merged_into from public.ingredient where id = pg_temp.uid(12)), pg_temp.uid(2), 'the earlier merge points at 2 now');
select ok(exists (select 1 from public.ingredient where id = pg_temp.uid(1)), 'the source row is never deleted');

-- Recipes.
select is((select current_version from public.recipe_key where id = pg_temp.key_of('Sugo al parmigiano (demo)')), 2, 'R1 has v2');
select is((select array_agg(l.ingredient_id order by l.position) from public.recipe_line l join public.recipe r on r.id = l.recipe_id
            where r.recipe_key = pg_temp.key_of('Sugo al parmigiano (demo)') and r.version = 2),
  array[pg_temp.uid(2), pg_temp.uid(3)], 'R1 v2 uses the target in the source''s place');
select is((select count(*)::int from public.recipe_line l join public.recipe r on r.id = l.recipe_id
            where r.name = 'Sugo al parmigiano (demo)' and r.version = 1
              and (l.id, l.ingredient_id, l.qty, l.position) in (select id, ingredient_id, qty, position from r1_v1_lines)), 2,
  'R1 v1 is untouched');
select is((select jsonb_agg(jsonb_build_object('i', l.ingredient_id, 'q', trim_scale(l.qty)) order by l.position)
             from public.recipe_line l join public.recipe r on r.id = l.recipe_id
            where r.recipe_key = pg_temp.key_of('Crema di formaggi (demo)') and r.version = 2),
  jsonb_build_array(jsonb_build_object('i', pg_temp.uid(2), 'q', 50)), 'R2 v2 has one target line with the summed quantity');
select is((select current_version from public.recipe_key where id = pg_temp.key_of('Fonduta vecchia (demo)')), 2,
  'the inactive R3 also gets v2');
select is((select is_active from public.recipe_key where id = pg_temp.key_of('Fonduta vecchia (demo)')), false, 'and stays inactive');
select is((select current_version from public.recipe_key where id = pg_temp.key_of('Besciamella (demo)')), 2,
  'R4 (source only in an old version) is untouched');
select is((select count(*)::int from public.recipe_line l join public.recipe r on r.id = l.recipe_id
            join public.recipe_key k on k.id = r.recipe_key and k.current_version = r.version
            where l.ingredient_id = pg_temp.uid(1)), 0, 'no current version uses the source');

-- Ledgers: nothing appended, nothing changed; recipe history only grew.
select is((select count(*) from public.stock_movement), (select movements from before_counts), 'no stock movement written');
select is((select coalesce(sum(qty), 0) from public.stock_movement where tenant_id = '11111111-1111-4111-8111-111111111111'),
  (select total from before_counts), 'total balance unchanged');
select is((select count(*) from public.recipe), (select recipes + 3 from before_counts), 'three recipe versions appended');

-- Audit.
select is((select count(*)::int from public.audit_event where action = 'ingredient.merged' and entity_id = pg_temp.uid(1)), 1,
  'one audit row for the merge');
select is((select after ->> 'targetId' from public.audit_event where action = 'ingredient.merged' and entity_id = pg_temp.uid(1)),
  pg_temp.uid(2)::text, 'naming the target');
select is((select (after ->> 'recipes')::int from public.audit_event where action = 'ingredient.merged' and entity_id = pg_temp.uid(1)),
  3, 'and the recipes re-versioned');
select is((select created_by from public.audit_event where action = 'ingredient.merged' and entity_id = pg_temp.uid(1)),
  'ad100000-0000-4000-8000-0000000000ad'::uuid, 'and who did it');

-- Second merge and merged ingredients as targets.
set local role authenticated;
select pg_temp.owner();
select ok(not exists (select 1 from public.ingredient_costs() c where c.ingredient_id = pg_temp.uid(1))
          and exists (select 1 from public.ingredient_costs() c where c.ingredient_id = pg_temp.uid(2)),
  'the costs list (and the connector''s costi_ingredienti) no longer shows the source');
select matches(pg_temp.merge(1, 2), '^P0001 merge_source_merged', 'a second merge of the source is refused');
select matches(pg_temp.merge(9, 1), '^P0001 merge_target_unavailable', 'a merged ingredient is not a target');
select matches(pg_temp.run(format(
    'insert into public.supplier_item (supplier_id, ingredient_id, supplier_code, pack_qty, pack_unit) values (%L, %L, %L, 1, %L)',
    pg_temp.uid(701), pg_temp.uid(1), 'P-NEW', 'kg')),
  '^P0001 ingredient_merged', 'a new supplier item cannot name a merged ingredient');
reset role;
select matches(pg_temp.run(format('update public.invoice_line set ingredient_id = %L where id = %L', pg_temp.uid(1), pg_temp.uid(311))),
  '^P0001 ingredient_merged', 'an invoice line cannot be mapped to a merged ingredient');
set local role authenticated;
select pg_temp.owner();
select matches(pg_temp.run(format('update public.ingredient set is_active = true where id = %L', pg_temp.uid(1))),
  '^23514 ', 'a merged ingredient cannot be reactivated');

-- Tenant B sees nothing of A.
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222', 'owner');
select matches(pg_temp.merge(9, 10), '^P0002 ', 'tenant B cannot merge A''s ingredients');

select * from finish();
rollback;
