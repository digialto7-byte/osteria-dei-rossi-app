-- Invoice-level charges in the fixed costs (founder decision 2026-12-05, 20261209102000_fixed_cost_invoice_charges.sql): an approved
-- invoice's fixed cost is its full taxable amount (net_total), charges that are not lines (the 4% rivalsa INPS) included. The residual
-- net_total − Σ live line_amount is allocated pro rata to the live lines; only the non-stock lines' share counts. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
set local timezone = 'UTC';
select plan(14);

insert into auth.users (id, email) values ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test');
insert into public.tenant (id, name, vat_number) values ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo');
insert into public.cost_centre (id, tenant_id, name, created_by) values
  ('cc000000-0000-4000-8000-0000000000c1', '11111111-1111-4111-8111-111111111111', 'Consulenze', 'a1000000-0000-4000-8000-00000000000a'),
  ('cc000000-0000-4000-8000-0000000000c2', '11111111-1111-4111-8111-111111111111', 'Gas', 'a1000000-0000-4000-8000-00000000000a');

-- One approved invoice per month (2000-01 .. 2000-10), so each case reads its own month.
create function pg_temp.inv(p_n int, p_net numeric) returns uuid language sql as $$
  insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, invoice_date, net_total)
  values (('e0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid, '11111111-1111-4111-8111-111111111111',
          '11111111-1111-4111-8111-111111111111/2000/e0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0') || '.pdf', 'application/pdf', 2048, 'approved',
          make_date(2000, p_n, 10), p_net)
  returning id
$$;
create function pg_temp.line(p_n int, p_pos int, p_amount numeric, p_stock boolean, p_centre text, p_qty numeric default 1,
                             p_credit numeric default 0) returns void language sql as $$
  insert into public.invoice_line (tenant_id, invoice_id, position, raw_description, qty, line_amount, is_stock, cost_centre_id,
                                   credit_qty, field_confidence, extracted)
  values ('11111111-1111-4111-8111-111111111111', ('e0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid, p_pos,
          'Riga demo', p_qty, p_amount, p_stock,
          case p_centre when 'C' then 'cc000000-0000-4000-8000-0000000000c1'::uuid when 'G' then 'cc000000-0000-4000-8000-0000000000c2'::uuid end,
          p_credit, '{}', '{}')
$$;
-- A month's centres as «name net» pairs, rounded per centre to cents (as fixed_cost_months does).
create function pg_temp.centres(p_month int) returns text language sql as $$
  select string_agg(x.name || ' ' || round(x.net_eur, 2), ', ' order by x.name)
    from app.fixed_cost_centres('11111111-1111-4111-8111-111111111111', make_date(2000, p_month, 1)) x
$$;

-- 1: CHERICI-like: one non-stock line 769.23, net_total 800.00 (the 4% rivalsa is not a line).
select pg_temp.inv(1, 800.00);
select pg_temp.line(1, 1, 769.23, false, 'C');
-- 2: residual 0.
select pg_temp.inv(2, 100.00);
select pg_temp.line(2, 1, 100.00, false, 'C');
-- 3: net_total null: no residual.
select pg_temp.inv(3, null);
select pg_temp.line(3, 1, 50.00, false, 'C');
-- 4: Σ lines = 0: no allocation, no division by zero.
select pg_temp.inv(4, 10.00);
select pg_temp.line(4, 1, 0, false, 'C');
-- 5: negative residual (a discount at the bottom).
select pg_temp.inv(5, 90.00);
select pg_temp.line(5, 1, 100.00, false, 'C');
-- 6: mixed: stock 100 + non-stock 100, net 208: only the non-stock half of the 8 counts.
select pg_temp.inv(6, 208.00);
select pg_temp.line(6, 1, 100.00, true, null);
select pg_temp.line(6, 2, 100.00, false, 'C');
-- 7: a credited quarter (short delivery): the line counts net of the credit, its share of the charge too.
select pg_temp.inv(7, 104.00);
select pg_temp.line(7, 1, 100.00, false, 'C', 4, 1);
-- 8: three lines of 3 on net 10: per line 3.33 × 3 = 9.99; rounded per centre at the end: 10.00.
select pg_temp.inv(8, 10.00);
select pg_temp.line(8, 1, 3.00, false, 'C');
select pg_temp.line(8, 2, 3.00, false, 'C');
select pg_temp.line(8, 3, 3.00, false, 'C');
-- 9: two centres share the charge pro rata: 100 + 200 on net 330.
select pg_temp.inv(9, 330.00);
select pg_temp.line(9, 1, 100.00, false, 'C');
select pg_temp.line(9, 2, 200.00, false, 'G');
-- 10: a split line: the parent (split_at) and the superseded child are not in the denominator; live 20 + 40 on net 63.
select pg_temp.inv(10, 63.00);
insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, line_amount, is_stock, cost_centre_id, credit_qty, field_confidence, extracted, split_at) values
  ('15000000-0000-4000-8000-0000000000a0', '11111111-1111-4111-8111-111111111111', 'e0000000-0000-4000-8000-000000000010', 1, 'Gas (demo)', 1, 60.00, false, 'cc000000-0000-4000-8000-0000000000c2', 0, '{}', '{}', now());
