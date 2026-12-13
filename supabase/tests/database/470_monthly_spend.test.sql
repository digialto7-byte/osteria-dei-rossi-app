-- «Spesa del mese» (20261213100000_monthly_spend.sql): one owner/admin report per month = purchases (approved invoices' live stock lines,
-- net of credits, with their pro rata share of the invoice-level charges, by ingredient.stock_group plus «Da assegnare») + fixed costs
-- (exactly public.fixed_cost_months for that month). The shared helper app.invoice_line_allocations gives each live line its allocated net,
-- and app.fixed_cost_centres reads it (467 passes unchanged). Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
set local timezone = 'UTC';
select plan(27);

insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test'),
  ('d0000000-0000-4000-8000-00000000000d', 'admin-a@example.test'),
  ('c0000000-0000-4000-8000-00000000000c', 'chef-a@example.test'),
  ('b0000000-0000-4000-8000-00000000000b', 'waiter-a@example.test'),
  ('a0000000-0000-4000-8000-0000000000b0', 'owner-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000001');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo'),
  ('d1000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'd0000000-0000-4000-8000-00000000000d', 'admin', 'Admin Demo'),
  ('c1000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'c0000000-0000-4000-8000-00000000000c', 'chef', 'Chef Demo'),
  ('b1000000-0000-4000-8000-00000000000b', '11111111-1111-4111-8111-111111111111', 'b0000000-0000-4000-8000-00000000000b', 'waiter', 'Cameriere Demo'),
  ('a1000000-0000-4000-8000-0000000000b0', '22222222-2222-4222-8222-222222222222', 'a0000000-0000-4000-8000-0000000000b0', 'owner', 'Titolare Demo B');
insert into public.cost_centre (id, tenant_id, name, counts_as_fixed, created_by) values
  ('cc000000-0000-4000-8000-0000000000c1', '11111111-1111-4111-8111-111111111111', 'Consulenze', true, 'a1000000-0000-4000-8000-00000000000a'),
  ('cc000000-0000-4000-8000-0000000000c9', '11111111-1111-4111-8111-111111111111', 'Investimenti', false, 'a1000000-0000-4000-8000-00000000000a');
insert into public.ingredient (id, tenant_id, name, base_unit, allergens, stock_group) values
  ('ee000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'Manzo (demo)', 'kg', '{}', 'carne_pesce'),
  ('ee000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'Senza gruppo (demo)', 'kg', '{}', null),
  ('ee000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'Mozzarella (demo)', 'kg', '{}', 'latticini'),
  ('ee000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', 'Farina (demo)', 'kg', '{}', 'dispensa'),
  ('ee000000-0000-4000-8000-000000000005', '11111111-1111-4111-8111-111111111111', 'Cioccolato (demo)', 'kg', '{}', 'dolci'),
  ('ee000000-0000-4000-8000-000000000006', '11111111-1111-4111-8111-111111111111', 'Acqua (demo)', 'l', '{}', 'bevande'),
  ('ee000000-0000-4000-8000-0000000000b1', '22222222-2222-4222-8222-222222222222', 'Manzo B (demo)', 'kg', '{}', 'carne_pesce');
insert into public.fixed_cost_period (tenant_id, month, rent, labour, utilities, created_by) values
  ('11111111-1111-4111-8111-111111111111', '2000-01-01', 1000.00, 0, 0, 'a1000000-0000-4000-8000-00000000000a');

create function pg_temp.inv(p_n int, p_tenant uuid, p_status text, p_date date, p_net numeric, p_competence date default null)
  returns void language sql as $$
  insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, invoice_date, net_total, competence_month)
  values (('e0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid, p_tenant,
          p_tenant || '/2000/e0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0') || '.pdf', 'application/pdf', 2048,
          p_status::public.invoice_status, p_date, p_net, p_competence)
$$;
-- p_what: an ingredient uuid suffix (stock, mapped), 'unmapped' (stock, no ingredient) or a centre 'C'/'X' (non-stock).
create function pg_temp.line(p_n int, p_tenant uuid, p_pos int, p_amount numeric, p_what text, p_qty numeric default 1,
                             p_credit numeric default 0) returns void language sql as $$
  insert into public.invoice_line (tenant_id, invoice_id, position, raw_description, qty, line_amount, is_stock, ingredient_id,
                                   mapping_source, cost_centre_id, credit_qty, field_confidence, extracted)
  values (p_tenant, ('e0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid, p_pos, 'Riga demo', p_qty, p_amount,
          p_what not in ('C', 'X'),
          case when p_what not in ('C', 'X', 'unmapped') then ('ee000000-0000-4000-8000-0000000000' || p_what)::uuid end,
          case when p_what not in ('C', 'X', 'unmapped') then 'manual' end,
          case p_what when 'C' then 'cc000000-0000-4000-8000-0000000000c1'::uuid when 'X' then 'cc000000-0000-4000-8000-0000000000c9'::uuid end,
          p_credit, '{}', '{}')
$$;
create function pg_temp.act_as(auth_id uuid, tenant uuid, app_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object(
    'sub', auth_id, 'role', 'authenticated', 'tenant_id', tenant, 'app_role', app_role, 'aal', case app_role when 'admin' then 'aal2' else 'aal1' end)::text, true)
$$;
grant execute on function pg_temp.act_as(uuid, uuid, text) to authenticated, anon;

-- January 2000, tenant A.
-- 1: mixed, Σ lines 200 on net 216 (factor 1.08): beef 100, no-group 50, unmapped 30, Consulenze 20.
select pg_temp.inv(1, '11111111-1111-4111-8111-111111111111', 'approved', '2000-01-10', 216.00);
select pg_temp.line(1, '11111111-1111-4111-8111-111111111111', 1, 100.00, '01');
select pg_temp.line(1, '11111111-1111-4111-8111-111111111111', 2, 50.00, '02');
select pg_temp.line(1, '11111111-1111-4111-8111-111111111111', 3, 30.00, 'unmapped');
select pg_temp.line(1, '11111111-1111-4111-8111-111111111111', 4, 20.00, 'C');
-- 2: last day of the month; mozzarella 40 with a quarter credited (30), Investimenti 10 (not counted as fixed).
select pg_temp.inv(2, '11111111-1111-4111-8111-111111111111', 'approved', '2000-01-31', 50.00);
select pg_temp.line(2, '11111111-1111-4111-8111-111111111111', 1, 40.00, '03', 4, 1);
select pg_temp.line(2, '11111111-1111-4111-8111-111111111111', 2, 10.00, 'X');
-- 3: in review: not counted.
select pg_temp.inv(3, '11111111-1111-4111-8111-111111111111', 'review', '2000-01-12', 500.00);
select pg_temp.line(3, '11111111-1111-4111-8111-111111111111', 1, 500.00, '01');
-- 4: first day of February: February.
select pg_temp.inv(4, '11111111-1111-4111-8111-111111111111', 'approved', '2000-02-01', 70.00);
select pg_temp.line(4, '11111111-1111-4111-8111-111111111111', 1, 70.00, '04');
-- 5: dated December 1999, competence January: January.
select pg_temp.inv(5, '11111111-1111-4111-8111-111111111111', 'approved', '1999-12-31', 5.00, '2000-01-01');
select pg_temp.line(5, '11111111-1111-4111-8111-111111111111', 1, 5.00, '05');
-- 6: dated January, competence February: February.
select pg_temp.inv(6, '11111111-1111-4111-8111-111111111111', 'approved', '2000-01-15', 9.00, '2000-02-01');
select pg_temp.line(6, '11111111-1111-4111-8111-111111111111', 1, 9.00, '06');
-- 7: tenant B, January.
select pg_temp.inv(7, '22222222-2222-4222-8222-222222222222', 'approved', '2000-01-10', 999.00);
select pg_temp.line(7, '22222222-2222-4222-8222-222222222222', 1, 999.00, 'b1');
-- 8: March, net_total null (no allocation, no division): the stock line counts as it is.
select pg_temp.inv(8, '11111111-1111-4111-8111-111111111111', 'approved', '2000-03-05', null);
select pg_temp.line(8, '11111111-1111-4111-8111-111111111111', 1, 12.34, '01');

-- The shared helper: every live line's allocated net; an invoice's shares sum to its net_total.
select is((select sum(a.net_eur) from app.invoice_line_allocations('11111111-1111-4111-8111-111111111111', '2000-01-01') a
            where a.invoice_id = 'e0000000-0000-4000-8000-000000000001'), 216.00::numeric,
          'pro rata: stock share + non-stock share = net_total');
select is((select count(*)::int from app.invoice_line_allocations('11111111-1111-4111-8111-111111111111', '2000-01-01') a
            where a.invoice_id = 'e0000000-0000-4000-8000-000000000003'), 0, 'an invoice in review has no allocation');
select is((select not prosecdef and provolatile = 's' and proconfig = array['search_path=""'] from pg_proc
            where oid = 'app.invoice_line_allocations(uuid,date)'::regprocedure), true, 'helper: stable, invoker, empty search_path');
select is(has_function_privilege('authenticated', 'app.invoice_line_allocations(uuid,date)', 'execute')
          or has_function_privilege('anon', 'app.invoice_line_allocations(uuid,date)', 'execute')
          or has_function_privilege('service_role', 'app.invoice_line_allocations(uuid,date)', 'execute'), false,
          'helper: no execute for any API role');
select is((select string_agg(x.name || ' ' || round(x.net_eur, 2), ', ' order by x.name)
             from app.fixed_cost_centres('11111111-1111-4111-8111-111111111111', '2000-01-01') x), 'Consulenze 21.60',
          'fixed_cost_centres through the helper: only the counted centre, with its share');

-- The RPC's shape.
select is((select prosecdef and provolatile = 's' and proconfig = array['search_path=""'] from pg_proc
            where oid = 'public.monthly_spend(date)'::regprocedure), true, 'monthly_spend: stable definer, empty search_path');
select ok(has_function_privilege('authenticated', 'public.monthly_spend(date)', 'execute')
          and not has_function_privilege('anon', 'public.monthly_spend(date)', 'execute')
          and (select proacl::text !~ '[{,]=X/' from pg_proc where oid = 'public.monthly_spend(date)'::regprocedure),
          'monthly_spend: authenticated only, nothing for anon or PUBLIC');

-- Roles: owner and admin; chef, waiter and anon refused before anything else.
set local role authenticated;
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef');
select throws_ok($$select public.monthly_spend('2000-01-01')$$, '42501', null, 'the chef is refused');
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b', '11111111-1111-4111-8111-111111111111', 'waiter');
select throws_ok($$select public.monthly_spend('2000-01-01')$$, '42501', null, 'the waiter is refused');
select throws_ok($$select public.monthly_spend(null)$$, '42501', null, 'the waiter is refused even on a bad month (role first)');
reset role;
set local role anon;
select throws_ok($$select public.monthly_spend('2000-01-01')$$, '42501', null, 'anon cannot execute it');
reset role;

set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'owner');
select throws_ok($$select public.monthly_spend('2000-01-15')$$, 'P0001', 'monthly_spend_month_invalid', 'not a first day: refused');
select throws_ok($$select public.monthly_spend(null)$$, 'P0001', 'monthly_spend_month_invalid', 'no month: refused');

create temp table jan on commit drop as select public.monthly_spend('2000-01-01') as doc;
create temp table feb on commit drop as select public.monthly_spend('2000-02-01') as doc;
create temp table fcm on commit drop as select public.fixed_cost_months('2000-01-01', '2000-02-01') as doc;

select is((select string_agg(g ->> 'key' || ' ' || (g ->> 'eur'), ', ' order by o) from jan, jsonb_array_elements(doc -> 'purchases' -> 'groups') with ordinality e (g, o)),
          'carne_pesce 108.00, latticini 30.00, ortofrutta 0.00, dispensa 0.00, dolci 5.00, bevande 0.00, vino_alcolici 0.00, altro 0.00, unassigned 86.40',
          'January by group: every group present; the no-group and the unmapped lines are «Da assegnare»; credit and charge applied; competence moves invoice 5 in');
select is((select (doc -> 'purchases' ->> 'eur')::numeric from jan), 229.40, 'January purchases');
select is((select (doc -> 'fixed' ->> 'totalEur')::numeric from jan), 1021.60, 'January fixed costs: 21.60 from invoices + 1000 typed');
select is((select (doc ->> 'totalEur')::numeric from jan), 1251.00, 'January total = purchases + fixed costs');
select is((select (doc ->> 'notCountedEur')::numeric from jan), 10.00, 'the line in a centre not counted as fixed is reported apart');
select is((select doc ->> 'month' from jan), '2000-01-01', 'the month is echoed');

select is((select string_agg(g ->> 'key' || ' ' || (g ->> 'eur'), ', ' order by o) from feb, jsonb_array_elements(doc -> 'purchases' -> 'groups') with ordinality e (g, o)
            where (g ->> 'eur')::numeric <> 0),
          'dispensa 70.00, bevande 9.00', 'February: the first-day invoice and the competence-moved invoice');
select is((select (doc ->> 'totalEur')::numeric from feb), 1079.00, 'February total (the typed figures stay in force)');
select is((select (doc ->> 'notCountedEur')::numeric from feb), 0::numeric, 'February: nothing apart');
select is((public.monthly_spend('2000-03-01') -> 'purchases' ->> 'eur')::numeric, 12.34, 'net_total null: the stock line counts as it is');

-- Parity with the Costi fissi card, to the cent.
select is((select doc -> 'fixed' from jan), (select doc -> 1 from fcm), 'January fixed block = fixed_cost_months');
select is((select doc -> 'fixed' from feb), (select doc -> 0 from fcm), 'February fixed block = fixed_cost_months');

-- The admin reads it too; tenant B sees only its own invoice.
select pg_temp.act_as('d0000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'admin');
select is((public.monthly_spend('2000-01-01') ->> 'totalEur')::numeric, 1251.00, 'the admin reads the same');
select pg_temp.act_as('a0000000-0000-4000-8000-0000000000b0', '22222222-2222-4222-8222-222222222222', 'owner');
select is((public.monthly_spend('2000-01-01') ->> 'totalEur')::numeric, 999.00, 'tenant B: only its own purchases');
reset role;

select * from finish();
rollback;
