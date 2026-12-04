-- Fixed costs from the cost centres (founder, December 2026, 20261209101900_fixed_costs_by_cost_centre.sql). Re-written on purpose: the
-- manual link of 20261209100100 (public.set_invoice_fixed_cost, public.invoice_fixed_cost) is retired, so its assertions went with it.
-- Covers public.fixed_cost_months, app.fixed_cost_at, cost_centre.counts_as_fixed and the retired ledger. Owner and admin only; lean:
-- roles, RLS and one happy path. Fake data only; amounts are invented.
begin;
create extension if not exists pgtap with schema extensions;
set local timezone = 'UTC';
select plan(22);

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
insert into public.cost_centre (id, tenant_id, name, created_by) values
  ('cc000000-0000-4000-8000-0000000000c1', '11111111-1111-4111-8111-111111111111', 'Energia', 'a1000000-0000-4000-8000-00000000000a'),
  ('cc000000-0000-4000-8000-0000000000c2', '11111111-1111-4111-8111-111111111111', 'Pulizie', 'a1000000-0000-4000-8000-00000000000a');
-- e1: an approved electricity bill (one non-stock line, 100), e2: an approved mixed invoice (stock 80 + cleaning 40 with a quarter
-- credited), e3: an invoice still in review (energy 50), e4: an approved energy bill of October (70).
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, invoice_date, net_total) values
  ('e1000000-0000-4000-8000-0000000000e1', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/1998/e1000000-0000-4000-8000-0000000000e1.pdf', 'application/pdf', 2048, 'approved', '1998-11-10', 100.00),
  ('e2000000-0000-4000-8000-0000000000e2', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/1998/e2000000-0000-4000-8000-0000000000e2.pdf', 'application/pdf', 2048, 'approved', '1998-11-12', 120.00),
  ('e3000000-0000-4000-8000-0000000000e3', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/1998/e3000000-0000-4000-8000-0000000000e3.pdf', 'application/pdf', 2048, 'review', '1998-11-14', 50.00),
  ('e4000000-0000-4000-8000-0000000000e4', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/1998/e4000000-0000-4000-8000-0000000000e4.pdf', 'application/pdf', 2048, 'approved', '1998-10-05', 70.00),
  ('e5000000-0000-4000-8000-0000000000e5', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/1998/e5000000-0000-4000-8000-0000000000e5.pdf', 'application/pdf', 2048, 'approved', '1998-11-20', 60.00);
insert into public.invoice_line (tenant_id, invoice_id, position, raw_description, qty, line_amount, is_stock, cost_centre_id, credit_qty, field_confidence, extracted) values
  ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', 1, 'Energia elettrica (demo)', 1, 100.00, false, 'cc000000-0000-4000-8000-0000000000c1', 0, '{}', '{}'),
  ('11111111-1111-4111-8111-111111111111', 'e2000000-0000-4000-8000-0000000000e2', 1, 'Farina (demo)', 1, 80.00, true, null, 0, '{}', '{}'),
  ('11111111-1111-4111-8111-111111111111', 'e2000000-0000-4000-8000-0000000000e2', 2, 'Detersivo (demo)', 4, 40.00, false, 'cc000000-0000-4000-8000-0000000000c2', 1, '{}', '{}'),
  ('11111111-1111-4111-8111-111111111111', 'e3000000-0000-4000-8000-0000000000e3', 1, 'Energia elettrica (demo)', 1, 50.00, false, 'cc000000-0000-4000-8000-0000000000c1', 0, '{}', '{}'),
  ('11111111-1111-4111-8111-111111111111', 'e4000000-0000-4000-8000-0000000000e4', 1, 'Energia elettrica (demo)', 1, 70.00, false, 'cc000000-0000-4000-8000-0000000000c1', 0, '{}', '{}');
-- e5: an approved November energy bill whose one line (60) was split: the parent (split_at set) and a superseded child (40) are not
-- live; the two live children (20 + 40) are. Counting the parent or the superseded child would add 60 or 40 more.
insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, line_amount, is_stock, cost_centre_id, credit_qty, field_confidence, extracted, split_at) values
  ('15000000-0000-4000-8000-0000000000a0', '11111111-1111-4111-8111-111111111111', 'e5000000-0000-4000-8000-0000000000e5', 1, 'Energia elettrica (demo)', 1, 60.00, false, 'cc000000-0000-4000-8000-0000000000c1', 0, '{}', '{}', now());
insert into public.invoice_line (tenant_id, invoice_id, position, sub_position, parent_line_id, raw_description, qty, line_amount, is_stock, cost_centre_id, credit_qty, field_confidence, extracted, superseded_at) values
  ('11111111-1111-4111-8111-111111111111', 'e5000000-0000-4000-8000-0000000000e5', 1, 1, '15000000-0000-4000-8000-0000000000a0', 'Energia quota 1 (demo)', 1, 20.00, false, 'cc000000-0000-4000-8000-0000000000c1', 0, '{}', '{}', null),
  ('11111111-1111-4111-8111-111111111111', 'e5000000-0000-4000-8000-0000000000e5', 1, 2, '15000000-0000-4000-8000-0000000000a0', 'Energia quota 2, sostituita (demo)', 1, 40.00, false, 'cc000000-0000-4000-8000-0000000000c1', 0, '{}', '{}', now()),
  ('11111111-1111-4111-8111-111111111111', 'e5000000-0000-4000-8000-0000000000e5', 1, 3, '15000000-0000-4000-8000-0000000000a0', 'Energia quota 2 (demo)', 1, 40.00, false, 'cc000000-0000-4000-8000-0000000000c1', 0, '{}', '{}', null);
-- Typed figures of October, in force in November too: rent 1 000, labour 0, utilities 50.
insert into public.fixed_cost_period (tenant_id, month, rent, labour, utilities, created_by)
  values ('11111111-1111-4111-8111-111111111111', '1998-10-01', 1000, 0, 50, 'a1000000-0000-4000-8000-00000000000a');

create function pg_temp.act_as(p_auth text, p_tenant text, p_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_auth, 'role', 'authenticated', 'tenant_id', p_tenant, 'app_role', p_role,
    'aal', case when p_role = 'admin' then 'aal2' else 'aal1' end)::text, true)
$$;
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
-- November's centres as «name net» pairs.
create function pg_temp.nov_centres() returns text language sql as $$
  select string_agg((c ->> 'name') || ' ' || (c ->> 'netEur'), ', ')
    from jsonb_array_elements(public.fixed_cost_months('1998-11-01', '1998-11-01') -> 0 -> 'centres') c
$$;
create function pg_temp.nov(p_key text) returns text language sql as $$
  select public.fixed_cost_months('1998-11-01', '1998-11-01') -> 0 ->> p_key
$$;
grant execute on function pg_temp.act_as(text, text, text), pg_temp.err(text), pg_temp.nov_centres(), pg_temp.nov(text) to authenticated;

-- The owner reads November: one row per centre from the approved invoices (the review invoice and the stock line left out; the
-- credited quarter of the cleaning line taken off), plus the typed figures.
set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'owner');
select is(pg_temp.nov_centres(), 'Energia 160.00, Pulizie 30.00', 'owner: November per centre, live lines only (no split parent, no superseded child), net of credits, mixed invoice counted');
select is(pg_temp.nov('fromInvoicesEur')::numeric, 190.00, 'November from invoices: 190');
select is(pg_temp.nov('typedEur')::numeric, 1050::numeric, 'November typed: 1 050');
select is(pg_temp.nov('totalEur')::numeric, 1240.00, 'November total: 1 050 typed + 190 from invoices');
select is((select string_agg((x ->> 'kind') || ' ' || (x ->> 'eur'), ', ') from jsonb_array_elements(public.fixed_cost_months('1998-11-01', '1998-11-01') -> 0 -> 'typed') x),
          'rent 1000.00, utilities 50.00, labour 0.00', 'the typed rows, always the three');
select is(pg_temp.err($$ select public.fixed_cost_months('1998-11-15', '1998-11-01') $$), 'P0001 fixed_cost_range_invalid', 'a bad range is refused');
-- The owner switches Pulizie off: it no longer counts.
update public.cost_centre set counts_as_fixed = false where id = 'cc000000-0000-4000-8000-0000000000c2';
select is(pg_temp.nov_centres(), 'Energia 160.00', 'a centre that does not count as fixed is left out');
reset role;
select is((select monthly_total from app.fixed_cost_at('11111111-1111-4111-8111-111111111111', '1998-11-20')), 1210.00::numeric, 'fixed_cost_at adds the counting centres of the month');
select is((select monthly_total from app.fixed_cost_at('11111111-1111-4111-8111-111111111111', '1998-10-20')), 1120.00::numeric, 'and only those of that month');
select is((select monthly_total from app.fixed_cost_at('22222222-2222-4222-8222-222222222222', '1998-11-20')), null, 'no typed figure and no invoice: no fixed cost');
select is((select reason from app.fixed_cost_at('22222222-2222-4222-8222-222222222222', '1998-11-20')), 'no_fixed_costs', 'with the same reason as before');

-- The admin reads too and toggles back (founder decision of December 2026: owner and admin).
set local role authenticated;
select pg_temp.act_as('f0000000-0000-4000-8000-00000000000f', '11111111-1111-4111-8111-111111111111', 'admin');
update public.cost_centre set counts_as_fixed = true where id = 'cc000000-0000-4000-8000-0000000000c2';
select is(pg_temp.nov('totalEur')::numeric, 1240.00, 'admin: Pulizie counts again');

-- Chef and waiter: refused, and they cannot toggle.
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef');
select is(left(pg_temp.err($$ select public.fixed_cost_months('1998-11-01', '1998-11-01') $$), 5), '42501', 'chef: cannot read the months');
update public.cost_centre set counts_as_fixed = false where id = 'cc000000-0000-4000-8000-0000000000c1';
select pg_temp.act_as('d0000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'waiter');
select is(left(pg_temp.err($$ select public.fixed_cost_months('1998-11-01', '1998-11-01') $$), 5), '42501', 'waiter: cannot read the months');
update public.cost_centre set counts_as_fixed = false where id = 'cc000000-0000-4000-8000-0000000000c1';
-- Another tenant's owner: sees none of tenant A's invoices and cannot toggle its centres.
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222', 'owner');
select is(pg_temp.nov('fromInvoicesEur')::numeric, 0::numeric, 'owner B: nothing from tenant A''s invoices');
update public.cost_centre set counts_as_fixed = false where id = 'cc000000-0000-4000-8000-0000000000c1';
reset role;
select is((select counts_as_fixed from public.cost_centre where id = 'cc000000-0000-4000-8000-0000000000c1'), true, 'neither chef, waiter nor owner B switched Energia off');

-- The retired link: the two procedures and the helpers are gone, the ledger and the enum stay.
select is((select count(*)::int from pg_proc where proname in ('invoice_fixed_cost', 'set_invoice_fixed_cost', 'fixed_cost_invoices',
            'invoice_fixed_cost_current', 'invoice_fixed_cost_block')), 0, 'the manual-link procedures and helpers are dropped');
select has_table('public', 'invoice_fixed_cost_link', 'the link ledger stays (history)');
select ok('app.demo_purge_tables()'::regprocedure is not null and 'invoice_fixed_cost_link' = any(app.demo_purge_tables()), 'and stays in the demo purge list');

-- Grants: nothing for anon; a definer procedure with an empty search_path.
select is(has_function_privilege('anon', 'public.fixed_cost_months(date,date)', 'execute'), false, 'anon cannot execute fixed_cost_months');
select is(has_column_privilege('anon', 'public.cost_centre', 'counts_as_fixed', 'update'), false, 'anon cannot toggle a centre');
select is((select prosecdef and proconfig = array['search_path=""'] from pg_proc where oid = 'public.fixed_cost_months(date,date)'::regprocedure),
          true, 'fixed_cost_months is security definer with an empty search_path');

select * from finish();
rollback;