insert into public.invoice_line (tenant_id, invoice_id, position, sub_position, parent_line_id, raw_description, qty, line_amount, is_stock, cost_centre_id, credit_qty, field_confidence, extracted, superseded_at) values
  ('11111111-1111-4111-8111-111111111111', 'e0000000-0000-4000-8000-000000000010', 1, 1, '15000000-0000-4000-8000-0000000000a0', 'Gas quota 1 (demo)', 1, 20.00, false, 'cc000000-0000-4000-8000-0000000000c2', 0, '{}', '{}', null),
  ('11111111-1111-4111-8111-111111111111', 'e0000000-0000-4000-8000-000000000010', 1, 2, '15000000-0000-4000-8000-0000000000a0', 'Gas quota 2, sostituita (demo)', 1, 40.00, false, 'cc000000-0000-4000-8000-0000000000c2', 0, '{}', '{}', now()),
  ('11111111-1111-4111-8111-111111111111', 'e0000000-0000-4000-8000-000000000010', 1, 3, '15000000-0000-4000-8000-0000000000a0', 'Gas quota 2 (demo)', 1, 40.00, false, 'cc000000-0000-4000-8000-0000000000c2', 0, '{}', '{}', null);

select is(pg_temp.centres(1), 'Consulenze 800.00', 'CHERICI-like: 769.23 line on net 800 counts 800.00');
select is(pg_temp.centres(2), 'Consulenze 100.00', 'residual 0: unchanged');
select is(pg_temp.centres(3), 'Consulenze 50.00', 'net_total null: no residual');
select is(pg_temp.centres(4), 'Consulenze 0.00', 'Σ lines 0: no allocation, no division by zero');
select is(pg_temp.centres(5), 'Consulenze 90.00', 'negative residual: allocated the same way');
select is(pg_temp.centres(6), 'Consulenze 104.00', 'mixed invoice: only the non-stock share of the charge');
select is(pg_temp.centres(7), 'Consulenze 78.00', 'credited quarter: 75 net of credit plus its share (3)');
select is(pg_temp.centres(8), 'Consulenze 10.00', 'rounded per centre at the end, not per line');
select is(pg_temp.centres(9), 'Consulenze 110.00, Gas 220.00', 'two centres: the charge pro rata');
select is(pg_temp.centres(10), 'Gas 63.00', 'split line: only the live lines in the allocation');

-- The readers see the full taxable amount.
select is((select monthly_total from app.fixed_cost_at('11111111-1111-4111-8111-111111111111', '2000-01-20')), 800.00::numeric,
          'fixed_cost_at counts the CHERICI-like invoice at 800');
set local role authenticated;
select set_config('request.jwt.claims', json_build_object('sub', 'a0000000-0000-4000-8000-00000000000a', 'role', 'authenticated',
  'tenant_id', '11111111-1111-4111-8111-111111111111', 'app_role', 'owner', 'aal', 'aal1')::text, true);
select is((public.fixed_cost_months('2000-01-01', '2000-01-01') -> 0 ->> 'fromInvoicesEur')::numeric, 800.00,
          'fixed_cost_months: 800.00 from invoices');
reset role;

-- Same signature, settings and grants as 20261209101900.
select is((select not prosecdef and provolatile = 's' and proconfig = array['search_path=""'] from pg_proc
            where oid = 'app.fixed_cost_centres(uuid,date)'::regprocedure), true,
          'fixed_cost_centres: stable, invoker, empty search_path');
select is(has_function_privilege('authenticated', 'app.fixed_cost_centres(uuid,date)', 'execute')
          or has_function_privilege('anon', 'app.fixed_cost_centres(uuid,date)', 'execute'), false,
          'fixed_cost_centres: no execute for authenticated or anon');

select * from finish();
rollback;
