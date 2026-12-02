-- Invoice fixed costs (docs/plans, invoice fixed costs): public.set_invoice_fixed_cost, public.invoice_fixed_cost,
-- public.fixed_cost_months, the ledger invoice_fixed_cost_link and app.fixed_cost_at. Owner and admin only (founder decision of December 2026); lean: roles, RLS
-- and one happy path. Fake data only; amounts are invented.
begin;
create extension if not exists pgtap with schema extensions;
set local timezone = 'UTC';
select plan(27);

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
-- e1: an approved electricity bill (no line), e2: an approved mixed invoice (one stock line), e3: an invoice still in review.
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, invoice_date, net_total) values
  ('e1000000-0000-4000-8000-0000000000e1', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/1998/e1000000-0000-4000-8000-0000000000e1.pdf', 'application/pdf', 2048, 'approved', '1998-11-10', 100.00),
  ('e2000000-0000-4000-8000-0000000000e2', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/1998/e2000000-0000-4000-8000-0000000000e2.pdf', 'application/pdf', 2048, 'approved', '1998-11-12', 80.00),
  ('e3000000-0000-4000-8000-0000000000e3', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/1998/e3000000-0000-4000-8000-0000000000e3.pdf', 'application/pdf', 2048, 'review', '1998-11-14', 50.00);
insert into public.invoice_line (tenant_id, invoice_id, position, raw_description, qty, line_amount, is_stock, field_confidence, extracted)
  values ('11111111-1111-4111-8111-111111111111', 'e2000000-0000-4000-8000-0000000000e2', 1, 'Farina (demo)', 1, 80.00, true, '{}', '{}');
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
-- November's utilities: from invoices, typed, total.
create function pg_temp.nov_utilities() returns text language sql as $$
  select c ->> 'fromInvoicesEur' || ' ' || (c ->> 'typedEur') || ' ' || (c ->> 'totalEur')
    from jsonb_array_elements(public.fixed_cost_months('1998-11-01', '1998-11-01') -> 0 -> 'categories') c
   where c ->> 'category' = 'utilities'
$$;
grant execute on function pg_temp.act_as(text, text, text), pg_temp.err(text), pg_temp.nov_utilities() to authenticated;

-- The owner links the electricity bill.
set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'owner');
select is(public.set_invoice_fixed_cost('e1000000-0000-4000-8000-0000000000e1', 'utilities') ->> 'category', 'utilities', 'owner: the bill is linked to Utenze');
select is(public.set_invoice_fixed_cost('e1000000-0000-4000-8000-0000000000e1', 'utilities') ->> 'month', '1998-11-01', 'the same category again returns the link, month of the invoice');
select is((select count(*)::int from public.invoice_fixed_cost_link), 1, 'and writes no second row');
select is(pg_temp.nov_utilities(), '100.00 50.00 150.00', 'November utilities: 100,00 from invoices + 50,00 typed');
select is((select (public.fixed_cost_months('1998-11-01', '1998-11-01') -> 0 ->> 'totalEur')::numeric), 1150.00, 'November total: 1 050 typed + 100 from invoices');
select is(pg_temp.err($$ select public.set_invoice_fixed_cost('e2000000-0000-4000-8000-0000000000e2', 'other') $$), 'P0001 invoice_has_stock_lines', 'a mixed invoice is refused');
select is(pg_temp.err($$ select public.set_invoice_fixed_cost('e3000000-0000-4000-8000-0000000000e3', 'other') $$), 'P0001 invoice_not_approved', 'an invoice in review is refused');
select is(public.invoice_fixed_cost('e2000000-0000-4000-8000-0000000000e2') ->> 'blockedBy', 'invoice_has_stock_lines', 'and the read says why');
select is(pg_temp.err($$ select public.fixed_cost_months('1998-11-15', '1998-11-01') $$), 'P0001 fixed_cost_range_invalid', 'a bad range is refused');
select is(pg_temp.err($$ delete from public.invoice_fixed_cost_link $$), '42501 permission denied for table invoice_fixed_cost_link', 'the ledger cannot be deleted by the API');
reset role;
select is((select monthly_total from app.fixed_cost_at('11111111-1111-4111-8111-111111111111', '1998-11-20')), 1150.00::numeric, 'fixed_cost_at adds the linked invoices of the month');
select is((select monthly_total from app.fixed_cost_at('11111111-1111-4111-8111-111111111111', '1998-10-20')), 1050.00::numeric, 'and not those of another month');

-- The admin changes the category, then unlinks (founder decision of December 2026: owner and admin).
set local role authenticated;
select pg_temp.act_as('f0000000-0000-4000-8000-00000000000f', '11111111-1111-4111-8111-111111111111', 'admin');
select is(public.set_invoice_fixed_cost('e1000000-0000-4000-8000-0000000000e1', 'other') ->> 'category', 'other', 'admin: the bill moves to Altro');
select is(public.set_invoice_fixed_cost('e1000000-0000-4000-8000-0000000000e1', null) ->> 'category', null, 'admin: the bill is unlinked');
select is(pg_temp.nov_utilities(), '0 50.00 50.00', 'November utilities: the typed amount only');
select is((select count(*)::int from public.invoice_fixed_cost_link), 3, 'the admin reads the whole history (append-only)');

-- Chef and waiter: refused, and no row.
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef');
select is(left(pg_temp.err($$ select public.set_invoice_fixed_cost('e1000000-0000-4000-8000-0000000000e1', 'rent') $$), 5), '42501', 'chef: cannot link');
select is(left(pg_temp.err($$ select public.invoice_fixed_cost('e1000000-0000-4000-8000-0000000000e1') $$), 5), '42501', 'chef: cannot read a link');
select is(left(pg_temp.err($$ select public.fixed_cost_months('1998-11-01', '1998-11-01') $$), 5), '42501', 'chef: cannot read the months');
select is((select count(*)::int from public.invoice_fixed_cost_link), 0, 'chef: reads no link');
select pg_temp.act_as('d0000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'waiter');
select is(left(pg_temp.err($$ select public.set_invoice_fixed_cost('e1000000-0000-4000-8000-0000000000e1', 'rent') $$), 5), '42501', 'waiter: cannot link');
select is((select count(*)::int from public.invoice_fixed_cost_link), 0, 'waiter: reads no link');

-- Another tenant's owner.
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222', 'owner');
select is(pg_temp.err($$ select public.set_invoice_fixed_cost('e1000000-0000-4000-8000-0000000000e1', 'rent') $$), 'P0002 not_found', 'owner B: tenant A''s invoice is not found');
select is((select count(*)::int from public.invoice_fixed_cost_link), 0, 'owner B: reads no link of tenant A');
reset role;

-- Grants: nothing for anon; definer procedures with an empty search_path.
select is((select bool_or(has_function_privilege('anon', f, 'execute'))
             from unnest(array['public.set_invoice_fixed_cost(uuid,public.fixed_cost_category)', 'public.invoice_fixed_cost(uuid)',
                               'public.fixed_cost_months(date,date)']) f), false, 'anon executes none of the three procedures');
select is(has_table_privilege('anon', 'public.invoice_fixed_cost_link', 'select'), false, 'anon cannot read the ledger');
select is((select bool_and(prosecdef and proconfig = array['search_path=""']) from pg_proc
            where oid in ('public.set_invoice_fixed_cost(uuid,public.fixed_cost_category)'::regprocedure, 'public.invoice_fixed_cost(uuid)'::regprocedure,
                          'public.fixed_cost_months(date,date)'::regprocedure)), true, 'the three are security definer with an empty search_path');

select * from finish();
rollback;
