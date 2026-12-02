-- Reservations board (founder 2026-12-02): public.reservation_board(), the room's tables and groups for the board view, readable by owner, admin and waiter (names, positions,
-- membership; no seats, no settings). Pins: security definer, empty search_path, execute for authenticated only; the role gate first (the chef and a signed-out role get 42501); only the
-- session's tenant; inactive tables, inactive groups and members on an inactive table are left out; the exact keys. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test'),
  ('b0000000-0000-4000-8000-00000000000b', 'owner-b@example.test'),
  ('c0000000-0000-4000-8000-00000000000c', 'chef-a@example.test'),
  ('d0000000-0000-4000-8000-00000000000d', 'waiter-a@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT11111111115');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo'),
  ('b1000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222', 'b0000000-0000-4000-8000-00000000000b', 'owner', 'Titolare B Demo'),
  ('c1000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'c0000000-0000-4000-8000-00000000000c', 'chef', 'Chef Demo'),
  ('d1000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'd0000000-0000-4000-8000-00000000000d', 'waiter', 'Cameriere Demo');
-- Tenant A: T1, T2 active, T3 inactive. Group G1 (active) holds T1, T2, T3; group G2 is inactive. Tenant B: one table and one group.
insert into public.dining_table (id, tenant_id, name, position, is_active, created_by, updated_by) values
  ('13000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'Tavolo 1 (demo)', 1, true, 'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a'),
  ('13000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'Tavolo 2 (demo)', 2, true, 'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a'),
  ('13000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'Tavolo 3 (demo)', 3, false, 'a1000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-00000000000a'),
  ('23000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'Tavolo B (demo)', 1, true, 'b1000000-0000-4000-8000-00000000000b', 'b1000000-0000-4000-8000-00000000000b');
insert into public.table_group (id, tenant_id, name, seats, is_active, created_by, deactivated_at, deactivated_by) values
  ('14000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'Sala (demo)', 8, true, 'a1000000-0000-4000-8000-00000000000a', null, null),
  ('14000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'Vecchio (demo)', 4, false, 'a1000000-0000-4000-8000-00000000000a', now(), 'a1000000-0000-4000-8000-00000000000a'),
  ('24000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'Gruppo B (demo)', 4, true, 'b1000000-0000-4000-8000-00000000000b', null, null);
insert into public.table_group_member (tenant_id, table_group_id, dining_table_id) values
  ('11111111-1111-4111-8111-111111111111', '14000000-0000-4000-8000-000000000001', '13000000-0000-4000-8000-000000000001'),
  ('11111111-1111-4111-8111-111111111111', '14000000-0000-4000-8000-000000000001', '13000000-0000-4000-8000-000000000002'),
  ('11111111-1111-4111-8111-111111111111', '14000000-0000-4000-8000-000000000001', '13000000-0000-4000-8000-000000000003'),
  ('11111111-1111-4111-8111-111111111111', '14000000-0000-4000-8000-000000000002', '13000000-0000-4000-8000-000000000001'),
  ('22222222-2222-4222-8222-222222222222', '24000000-0000-4000-8000-000000000001', '23000000-0000-4000-8000-000000000001');

create function pg_temp.act_as(p_who text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub',
    case p_who when 'owner' then 'a0000000-0000-4000-8000-00000000000a' when 'chef' then 'c0000000-0000-4000-8000-00000000000c'
               when 'ownerb' then 'b0000000-0000-4000-8000-00000000000b' else 'd0000000-0000-4000-8000-00000000000d' end, 'role', 'authenticated',
    'tenant_id', case when p_who = 'ownerb' then '22222222-2222-4222-8222-222222222222' else '11111111-1111-4111-8111-111111111111' end,
    'app_role', case when p_who = 'ownerb' then 'owner' else p_who end, 'aal', 'aal1')::text, true) $$;
create function pg_temp.board(p_role text default 'authenticated') returns jsonb language plpgsql as $$
declare r jsonb;
begin
  execute format('set local role %I', p_role);
  select public.reservation_board() into r;
  reset role;
  return r;
exception when others then
  reset role;
  raise;
end $$;
create function pg_temp.err(p_role text) returns text language plpgsql as $$
declare
  state text;
begin
  perform pg_temp.board(p_role);
  return 'ok';
exception when others then
  get stacked diagnostics state = returned_sqlstate;
  return state;
end $$;

-- 1. Pins ---------------------------------------------------------------------------------------------------------------------------------------
select is((select p.prosecdef from pg_proc p where p.oid = 'public.reservation_board()'::regprocedure), true, 'reservation_board is security definer');
select is((select p.proconfig from pg_proc p where p.oid = 'public.reservation_board()'::regprocedure), array['search_path=""'], 'with an empty search_path');
select ok(has_function_privilege('authenticated', 'public.reservation_board()', 'execute'), 'authenticated may execute it');
select ok(not has_function_privilege('anon', 'public.reservation_board()', 'execute') and not has_function_privilege('service_role', 'public.reservation_board()', 'execute'),
          'anon and service_role may not');

-- 2. The role gate comes first ---------------------------------------------------------------------------------------------------------------------
select pg_temp.act_as('chef');
select is(pg_temp.err('authenticated'), '42501', 'the chef is refused with 42501');
select pg_temp.act_as('owner');
select is(pg_temp.err('anon'), '42501', 'anon is refused at the grant');

-- 3. What the owner and the waiter read: tenant A only, active tables and groups only, members on an inactive table left out, names and positions only ---------
select pg_temp.act_as('owner');
select is((select jsonb_agg(t ->> 'name' order by t ->> 'name') from jsonb_array_elements(pg_temp.board() -> 'tables') t),
          '["Tavolo 1 (demo)", "Tavolo 2 (demo)"]'::jsonb, 'the owner reads the two active tables of tenant A, not the inactive one and not tenant B''s');
select is((select jsonb_agg(g ->> 'name') from jsonb_array_elements(pg_temp.board() -> 'groups') g), '["Sala (demo)"]'::jsonb,
          'only the active group of tenant A');
select is(pg_temp.board() -> 'groups' -> 0 -> 'tableIds', '["13000000-0000-4000-8000-000000000001", "13000000-0000-4000-8000-000000000002"]'::jsonb,
          'its members are the two active tables: the inactive table is left out');
select is((select array_agg(k order by k) from jsonb_object_keys(pg_temp.board() -> 'tables' -> 0) k), array['id', 'name', 'position'],
          'a table has id, name and position and no seats');
select pg_temp.act_as('waiter');
select is(pg_temp.board() -> 'tables' -> 0 ->> 'name', 'Tavolo 1 (demo)', 'the waiter reads the same room');

-- 4. Tenant B reads its own ------------------------------------------------------------------------------------------------------------------------
select pg_temp.act_as('ownerb');
select is(pg_temp.board() -> 'tables' -> 0 ->> 'name', 'Tavolo B (demo)', 'tenant B reads only its own table');
select is((select jsonb_array_length(pg_temp.board() -> 'tables')), 1, 'and nothing of tenant A');

select * from finish();
rollback;
