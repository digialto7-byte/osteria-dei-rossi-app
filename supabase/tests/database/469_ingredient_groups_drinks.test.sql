-- Ingredient groups and drinks for resale (20261212100100_ingredient_groups_drinks.sql): the fixed group keys, the
-- column grants, and that a drink is refused as a recipe line (field code ingredient_is_drink) by create_recipe,
-- create_recipe_version and import_recipes (row-tagged), and by the connector (drink_not_ingredient), while a normal
-- ingredient, cooking wine included, still works.
begin;
create extension if not exists pgtap with schema extensions;
select plan(17);

insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test'),
  ('c0000000-0000-4000-8000-00000000000c', 'chef-a@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111',
   'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo'),
  ('c1000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111',
   'c0000000-0000-4000-8000-00000000000c', 'chef', 'Chef Demo');

create function pg_temp.uid(n int) returns uuid language sql immutable as $$
  select ('ee000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.act_as(auth_id uuid, tenant uuid, app_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object(
    'sub', auth_id, 'role', 'authenticated', 'tenant_id', tenant, 'app_role', app_role, 'aal', 'aal1')::text, true)
$$;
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
create function pg_temp.sub(p_name text, p_ing int) returns jsonb language sql as $$
  select jsonb_build_object('name', p_name, 'outputQty', 1, 'outputUnit', 'l',
    'lines', jsonb_build_array(jsonb_build_object('ingredientId', pg_temp.uid(p_ing), 'qty', 0.2, 'unit', 'l'))) $$;
grant execute on function pg_temp.uid(int), pg_temp.act_as(uuid, uuid, text), pg_temp.run(text),
  pg_temp.sub(text, int) to authenticated;

-- 901 cooking wine (group vino_alcolici, not a drink), 902 Coca Cola (drink), 903 Chianti for resale (drink).
insert into public.ingredient (id, tenant_id, name, base_unit, allergens, stock_group, is_drink) values
  (pg_temp.uid(901), '11111111-1111-4111-8111-111111111111', 'Vino bianco da cucina (demo)', 'l', '{}', 'vino_alcolici', false),
  (pg_temp.uid(902), '11111111-1111-4111-8111-111111111111', 'Coca Cola 33 cl (demo)', 'l', '{}', 'bevande', true),
  (pg_temp.uid(903), '11111111-1111-4111-8111-111111111111', 'Chianti (demo)', 'l', '{}', null, false);

-- Schema.
select col_default_is('public', 'ingredient', 'is_drink', 'false', 'is_drink defaults to false');
select col_is_null('public', 'ingredient', 'stock_group', 'stock_group is nullable («Da assegnare»)');
select throws_ok(format('update public.ingredient set stock_group = %L where id = %L', 'carne', pg_temp.uid(901)),
  '23514', null, 'a group outside the eight keys is refused');
select ok(has_column_privilege('authenticated', 'public.ingredient', 'stock_group', 'UPDATE')
          and has_column_privilege('authenticated', 'public.ingredient', 'is_drink', 'UPDATE')
          and has_column_privilege('authenticated', 'public.ingredient', 'stock_group', 'INSERT')
          and has_column_privilege('authenticated', 'public.ingredient', 'is_drink', 'INSERT'),
  'authenticated may set the group and the drink flag (RLS limits it to owner and admin)');
select is(app.connector_write_code('P0001', 'recipe_drink_ingredient'), 'drink_not_ingredient',
  'the connector names a drink refusal');
select is(app.connector_write_code('P0001', 'recipe_invalid'), 'invalid_request',
  'other recipe refusals keep their code');
select ok(not has_function_privilege('authenticated', 'app.validate_recipe_lines(uuid, public.recipe_type, jsonb)', 'execute'),
  'the helper stays closed to API roles');

set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'owner');

-- An owner flags 903 as a drink and moves it to its group.
select is(pg_temp.run(format('update public.ingredient set is_drink = true, stock_group = %L where id = %L',
  'vino_alcolici', pg_temp.uid(903))), 'ok', 'an owner sets the group and the drink flag');

select matches(pg_temp.run(format('select public.create_recipe(%L, %L)', 'sub', pg_temp.sub('Sugo (demo)', 902))),
  '^P0001 recipe_invalid \| .*"code": "ingredient_is_drink", "field": "lines.0.ingredientId"',
  'create_recipe refuses a drink for resale');
select matches(pg_temp.run(format('select public.create_recipe(%L, %L)', 'sub', pg_temp.sub('Brasato (demo)', 903))),
  '"code": "ingredient_is_drink"', 'a wine flagged as a drink is refused too');
select matches(pg_temp.run(format('select public.import_recipes(%L, false)', jsonb_build_array(jsonb_build_object(
    'name', 'Sugo importato (demo)', 'type', 'sub', 'outputQty', 1, 'outputUnit', 'l',
    'lines', jsonb_build_array(jsonb_build_object('ingredient', 'Coca Cola 33 cl (demo)', 'qty', 0.2, 'unit', 'l', 'yieldFactor', 1)))))),
  '^P0001 recipe_invalid \| .*"row": 1, "code": "ingredient_is_drink"', 'import_recipes refuses it and names the file row');
select is(pg_temp.run(format('select public.create_recipe(%L, %L)', 'sub', pg_temp.sub('Risotto (demo)', 901))),
  'ok', 'cooking wine (not a drink) is still an ingredient');

select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef');
select is(pg_temp.run(format('update public.ingredient set is_drink = false where id = %L', pg_temp.uid(902))),
  'ok', 'a chef''s update runs but RLS changes nothing');
select matches(pg_temp.run(format('select public.create_recipe_version(%L, 1, %L)',
    (select recipe_key from public.recipe where name = 'Risotto (demo)'), pg_temp.sub('Risotto (demo)', 902))),
  '^P0001 recipe_invalid \| .*"code": "ingredient_is_drink"', 'create_recipe_version refuses a drink for resale');

-- The connector's apply step (run as the definer owner would, under the owner's claims) names the refusal.
reset role;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'owner');
select matches(pg_temp.run(format('select app.connector_write_apply(%L, %L)', 'crea_ricetta',
    pg_temp.sub('Sugo connettore (demo)', 902) || '{"type": "sub"}')),
  '^P0001 recipe_drink_ingredient \| .*"code": "ingredient_is_drink"', 'crea_ricetta is refused as recipe_drink_ingredient');
select is(app.connector_write_code('P0001', 'recipe_drink_ingredient'), 'drink_not_ingredient',
  'which the connector answers as drink_not_ingredient');

select is((select is_drink from public.ingredient where id = pg_temp.uid(902)), true,
  'the chef could not clear the drink flag');

select * from finish();
rollback;
