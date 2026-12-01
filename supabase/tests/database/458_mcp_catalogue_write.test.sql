-- MCP connector, catalogue write tools (docs/plans/2026-11-29-mcp-connector.md §14; lead OK 2026-12-01 with seven conditions):
--   1. pins: definer, search_path, grants, closed helpers and pending table, the writable paths, the tool list, the hidden-text check;
--   2. crea_ingrediente: prepare previews and writes nothing but its pending row, the rest of its transaction is read-only, the token is short; commit
--      writes the ingredient (allergens null, the member as created_by), its manual price and the audit rows; the context does not outlive the call;
--   3. the token: replay, another grant, another tool, the booking domain, an expired one are each confirmation_invalid;
--   4. bodies: control and bidi characters, extra keys (allergens), a taken name, bounds, the price rule of prezzo_ingrediente;
--   5. prezzo_ingrediente, crea_ricetta (preview with names and cost), nuova_versione_ricetta (earlier version untouched, version_conflict), a line of
--      tenant B and a cycle refused, a 40-line recipe end to end, the write limit at its edge;
--   6. ricette through connector_read; the guard; the switch off; a chef gets nothing; tenant B untouched;
--   7. parity of app.create_ingredient with POST /api/ingredients' zod schema (the cases between the parity markers are read by tests/config). Fake data.
begin;
create extension if not exists pgtap with schema extensions;
select plan(67);

