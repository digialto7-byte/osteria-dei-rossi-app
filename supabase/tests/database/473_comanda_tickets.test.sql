-- Comanda printing PR 2 (docs/plans/2026-12-13-label-and-comanda-printing.md §6, ADR-052; migration 20261217100000_comanda_tickets.sql):
-- public.comanda_tickets, the kitchen's own tickets for given lines. Roles (waiter: own or called only), held lines, closed tickets, tenant
-- isolation, no cost key, input checks. Fixtures as in pgTAP 426. Fake data only.
begin;
set local timezone = 'UTC';
create extension if not exists pgtap with schema extensions;
select plan(40);

insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test'),
  ('c0000000-0000-4000-8000-00000000000c', 'chef-a@example.test'),
  ('d0000000-0000-4000-8000-00000000000d', 'waiter-a@example.test'),
  ('b3000000-0000-4000-8000-0000000000c3', 'chef-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT11111111115');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo'),
  ('c1000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'c0000000-0000-4000-8000-00000000000c', 'chef', 'Chef Demo'),
  ('d1000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'd0000000-0000-4000-8000-00000000000d', 'waiter', 'Cameriere Demo'),
  ('b3100000-0000-4000-8000-0000000000c3', '22222222-2222-4222-8222-222222222222', 'b3000000-0000-4000-8000-0000000000c3', 'chef', 'Chef B Demo');
-- No recipes: the board does not read stock, and depletion at send is pgTAP 421's.
insert into public.menu_item (id, tenant_id, name, category, course_default, recipe_key, is_available, is_active, created_by, updated_by) values
  ('11000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'Bruschetta (demo)', 'Antipasti', 'antipasti', null, true, true, 'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a'),
  ('11000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'Tagliatelle (demo)', 'Primi', 'primi', null, true, true, 'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a'),
  ('11000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'Spezzatino (demo)', 'Secondi', 'secondi', null, true, true, 'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a'),
  ('11000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', 'Acqua (demo)', 'Bevande', 'bevande', null, true, true, 'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a');
insert into public.menu_item_price (tenant_id, menu_item_id, price, vat_rate, valid_from, created_by)
  select '11111111-1111-4111-8111-111111111111', id, 10, 10, now() - interval '1 day', 'a1000000-0000-4000-8000-00000000000a' from public.menu_item;
insert into public.dining_table (id, tenant_id, name, position, created_by, updated_by)
  select ('13000000-0000-4000-8000-00000000000' || n)::uuid, '11111111-1111-4111-8111-111111111111', 'Tavolo ' || n || ' (demo)', n,
         'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a' from generate_series(1, 3) n;
-- S1 the founder's table, S2 another table, S3 an open table from before M6 (legacy kitchen events).
insert into public.table_session (id, tenant_id, dining_table_id, table_name, covers, opened_by, business_date, created_by, updated_by)
  select ('14000000-0000-4000-8000-00000000000' || n)::uuid, '11111111-1111-4111-8111-111111111111', ('13000000-0000-4000-8000-00000000000' || n)::uuid,
         'Tavolo ' || n || ' (demo)', 2, 'd1000000-0000-4000-8000-00000000000d', '1998-10-24', 'd1000000-0000-4000-8000-00000000000d', 'd1000000-0000-4000-8000-00000000000d'
    from generate_series(1, 3) n;

-- A draft line n of session s, item i, uscita u (as the table owner: the entry path is pgTAP 420's).
create function pg_temp.draft(p_n int, p_s int, p_i int, p_u int) returns void language sql as $$
  insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, uscita, segue, unit_price, vat_rate, price_source, client_updated_at, created_by, updated_by)
  select ('e1000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid, '11111111-1111-4111-8111-111111111111',
         ('14000000-0000-4000-8000-00000000000' || p_s)::uuid, m.id, m.course_default, 1, p_u, p_u >= 2, 10, 10, 'menu', '1998-10-24 19:00+00',
         'd1000000-0000-4000-8000-00000000000d', 'd1000000-0000-4000-8000-00000000000d'
    from public.menu_item m where m.id = ('11000000-0000-4000-8000-00000000000' || p_i)::uuid $$;
create function pg_temp.l(p_n int) returns uuid language sql as $$ select ('e1000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid $$;
create function pg_temp.s(p_s int) returns uuid language sql as $$ select ('14000000-0000-4000-8000-00000000000' || p_s)::uuid $$;
create function pg_temp.as_role(p_auth uuid, p_tenant uuid, p_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_auth, 'role', 'authenticated', 'tenant_id', p_tenant, 'app_role', p_role, 'aal', 'aal1')::text, true) $$;
create temp table res (nm text primary key, j jsonb);
grant all on res to authenticated;
-- Runs a statement returning jsonb as the given user (waiter A unless named); stores the reply under nm; returns 'ok' or "SQLSTATE message".
create function pg_temp.run(p_nm text, stmt text, p_who text default 'waiter') returns text language plpgsql as $$
declare
  v jsonb;
  state text;
  msg text;
begin
  case p_who
    when 'waiter' then perform pg_temp.as_role('d0000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'waiter');
    when 'chef' then perform pg_temp.as_role('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef');
    when 'chefb' then perform pg_temp.as_role('b3000000-0000-4000-8000-0000000000c3', '22222222-2222-4222-8222-222222222222', 'chef');
    when 'owner' then perform pg_temp.as_role('a0000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'owner');
  end case;
  set local role authenticated;
  begin
    execute stmt into v;
  exception when others then
    reset role;
    get stacked diagnostics state = returned_sqlstate, msg = message_text;
    return state || ' ' || msg;
  end;
  reset role;
  insert into res values (p_nm, v) on conflict (nm) do update set j = excluded.j;
  return 'ok';
end
$$;
create function pg_temp.j(p_nm text) returns jsonb language sql as $$ select j from res where nm = p_nm $$;
create function pg_temp.fire(p_s int, p_lines int[]) returns text language sql as $$
  select 'select public.fire_course(''14000000-0000-4000-8000-00000000000' || p_s || ''', jsonb_build_object(''lineIds'', to_jsonb(array['
         || array_to_string(array(select quote_literal(pg_temp.l(n)) || '::uuid' from unnest(p_lines) n), ',') || ']), ''hold'', true))' $$;
create function pg_temp.call(p_s int, p_u int) returns text language sql as $$
  select 'select public.call_uscita(''14000000-0000-4000-8000-00000000000' || p_s || ''', ''{"uscita": ' || p_u || '}''::jsonb)' $$;
create function pg_temp.us(p timestamptz) returns text language sql as $$ select to_char(p at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') $$;
create function pg_temp.board(p_nm text, p_who text default 'chef') returns text language sql as $$ select pg_temp.run(p_nm, 'select public.kitchen_tickets()', p_who) $$;
-- The tickets of session s and uscita u in a stored board, in board order.
create function pg_temp.tk(p_nm text, p_s int, p_u int) returns setof jsonb language sql as $$
  select t from jsonb_array_elements(pg_temp.j(p_nm) -> 'tickets') with ordinality x(t, o)
   where t ->> 'sessionId' = pg_temp.s(p_s)::text and (t ->> 'uscita')::int = p_u order by o $$;
create function pg_temp.keys(p jsonb) returns text language sql as $$ select string_agg(k, ',' order by k collate "C") from jsonb_object_keys(p) k $$;
create function pg_temp.fired(p_n int) returns text language sql as $$ select pg_temp.us(fired_at) from public.order_line where id = pg_temp.l(p_n) $$;
create function pg_temp.called(p_s int, p_u int) returns text language sql as $$
  select pg_temp.us(called_at) from public.uscita_call where table_session_id = pg_temp.s(p_s) and uscita = p_u $$;
create function pg_temp.try(stmt text) returns text language plpgsql as $$
begin
  execute stmt;
  return 'ok';
exception when others then
  return sqlstate;
end
$$;
-- Every object key of a jsonb value, at any depth.
create function pg_temp.all_keys(p jsonb) returns setof text language sql as $$
  with recursive v(x) as (
    select p
    union all
    select c.value from v, lateral (select e.value from jsonb_each(case when jsonb_typeof(v.x) = 'object' then v.x else '{}' end) e
                                    union all
                                    select a.value from jsonb_array_elements(case when jsonb_typeof(v.x) = 'array' then v.x else '[]' end) a) c)
  select distinct k from v, lateral jsonb_object_keys(case when jsonb_typeof(v.x) = 'object' then v.x else '{}' end) k $$;


-- comanda_tickets of the given line numbers, as p_who, stored under nm.
create function pg_temp.ct(p_nm text, p_lines int[], p_who text default 'waiter') returns text language sql as $$
  select pg_temp.run(p_nm, 'select public.comanda_tickets(array['
         || array_to_string(array(select quote_literal(pg_temp.l(n)) || '::uuid' from unnest(p_lines) n), ',') || '])', p_who) $$;
create function pg_temp.n(p_nm text) returns int language sql as $$ select jsonb_array_length(pg_temp.j(p_nm) -> 'tickets') $$;
create function pg_temp.line_names(p jsonb) returns text language sql as $$
  select string_agg(e ->> 'name', ',' order by o) from jsonb_array_elements(p -> 'lines') with ordinality y(e, o) $$;

-- Session 1: the waiter sends uscita 1 (lines 1, 2) and holds uscita 2 (line 3). Session 2: the owner sends uscita 1 (line 5) and holds uscita 2 (line 6).
select pg_temp.draft(1, 1, 2, 1), pg_temp.draft(2, 1, 1, 1), pg_temp.draft(3, 1, 3, 2);
select pg_temp.draft(5, 2, 2, 1), pg_temp.draft(6, 2, 3, 2);
select is(pg_temp.run('send1', pg_temp.fire(1, array[1, 2, 3])), 'ok', 'fixture: the waiter sends session 1');
select is(pg_temp.run('send2', pg_temp.fire(2, array[5, 6]), 'owner'), 'ok', 'fixture: the owner sends session 2');

-- 1. The kitchen's own ticket, for the line asked.
select is(pg_temp.ct('w1', array[1]), 'ok', 'the waiter reads the comanda of a line they sent');
select is(pg_temp.n('w1'), 1, 'one ticket');
select is(pg_temp.line_names(pg_temp.j('w1') -> 'tickets' -> 0), 'Bruschetta (demo),Tagliatelle (demo)', 'the whole ticket, in the kitchen''s order');
select count(*) from (select pg_temp.board('board')) x;
select is(pg_temp.j('w1') -> 'tickets' -> 0, (select t from pg_temp.tk('board', 1, 1) t),
  'byte for byte the ticket the kitchen screen reads (same builder, no second formula)');
select is((select count(*)::int from pg_temp.all_keys(pg_temp.j('w1')) k where k ~* 'cost|price|margin|vat|total|amount|euro'), 0, 'no cost or price key');

-- 2. Held lines are in no ticket until their uscita is called; then the caller may print it.
select is(pg_temp.ct('held', array[3]), 'ok', 'a held line: no error');
select is(pg_temp.n('held'), 0, 'and no ticket yet');
select is(pg_temp.run('call', pg_temp.call(1, 2)), 'ok', 'fixture: the waiter calls uscita 2 of session 1');
select is(pg_temp.ct('called', array[3]), 'ok', 'after the call');
select is((pg_temp.j('called') -> 'tickets' -> 0 ->> 'uscita')::int, 2, 'the called uscita is a ticket');

-- 3. Waiters: only their own tickets.
select is(pg_temp.ct('other', array[5]), '42501 permission denied: a waiter prints only their own comande', 'another person''s ticket: 42501');
select is(pg_temp.ct('mixed', array[1, 5]), 'ok', 'mixed: no error');
select is((select string_agg(t ->> 'sessionId', ',') from jsonb_array_elements(pg_temp.j('mixed') -> 'tickets') t), pg_temp.s(1)::text,
  'mixed: only the waiter''s own ticket');
select is(pg_temp.run('callo', pg_temp.call(2, 2)), 'ok', 'fixture: the waiter calls uscita 2 of the owner''s session');
select is(pg_temp.ct('callw', array[6]), 'ok', 'the waiter who called an uscita may print it');
select is(pg_temp.n('callw'), 1, 'one ticket');

-- 3b. A called uscita can hold lines of several people: the waiter who sent any of its lines may print it, whoever the ticket names.
select pg_temp.draft(7, 3, 3, 2), pg_temp.draft(8, 3, 3, 2);
select is(pg_temp.run('o7', pg_temp.fire(3, array[7]), 'owner'), 'ok', 'fixture: the owner holds a dish for uscita 2 of session 3');
select is(pg_temp.run('w8', pg_temp.fire(3, array[8])), 'ok', 'fixture: the waiter holds another dish for the same uscita');
select is(pg_temp.run('c3', pg_temp.call(3, 2), 'owner'), 'ok', 'fixture: the owner calls it');
select is(pg_temp.ct('shared', array[8]), 'ok', 'the waiter prints the called ticket that holds their dish');
select is(pg_temp.line_names(pg_temp.j('shared') -> 'tickets' -> 0), 'Spezzatino (demo),Spezzatino (demo)', 'the whole ticket, both people''s dishes');

-- 4. Owner and chef read any ticket; another tenant reads nothing.
select is(pg_temp.ct('own', array[1, 5], 'owner'), 'ok', 'owner: ok');
select is(pg_temp.n('own'), 2, 'owner: both tickets');
select is(pg_temp.ct('chef', array[5], 'chef'), 'ok', 'chef: another person''s ticket is fine');
select is(pg_temp.n('chef'), 1, 'chef: one ticket');
select is(pg_temp.ct('b', array[1, 5], 'chefb'), 'ok', 'another tenant: no error');
select is(pg_temp.n('b'), 0, 'another tenant: no ticket (the builder reads the caller''s tenant only)');

-- 5. Closed tickets can be reprinted.
select is(pg_temp.run('close', 'select public.kitchen_set_ticket(''{"sessionId": "' || pg_temp.s(1) || '", "firedAt": "' || pg_temp.fired(1)
  || '", "uscita": 1, "closed": true}''::jsonb)', 'chef'), 'ok', 'fixture: the chef closes the ticket');
select is(pg_temp.ct('closed', array[1]), 'ok', 'a closed ticket');
select isnt(pg_temp.j('closed') -> 'tickets' -> 0 -> 'closedAt', 'null'::jsonb, 'is still printable, as closed');

-- 6. Input and roles.
select is(pg_temp.run('none', 'select public.comanda_tickets(array[]::uuid[])'), '22023 invalid_request', 'no id: 22023');
select is(pg_temp.run('many', 'select public.comanda_tickets(array(select gen_random_uuid() from generate_series(1, 51)))'), '22023 invalid_request', '51 ids: 22023');
select is(pg_temp.run('nul', 'select public.comanda_tickets(array[null]::uuid[])'), '22023 invalid_request', 'a null id: 22023');
select is(pg_temp.run('unk', 'select public.comanda_tickets(array[gen_random_uuid()])'), 'ok', 'an unknown id');
select is(pg_temp.n('unk'), 0, 'gives no ticket');
select set_config('request.jwt.claims', '{"role": "authenticated"}', true);
set local role authenticated;
select is(pg_temp.try('select public.comanda_tickets(array[gen_random_uuid()])'), '42501', 'no tenant: 42501');
reset role;
select is((select proconfig from pg_proc where oid = 'public.comanda_tickets(uuid[])'::regprocedure), array['search_path=""'], 'search_path pinned');
select is(has_function_privilege('anon', 'public.comanda_tickets(uuid[])', 'execute'), false, 'anon cannot execute');

select * from finish();
rollback;