insert into auth.users (id, email) values
  ('c6000000-0000-4000-8000-000000000001', 'owner-a@example.test'),
  ('c6000000-0000-4000-8000-000000000002', 'admin-a@example.test'),
  ('c6000000-0000-4000-8000-000000000003', 'chef-a@example.test'),
  ('c6000000-0000-4000-8000-000000000004', 'owner-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000001');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('c7000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'c6000000-0000-4000-8000-000000000001', 'owner', 'Titolare A'),
  ('c7000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'c6000000-0000-4000-8000-000000000002', 'admin', 'Amministratore A'),
  ('c7000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'c6000000-0000-4000-8000-000000000003', 'chef', 'Cuoco A'),
  ('c7000000-0000-4000-8000-000000000004', '22222222-2222-4222-8222-222222222222', 'c6000000-0000-4000-8000-000000000004', 'owner', 'Titolare B');
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at, secret) values
  ('c8000000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000001', 'totp', 'totp', 'verified', now(), now(), 'fake-secret-a'),
  ('c8000000-0000-4000-8000-000000000002', 'c6000000-0000-4000-8000-000000000002', 'totp', 'totp', 'verified', now(), now(), 'fake-secret-b');
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values
  ('11111111-1111-4111-8111-111111111111', true, 'c7000000-0000-4000-8000-000000000001');
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('c9000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'c6000000-0000-4000-8000-000000000001',
   'c7000000-0000-4000-8000-000000000001', 'client-claude', 'Claude', clock_timestamp() + interval '30 days'),
  ('c9000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'c6000000-0000-4000-8000-000000000002',
   'c7000000-0000-4000-8000-000000000002', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');
insert into public.ingredient (id, tenant_id, name, base_unit) values
  ('1c000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'Burro (demo)', 'kg'),
  ('1c000000-0000-4000-8000-000000000009', '22222222-2222-4222-8222-222222222222', 'Olio B (demo)', 'l');
-- 40 ingredients for the largest recipe test.
insert into public.ingredient (tenant_id, name, base_unit)
  select '11111111-1111-4111-8111-111111111111', 'Spezia ' || g || ' (demo)', 'kg' from generate_series(1, 40) g;

create function pg_temp.conn(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'client_id', 'client-claude',
    'connector', true, 'session_id', 'ca000000-0000-4000-8000-000000000001')::text, true)
$$;
create function pg_temp.browser(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
    'session_id', 'ca000000-0000-4000-8000-000000000002')::text, true)
$$;
create function pg_temp.out(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
-- prepare as PostgREST runs it (its own transaction), in a subtransaction that is rolled back; p_then runs after it in the same transaction.
create function pg_temp.prepare(p_tool text, p_body jsonb, p_then text default null) returns jsonb language plpgsql as $$
declare
  r jsonb;
begin
  begin
    r := public.connector_write_prepare(p_tool, p_body);
    if p_then is not null then
      r := r || jsonb_build_object('then', pg_temp.out(p_then));
    end if;
    raise exception using message = r::text, errcode = 'P0099';
  exception when sqlstate 'P0099' then
    return sqlerrm::jsonb;
  when others then
    return jsonb_build_object('ok', false, 'code', sqlstate);
  end;
end $$;
-- A read through connector_read, rolled back the same way (it turns its transaction read-only).
create function pg_temp.read(p_tool text, p_args jsonb) returns jsonb language plpgsql as $$
begin
  begin
    raise exception using message = public.connector_read(p_tool, p_args)::text, errcode = 'P0099';
  exception when sqlstate 'P0099' then
    return sqlerrm::jsonb;
  end;
end $$;
grant execute on function pg_temp.conn(uuid), pg_temp.browser(uuid), pg_temp.out(text), pg_temp.prepare(text, jsonb, text), pg_temp.read(text, jsonb)
  to authenticated;

-- As postgres: the payload of a token, and the pending row prepare wrote (its subtransaction was rolled back, so the test keeps it again).
create function pg_temp.payload(p_token text) returns jsonb language sql as $$
  select convert_from(decode(translate(split_part(p_token, '.', 1), '-_', '+/') || repeat('=', (4 - length(split_part(p_token, '.', 1)) % 4) % 4), 'base64'),
                      'UTF8')::jsonb
$$;
create function pg_temp.keep(p_grant uuid, p_tool text, p_body jsonb, p_token text) returns void language sql as $$
  insert into app.connector_write_pending (nonce, tenant_id, grant_id, tool, body, expires_at)
    select (x.p ->> 'n')::uuid, '11111111-1111-4111-8111-111111111111', p_grant, p_tool, p_body, (x.p ->> 'e')::timestamptz
      from (select pg_temp.payload(p_token) as p) x
$$;
-- A token signed by hand (domain 'w|' unless p_domain is ''), for a chosen tool, nonce and expiry.
create function pg_temp.token(p_grant uuid, p_tool text, p_nonce uuid, p_expires timestamptz, p_domain text default 'w|') returns text language sql as $$
  select rtrim(translate(encode(convert_to(x.p, 'UTF8'), 'base64'), E'+/\n', '-_'), '=') || '.' || app.connector_booking_mac(p_grant, p_domain || x.p)
    from (select jsonb_build_object('t', p_tool, 'n', p_nonce, 'e', date_trunc('second', p_expires))::text as p) x
$$;
create function pg_temp.clear() returns void language sql as $$ delete from app.connector_context $$;

create temp table k (name text primary key, v text) on commit drop;
grant select, insert, update on k to authenticated;
-- Ids the bodies need, read here as postgres (a connector token reads no table outside its procedures).
insert into k values ('spezie', (select jsonb_agg(jsonb_build_object('ingredientId', i.id, 'qty', 25, 'unit', 'g', 'yieldFactor', 0.9) order by i.name)::text
                                    from public.ingredient i where i.name like 'Spezia %'));
create function pg_temp.v(p_name text) returns text language sql as $$ select v from k where name = p_name $$;
grant execute on function pg_temp.v(text) to authenticated;

-- 1. Pins ------------------------------------------------------------------------------------------------------------------------------------------------------------
select is((select string_agg(p.oid::regprocedure::text || '=' || (p.prosecdef and p.proconfig = array['search_path=""'])::text, ' ' order by p.oid::regprocedure::text)
             from pg_proc p where p.oid in ('public.connector_write_prepare(text, jsonb)'::regprocedure, 'public.connector_write_commit(text, text)'::regprocedure)),
  'connector_write_commit(text,text)=true connector_write_prepare(text,jsonb)=true', 'prepare and commit are security definer with search_path = ""');
select is((select string_agg(f || ':' || r, ' ' order by f, r)
             from unnest(array['public.connector_write_prepare(text, jsonb)', 'public.connector_write_commit(text, text)']) f
            cross join unnest(array['anon', 'authenticated', 'service_role']) r where has_function_privilege(r, f::regprocedure, 'execute')),
  'public.connector_write_commit(text, text):authenticated public.connector_write_prepare(text, jsonb):authenticated', 'only authenticated may run them');
select is((select count(*)::int from unnest(array['app.connector_write_tools()', 'app.connector_hidden_text(jsonb)', 'app.connector_write_body(text, jsonb)',
                                                  'app.create_ingredient(jsonb)', 'app.connector_recipe_view(uuid, uuid, integer)', 'app.connector_ricette(jsonb)',
                                                  'app.connector_write_apply(text, jsonb)', 'app.connector_write_code(text, text)',
                                                  'app.connector_write_context(uuid, uuid, public.app_role)']) f
             cross join unnest(array['anon', 'authenticated', 'service_role']) r where has_function_privilege(r, f::regprocedure, 'execute')), 0,
  'no API role may run the app helpers');
select is((select count(*)::int from unnest(array['anon', 'authenticated', 'service_role']) r
            where has_table_privilege(r, 'app.connector_write_pending', 'select, insert, update, delete')), 0, 'no API role may touch the pending table');
select is(app.connector_write_paths(),
  array['POST /rpc/connector_call_begin', 'POST /rpc/connector_read', 'POST /rpc/connector_booking_prepare', 'POST /rpc/connector_booking_commit',
        'POST /rpc/connector_write_prepare', 'POST /rpc/connector_write_commit'],
  'the writable connector paths gain write_prepare (read-only after its log and pending rows) and write_commit');
select is((select array_agg(t order by t) from unnest(app.connector_tools()) t where t in ('ricette', 'crea_ingrediente', 'prezzo_ingrediente', 'crea_ricetta',
          'nuova_versione_ricetta')), array['crea_ingrediente', 'crea_ricetta', 'nuova_versione_ricetta', 'prezzo_ingrediente', 'ricette'], 'the five tools are known');
select is(app.connector_hidden_text(jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('n', 'a' || chr(8238) || 'b')))) || ' '
          || app.connector_hidden_text(jsonb_build_object('a' || chr(7) || 'b', 1)) || ' '
          || app.connector_hidden_text(jsonb_build_object('name', 'Sale' || chr(917601) || chr(917606))) || ' '
          || app.connector_hidden_text(jsonb_build_object('name', 'a' || chr(8232) || 'b')) || ' ' || app.connector_hidden_text('{"name": "Ragù alla bolognese (demo)"}'),
  'true true true true false',
  'a bidi override deep in a value, a control in a key, Unicode tag characters and a line separator are hidden text; accented text is not');

set local role authenticated;

-- 2. crea_ingrediente ------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.browser('c6000000-0000-4000-8000-000000000001');
select is(left(pg_temp.out($$select public.connector_write_prepare('crea_ingrediente', '{}')$$), 5), '42501', 'a browser token cannot prepare');
select pg_temp.conn('c6000000-0000-4000-8000-000000000001');
insert into k values ('ing.body', '{"name": " Zafferano (demo) ", "baseUnit": "kg", "category": "Spezie", "unitPriceEur": 120}');
insert into k values ('ing', pg_temp.prepare('crea_ingrediente', pg_temp.v('ing.body')::jsonb,
  $$insert into public.supplier (tenant_id, name, created_by) values ('11111111-1111-4111-8111-111111111111', 'X', 'c7000000-0000-4000-8000-000000000001')$$)::text);
select is((select v::jsonb ->> 'ok' from k where name = 'ing'), 'true', 'the owner prepares an ingredient');
select is((select (v::jsonb #> '{data,preview}') - 'id' from k where name = 'ing'),
  '{"name": "Zafferano (demo)", "basis": "manual", "isStock": true, "baseUnit": "kg", "category": "Spezie", "allergens": null, "unitCostEur": 120.0000, "defaultShelfLifeDays": null}'::jsonb,
  'the preview is the row step 2 writes: trimmed name, unit, category, stock, allergens null, the manual price in use');
select is((select v::jsonb ->> 'then' from k where name = 'ing'), '25006 cannot execute INSERT in a read-only transaction', 'the rest of a prepare transaction is read-only');
select is((select (length(v::jsonb #>> '{data,confirmation}') <= 4096 and (v::jsonb #>> '{data,confirmation}') ~ '^[A-Za-z0-9_-]+\.[0-9a-f]{64}$')::text
             from k where name = 'ing'), 'true', 'the confirmation is short: base64url payload, a dot and a hex MAC');
reset role;
select is((select count(*)::int from public.ingredient where name like 'Zafferano%') || '|' || (select count(*) from public.audit_event where (action like 'ingredient.%' or action like 'recipe.%'))
            || '|' || (select count(*) from app.connector_write_pending), '0|0|0', 'prepare left no ingredient, no audit row and (rolled back here) no pending row');
select pg_temp.keep('c9000000-0000-4000-8000-000000000001', 'crea_ingrediente', pg_temp.v('ing.body')::jsonb, (select v::jsonb #>> '{data,confirmation}' from k where name = 'ing'));
select is((select tool || '|' || (body = pg_temp.v('ing.body')::jsonb)::text || '|'
                  || ((expires_at - clock_timestamp()) between interval '9 minutes' and interval '10 minutes')::text
             from app.connector_write_pending), 'crea_ingrediente|true|true', 'the body is kept server-side for 10 minutes, keyed by the nonce');
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000001');
insert into k values ('ing.commit', public.connector_write_commit('crea_ingrediente', (select v::jsonb #>> '{data,confirmation}' from k where name = 'ing'))::text);
select is((select (v::jsonb ->> 'ok') || '|' || (v::jsonb #>> '{data,name}') || '|' || (v::jsonb #>> '{data,basis}') from k where name = 'ing.commit'),
  'true|Zafferano (demo)|manual', 'commit writes it');
-- Condition 1: the call context ends with the call.
select is(left(pg_temp.out($$select public.set_ingredient_manual_price('1c000000-0000-4000-8000-000000000001', 3)$$), 5), '42501',
  'right after commit, the same transaction cannot set a price directly');
select is(left(pg_temp.out($$select public.create_recipe('plate', '{"name": "X (demo)", "lines": []}')$$), 5), '42501', 'nor create a recipe');
reset role;
select is((select i.allergens is null and i.allergen_status = 'unknown' and i.created_by = 'c7000000-0000-4000-8000-000000000001' and i.category = 'Spezie'
             from public.ingredient i where i.name = 'Zafferano (demo)')::text, 'true', 'the ingredient: allergens null («da confermare»), created by the grant''s member');
select is((select c.basis || '|' || c.unit_cost::numeric(12, 4) from public.ingredient i
             cross join lateral app.ingredient_unit_costs(i.tenant_id, array[i.id], null) c where i.name = 'Zafferano (demo)'), 'manual|120.0000',
  'its cost is the manual 120,00 €/kg');
select is((select string_agg(action || ':' || created_by, ',' order by action) from public.audit_event where (action like 'ingredient.%' or action like 'recipe.%')),
  'ingredient.created_by_connector:c7000000-0000-4000-8000-000000000001,ingredient.manual_price_set:c7000000-0000-4000-8000-000000000001',
  'two audit rows: the connector''s and the price procedure''s own');
select is((select used_at is not null from app.connector_write_pending)::text, 'true', 'the pending row is used');
insert into k values ('zaf', (select id::text from public.ingredient where name = 'Zafferano (demo)'));
select pg_temp.clear();
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000001');

-- 3. The token -------------------------------------------------------------------------------------------------------------------------------------------------------
select is(public.connector_write_commit('crea_ingrediente', (select v::jsonb #>> '{data,confirmation}' from k where name = 'ing')) ->> 'code', 'confirmation_invalid',
  'a replay is refused');
select is(public.connector_write_commit('crea_ingrediente', 'x.' || repeat('0', 64)) ->> 'code', 'confirmation_invalid', 'garbage is refused');
reset role;
insert into k values ('nonce', gen_random_uuid()::text);
insert into app.connector_write_pending (nonce, tenant_id, grant_id, tool, body, expires_at)
  values (pg_temp.v('nonce')::uuid, '11111111-1111-4111-8111-111111111111', 'c9000000-0000-4000-8000-000000000001', 'crea_ingrediente',
          '{"name": "Cannella (demo)", "baseUnit": "kg"}', clock_timestamp() + interval '10 minutes');
insert into k values
  ('t.other_tool', pg_temp.token('c9000000-0000-4000-8000-000000000001', 'crea_ricetta', pg_temp.v('nonce')::uuid, clock_timestamp() + interval '5 minutes')),
  ('t.booking', pg_temp.token('c9000000-0000-4000-8000-000000000001', 'crea_ingrediente', pg_temp.v('nonce')::uuid, clock_timestamp() + interval '5 minutes', '')),
  ('t.expired', pg_temp.token('c9000000-0000-4000-8000-000000000001', 'crea_ingrediente', pg_temp.v('nonce')::uuid, clock_timestamp() - interval '1 minute')),
  ('t.good', pg_temp.token('c9000000-0000-4000-8000-000000000001', 'crea_ingrediente', pg_temp.v('nonce')::uuid, clock_timestamp() + interval '5 minutes'));
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000001');
select is(public.connector_write_commit('crea_ricetta', pg_temp.v('t.other_tool')) ->> 'code', 'confirmation_invalid', 'a token of another tool is refused');
select is(public.connector_write_commit('crea_ingrediente', pg_temp.v('t.booking')) ->> 'code', 'confirmation_invalid',
  'a token signed in the booking domain is refused');
select is(public.connector_write_commit('crea_ingrediente', pg_temp.v('t.expired')) ->> 'code', 'confirmation_invalid', 'an expired token is refused');
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
select is(public.connector_write_commit('crea_ingrediente', pg_temp.v('t.good')) ->> 'code', 'confirmation_invalid', 'the owner''s token is refused to the admin''s grant');
reset role;
select is((select count(*)::int from public.ingredient where name = 'Cannella (demo)') || '|' || (select (used_at is null)::text from app.connector_write_pending
            where nonce = pg_temp.v('nonce')::uuid), '0|true', 'none of them wrote, and the pending row is still unused');
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000001');

-- 4. Bodies ----------------------------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.prepare('crea_ingrediente', jsonb_build_object('name', 'Sale' || chr(8238) || ' (demo)', 'baseUnit', 'kg')) ->> 'code', 'invalid_request',
  'a bidi override in a name is rejected, not stripped');
select is(pg_temp.prepare('crea_ingrediente', '{"name": "Sale (demo)", "baseUnit": "kg", "allergens": []}') ->> 'code', 'invalid_request',
  'allergens are never accepted');
select is(pg_temp.prepare('crea_ingrediente', '{"name": "zafferano  (DEMO)", "baseUnit": "kg"}') ->> 'code', 'name_taken', 'a taken name (normalised) is name_taken');
select is(pg_temp.prepare('crea_ingrediente', '{"name": "Sale (demo)", "baseUnit": "kg", "defaultShelfLifeDays": 0}') ->> 'code', 'invalid_request',
  'a shelf life of 0 days is refused');
select is(pg_temp.prepare('crea_ingrediente', '{"name": "Sale (demo)", "baseUnit": "kg", "unitPriceEur": 0}') ->> 'code', 'invalid_request',
  'a price of 0 is refused by the price procedure');
select is(pg_temp.prepare('prezzo_ingrediente', '{"ingredientId": "1c000000-0000-4000-8000-000000000001", "basis": "last_price", "unitPriceEur": 3}') ->> 'code',
  'invalid_request', 'a price with a purchase basis is refused');
select is(pg_temp.prepare('prezzo_ingrediente', '{"ingredientId": "1c000000-0000-4000-8000-000000000001", "basis": "manual"}') ->> 'code', 'invalid_request',
  'manual without a price is refused');
select is(pg_temp.prepare('prezzo_ingrediente', '{"ingredientId": "1c000000-0000-4000-8000-000000000009", "basis": "manual", "unitPriceEur": 3}') ->> 'code',
  'not_found', 'an ingredient of tenant B is not_found');

-- 5. prezzo_ingrediente, crea_ricetta, nuova_versione_ricetta --------------------------------------------------------------------------------------------------------
insert into k values ('px.body', '{"ingredientId": "1c000000-0000-4000-8000-000000000001", "basis": "manual", "unitPriceEur": 8.5}');
insert into k values ('px', pg_temp.prepare('prezzo_ingrediente', pg_temp.v('px.body')::jsonb)::text);
select is((select v::jsonb #> '{data,preview}' from k where name = 'px'),
  '{"to": {"basis": "manual", "unitCostEur": 8.5000}, "from": {"basis": "moving_average", "unitCostEur": null}, "name": "Burro (demo)", "ingredientId": "1c000000-0000-4000-8000-000000000001"}'::jsonb,
  'the price preview: from no cost to the manual 8,50');
reset role;
select pg_temp.keep('c9000000-0000-4000-8000-000000000001', 'prezzo_ingrediente', pg_temp.v('px.body')::jsonb, (select v::jsonb #>> '{data,confirmation}' from k where name = 'px'));
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000001');
select is(public.connector_write_commit('prezzo_ingrediente', (select v::jsonb #>> '{data,confirmation}' from k where name = 'px')) #>> '{data,to,unitCostEur}', '8.5000',
  'commit sets it');
reset role;
select pg_temp.clear();
select is((select count(*)::int from public.audit_event where action = 'ingredient.cost_set_by_connector'), 1, 'with its connector audit row');
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
insert into k values ('r.body', jsonb_build_object('type', 'plate', 'name', 'Risotto allo zafferano (demo)', 'salePrice', 14, 'lines', jsonb_build_array(
  jsonb_build_object('ingredientId', pg_temp.v('zaf'), 'qty', 2, 'unit', 'g'),
  jsonb_build_object('ingredientId', '1c000000-0000-4000-8000-000000000001', 'qty', 50, 'unit', 'g')))::text);
insert into k values ('r', pg_temp.prepare('crea_ricetta', pg_temp.v('r.body')::jsonb)::text);
select is((select (v::jsonb #>> '{data,preview,name}') || '|' || (v::jsonb #>> '{data,preview,version}') || '|'
                  || (select string_agg(l ->> 'name' || ' ' || (l ->> 'qty') || ' ' || (l ->> 'unit'), ', ' order by (l ->> 'position')::int)
                        from jsonb_array_elements(v::jsonb #> '{data,preview,lines}') l)
             from k where name = 'r'), 'Risotto allo zafferano (demo)|1|Zafferano (demo) 2.0000 g, Burro (demo) 50.0000 g',
  'the recipe preview: name, version and every line with its name');
select is((select (v::jsonb #>> '{data,preview,cost,totalCostEur}') || '|' || (v::jsonb #>> '{data,preview,cost,incomplete}') from k where name = 'r'), '0.6650|false',
  'and its cost: 2 g at 120 €/kg plus 50 g at 8,50 €/kg = 0,665 €, complete');
reset role;
select is((select count(*)::int from public.recipe_key), 0, 'prepare left no recipe');
select pg_temp.keep('c9000000-0000-4000-8000-000000000002', 'crea_ricetta', pg_temp.v('r.body')::jsonb, (select v::jsonb #>> '{data,confirmation}' from k where name = 'r'));
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
insert into k values ('r.commit', public.connector_write_commit('crea_ricetta', (select v::jsonb #>> '{data,confirmation}' from k where name = 'r'))::text);
select is((select (v::jsonb #> '{data}') - 'key' from k where name = 'r.commit'), (select ((v::jsonb #> '{data,preview}') - 'key') from k where name = 'r'),
  'commit writes exactly what the preview showed');
reset role;
select pg_temp.clear();
select is((select k2.created_by || '|' || string_agg(a.action, ',') from public.recipe_key k2 join public.audit_event a on a.entity_id = k2.id group by k2.created_by),
  'c7000000-0000-4000-8000-000000000002|recipe.created_by_connector', 'created by the admin''s member, with the connector audit row');
insert into k values ('key', (select id::text from public.recipe_key));
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
select is(pg_temp.prepare('crea_ricetta', jsonb_build_object('type', 'plate', 'name', 'Olio di B (demo)', 'lines', jsonb_build_array(
  jsonb_build_object('ingredientId', '1c000000-0000-4000-8000-000000000009', 'qty', 10, 'unit', 'ml')))) ->> 'ok', 'false', 'a line with an ingredient of tenant B is refused');
select is(pg_temp.prepare('crea_ricetta', jsonb_build_object('type', 'plate', 'name', 'Troppo (demo)', 'lines', jsonb_build_array(
  jsonb_build_object('ingredientId', '1c000000-0000-4000-8000-000000000001', 'qty', 100001, 'unit', 'kg')))) ->> 'code', 'invalid_request',
  'a quantity over the procedure''s bound is refused');
select is(pg_temp.prepare('nuova_versione_ricetta', jsonb_build_object('recipeKey', pg_temp.v('key'), 'baseVersion', 1, 'name', 'Risotto allo zafferano (demo)',
  'lines', jsonb_build_array(jsonb_build_object('recipeKey', pg_temp.v('key'), 'qty', 1, 'unit', 'porz')))) ->> 'ok', 'false', 'a recipe that contains itself is refused');
insert into k values ('v.body', jsonb_build_object('recipeKey', pg_temp.v('key'), 'baseVersion', 1, 'name', 'Risotto allo zafferano (demo)',
  'lines', jsonb_build_array(jsonb_build_object('ingredientId', pg_temp.v('zaf'), 'qty', 2, 'unit', 'g'),
                             jsonb_build_object('ingredientId', '1c000000-0000-4000-8000-000000000001', 'qty', 60, 'unit', 'g')))::text);
insert into k values ('v', pg_temp.prepare('nuova_versione_ricetta', pg_temp.v('v.body')::jsonb)::text);
select is((select v::jsonb #>> '{data,preview,salePrice}' from k where name = 'v'), '14.00',
  'a new version sent without salePrice previews the price it will carry (copied from version 1), not the absent body key');
reset role;
select pg_temp.keep('c9000000-0000-4000-8000-000000000002', 'nuova_versione_ricetta', pg_temp.v('v.body')::jsonb, (select v::jsonb #>> '{data,confirmation}' from k where name = 'v'));
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
select is(public.connector_write_commit('nuova_versione_ricetta', (select v::jsonb #>> '{data,confirmation}' from k where name = 'v')) #>> '{data,version}', '2',
  'a new version is version 2');
reset role;
select pg_temp.clear();
select is((select string_agg(r.version || ':' || l.qty::numeric(12, 0), ',' order by r.version) from public.recipe r join public.recipe_line l on l.recipe_id = r.id
            where l.ingredient_id = '1c000000-0000-4000-8000-000000000001'), '1:50,2:60', 'version 1 is untouched (immutable versions)');
select is((select count(*)::int from public.audit_event where action = 'recipe.versioned_by_connector'), 1, 'with its connector audit row');
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
select is(pg_temp.prepare('nuova_versione_ricetta', pg_temp.v('v.body')::jsonb) ->> 'code', 'version_conflict', 'a stale base version is version_conflict');
reset role;
insert into app.connector_context (xid, token, tenant_id, app_user_id, role)
  values (pg_current_xact_id(), 'cc000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'c7000000-0000-4000-8000-000000000002', 'admin');
select set_config('app.connector_ctx', 'cc000000-0000-4000-8000-000000000001', true);
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
insert into k values ('subA', public.create_recipe('sub', '{"name": "Base A (demo)", "outputQty": 1, "outputUnit": "kg", "lines": [{"ingredientId": "1c000000-0000-4000-8000-000000000001", "qty": 1, "unit": "kg"}]}') ->> 'key');
insert into k values ('subB', public.create_recipe('sub', jsonb_build_object('name', 'Base B (demo)', 'outputQty', 1, 'outputUnit', 'kg',
  'lines', jsonb_build_array(jsonb_build_object('recipeKey', pg_temp.v('subA'), 'qty', 1, 'unit', 'kg')))) ->> 'key');
select set_config('app.connector_ctx', '', true);
select pg_temp.clear();
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
select is(pg_temp.prepare('nuova_versione_ricetta', jsonb_build_object('recipeKey', pg_temp.v('subA'), 'baseVersion', 1, 'name', 'Base A (demo)', 'outputQty', 1,
  'outputUnit', 'kg', 'lines', jsonb_build_array(jsonb_build_object('recipeKey', pg_temp.v('subB'), 'qty', 1, 'unit', 'kg')))) ->> 'code', 'invalid_request',
  'a cycle (A uses B, B uses A) is refused by the procedure''s acyclic check');
-- The largest recipe end to end: 40 lines, the token stays short.
insert into k values ('big.body', jsonb_build_object('type', 'sub', 'name', 'Miscela grande (demo)', 'outputQty', 1, 'outputUnit', 'kg', 'lines',
pg_temp.v('spezie')::jsonb)::text);
insert into k values ('big', pg_temp.prepare('crea_ricetta', pg_temp.v('big.body')::jsonb)::text);
select is((select (v::jsonb ->> 'ok') || '|' || jsonb_array_length(v::jsonb #> '{data,preview,lines}') || '|' || (length(v::jsonb #>> '{data,confirmation}') <= 4096)::text
             from k where name = 'big'), 'true|40|true', 'a 40-line recipe previews all 40 lines with a token of at most 4096 characters');
reset role;
select pg_temp.keep('c9000000-0000-4000-8000-000000000002', 'crea_ricetta', pg_temp.v('big.body')::jsonb, (select v::jsonb #>> '{data,confirmation}' from k where name = 'big'));
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
select is(public.connector_write_commit('crea_ricetta', (select v::jsonb #>> '{data,confirmation}' from k where name = 'big')) ->> 'ok', 'true', 'and commits');
reset role;
select pg_temp.clear();
select is((select count(*)::int from public.recipe_line l join public.recipe r on r.id = l.recipe_id where r.name = 'Miscela grande (demo)'), 40, 'with its 40 lines');
-- The write limit: 30 used rows in the last hour (two of them real, above) block the next commit.
insert into app.connector_write_pending (nonce, tenant_id, grant_id, tool, body, expires_at, used_at)
  select gen_random_uuid(), '11111111-1111-4111-8111-111111111111', 'c9000000-0000-4000-8000-000000000002', 'crea_ingrediente', '{}', clock_timestamp(),
         clock_timestamp() - interval '5 minutes'
    from generate_series(1, 30 - (select count(*) from app.connector_write_pending where used_at is not null) - 1);
insert into k values ('lim.nonce', gen_random_uuid()::text);
insert into app.connector_write_pending (nonce, tenant_id, grant_id, tool, body, expires_at)
  values (pg_temp.v('lim.nonce')::uuid, '11111111-1111-4111-8111-111111111111', 'c9000000-0000-4000-8000-000000000002', 'crea_ingrediente',
          '{"name": "Pepe (demo)", "baseUnit": "kg"}', clock_timestamp() + interval '10 minutes');
insert into k values ('lim', pg_temp.token('c9000000-0000-4000-8000-000000000002', 'crea_ingrediente', pg_temp.v('lim.nonce')::uuid, clock_timestamp() + interval '5 minutes'));
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
select is(public.connector_write_commit('crea_ingrediente', pg_temp.v('lim')) ->> 'ok', 'true', 'the 30th write of the hour passes');
reset role;
select pg_temp.clear();
insert into k values ('lim2.nonce', gen_random_uuid()::text);
insert into app.connector_write_pending (nonce, tenant_id, grant_id, tool, body, expires_at)
  values (pg_temp.v('lim2.nonce')::uuid, '11111111-1111-4111-8111-111111111111', 'c9000000-0000-4000-8000-000000000002', 'crea_ingrediente',
          '{"name": "Pepe bianco (demo)", "baseUnit": "kg"}', clock_timestamp() + interval '10 minutes');
insert into k values ('lim2', pg_temp.token('c9000000-0000-4000-8000-000000000002', 'crea_ingrediente', pg_temp.v('lim2.nonce')::uuid, clock_timestamp() + interval '5 minutes'));
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000002');
select is(public.connector_write_commit('crea_ingrediente', pg_temp.v('lim2')) ->> 'code', 'rate_limited', 'the 31st is rate_limited');
reset role;
delete from app.connector_write_pending where body = '{}';

-- 6. ricette, the guard, the switch, roles, tenant B -----------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000001');
select is((select string_agg((r ->> 'name') || ' v' || (r ->> 'version'), ', ' order by r ->> 'name') from jsonb_array_elements(pg_temp.read('ricette', '{}') -> 'data') r),
  'Base A (demo) v1, Base B (demo) v1, Miscela grande (demo) v1, Risotto allo zafferano (demo) v2', 'ricette lists the recipes with their current version');
select is(jsonb_array_length(pg_temp.read('ricette', jsonb_build_object('key', pg_temp.v('key'))) #> '{data,lines}'), 2, 'and one recipe with its lines');
select is(pg_temp.read('crea_ricetta', '{}') ->> 'code', 'invalid_request', 'connector_read does not run a write tool');
reset role;
select set_config('request.method', 'POST', true), set_config('request.path', '/rpc/create_recipe', true);
select pg_temp.conn('c6000000-0000-4000-8000-000000000001');
select is(pg_temp.out('select connector_guard.pre_request()'), '42501 connector_forbidden', 'the guard refuses a connector token on create_recipe');
select set_config('request.path', '/rpc/connector_write_commit', true);
select is(pg_temp.out('select connector_guard.pre_request()') || '|' || current_setting('transaction_read_only'), 'ok|off',
  'and lets connector_write_commit through, writable');
select set_config('request.path', '', true), set_config('request.method', '', true);
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000003');
select is(pg_temp.prepare('crea_ingrediente', '{"name": "Sale (demo)", "baseUnit": "kg"}') ->> 'ok', 'false', 'a chef token gets nothing');
reset role;
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values
  ('11111111-1111-4111-8111-111111111111', false, 'c7000000-0000-4000-8000-000000000001');
set local role authenticated;
select pg_temp.conn('c6000000-0000-4000-8000-000000000001');
select is(public.connector_write_commit('crea_ingrediente', pg_temp.v('t.good')) ->> 'ok', 'false', 'with the switch off a commit is refused');
reset role;
select is((select count(*)::int from public.ingredient where tenant_id = '22222222-2222-4222-8222-222222222222') || '|'
          || (select count(*) from public.recipe_key where tenant_id = '22222222-2222-4222-8222-222222222222') || '|'
          || (select count(*) from public.audit_event where tenant_id = '22222222-2222-4222-8222-222222222222'), '1|0|0', 'tenant B is untouched');

-- 7. Parity of app.create_ingredient with createIngredientBody (src/server/master/ingredients.ts). tests/config/mcp-catalogue-parity.test.ts runs the same
-- cases through the zod schema and compares the verdicts; the list between the markers is the shared fixture.
-- parity:begin
create temp table parity (n int primary key, body jsonb, accepted boolean);
insert into parity values
  (1, '{"name": "Rosmarino (demo)", "baseUnit": "kg"}', true),
  (2, '{"name": "  Timo (demo)  ", "baseUnit": "pz", "category": "Erbe", "isStock": false, "defaultShelfLifeDays": 7}', true),
  (3, '{"name": "", "baseUnit": "kg"}', false),
  (4, '{"name": "   ", "baseUnit": "kg"}', false),
  (5, '{"name": "Salvia (demo)", "baseUnit": "g"}', false),
  (6, '{"name": "Origano (demo)"}', false),
  (7, '{"baseUnit": "kg"}', false),
  (8, '{"name": "Basilico (demo)", "baseUnit": "kg", "defaultShelfLifeDays": 0}', false),
  (9, '{"name": "Menta (demo)", "baseUnit": "kg", "defaultShelfLifeDays": 3651}', false),
  (10, '{"name": "Aneto (demo)", "baseUnit": "kg", "defaultShelfLifeDays": 2.5}', false),
  (11, '{"name": "Finocchio (demo)", "baseUnit": "kg", "defaultShelfLifeDays": 3650}', true),
  (12, '{"name": "Cumino (demo)", "baseUnit": "kg", "category": "123456789012345678901234567890123456789012345678901234567890"}', true),
  (13, '{"name": "Curcuma (demo)", "baseUnit": "kg", "category": "1234567890123456789012345678901234567890123456789012345678901"}', false),
  (14, '{"name": "Zenzero (demo)", "baseUnit": "kg", "category": null, "defaultShelfLifeDays": null}', true),
  (15, '{"name": "Pepe nero (demo)", "baseUnit": "kg", "isStock": "si"}', false),
  (16, '{"name": "Anice (demo)", "baseUnit": "l", "defaultShelfLifeDays": "7"}', false),
  (17, '{"name": "123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890", "baseUnit": "kg"}', true),
  (18, '{"name": "1234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901", "baseUnit": "kg"}', false);
-- parity:end
-- The cases run through app.create_ingredient under a context opened by hand (as the commit opens it), each in a rolled-back subtransaction.
create function pg_temp.accepts(p_body jsonb) returns boolean language plpgsql as $$
begin
  begin
    perform app.create_ingredient(p_body);
    raise exception 'rollback' using errcode = 'P0099';
  exception when sqlstate 'P0099' then
    return true;
  when others then
    return false;
  end;
end $$;
insert into app.connector_context (xid, token, tenant_id, app_user_id, role)
  values (pg_current_xact_id(), 'cb000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'c7000000-0000-4000-8000-000000000001', 'owner');
select set_config('app.connector_ctx', 'cb000000-0000-4000-8000-000000000001', true);
select is((select string_agg(n || ':' || pg_temp.accepts(body), ' ' order by n) from parity), (select string_agg(n || ':' || accepted, ' ' order by n) from parity),
  'app.create_ingredient accepts and refuses exactly the cases the route''s zod schema does');
select set_config('app.connector_ctx', '', true);

select * from finish();
rollback;
