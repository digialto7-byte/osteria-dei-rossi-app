-- Invoice approval asks the location only when the invoice has a live stock line (is_stock, not split, not
-- superseded; the predicate of app.invoice_fixed_cost_block). An all-«Non a magazzino» invoice approves with
-- p_location null even with two or zero active locations, posts no stock, and still writes its payable.
-- An invoice with a stock line behaves as before. Fake data only; amounts are invented.
begin;
create extension if not exists pgtap with schema extensions;
select plan(17);

insert into auth.users (id, email) values ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111',
   'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare A');
insert into public.ingredient (id, tenant_id, name, base_unit) values
  ('1a000000-0000-4000-8000-00000000001a', '11111111-1111-4111-8111-111111111111', 'Manzo', 'kg');
insert into public.supplier (id, tenant_id, name, vat_number, payment_terms_days) values
  ('5a000000-0000-4000-8000-00000000005a', '11111111-1111-4111-8111-111111111111', 'Fornitore Demo Srl', 'IT12345678903', 30);
insert into public.supplier_item (id, tenant_id, supplier_id, ingredient_id, supplier_code, pack_count,
    pack_qty, pack_unit, invoice_unit) values
  ('51000000-0000-4000-8000-000000000051', '11111111-1111-4111-8111-111111111111',
   '5a000000-0000-4000-8000-00000000005a', '1a000000-0000-4000-8000-00000000001a', 'MAN-1', 1, 1, 'kg', 'kg');
insert into public.cost_centre (id, tenant_id, name) values
  ('c5000000-0000-4000-8000-0000000000c5', '11111111-1111-4111-8111-111111111111', 'Pulizie');
insert into public.location (id, tenant_id, name) values
  ('10000000-0000-4000-8000-0000000000a1', '11111111-1111-4111-8111-111111111111', 'Cella'),
  ('10000000-0000-4000-8000-0000000000a2', '11111111-1111-4111-8111-111111111111', 'Dispensa');

create function pg_temp.iid(n int) returns uuid language sql immutable as $$
  select ('00000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
-- Invoice n with lines: 'c' a cost-centre line, 's' a live stock line, 'x' a split stock line, 'o' a
-- superseded stock line (a child of the line before it). Totals match the live lines.
create function pg_temp.mk(n int, kinds text[]) returns void language plpgsql as $$
declare
  k text;
  i int := 0;
  v_prev uuid;
begin
  insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, supplier_vat,
      supplier_name, number_raw, invoice_date, due_date, net_total, vat_total, gross_total, supplier_id)
  values (pg_temp.iid(n), '11111111-1111-4111-8111-111111111111',
      '11111111-1111-4111-8111-111111111111/1998/' || pg_temp.iid(n) || '.pdf', 'application/pdf', 100, 'review',
      'IT12345678903', 'Fornitore Demo Srl', 'FT ' || n, '1998-09-29', '1998-10-31', 0, 0, 0,
      '5a000000-0000-4000-8000-00000000005a');
  foreach k in array kinds loop
    if k <> 'o' then i := i + 1; end if;
    insert into public.invoice_line (tenant_id, invoice_id, position, sub_position, parent_line_id, raw_description, qty, line_amount, vat_rate,
        unit, ingredient_id, supplier_item_id, mapping_source, is_stock, cost_centre_id, split_at, superseded_at,
        field_confidence, extracted)
    values ('11111111-1111-4111-8111-111111111111', pg_temp.iid(n), i, case when k = 'o' then 1 else 0 end,
        case when k = 'o' then v_prev end, 'Prodotto', 2, 10, 10, 'kg',
        case when k <> 'c' then '1a000000-0000-4000-8000-00000000001a'::uuid end,
        case when k <> 'c' then '51000000-0000-4000-8000-000000000051'::uuid end,
        case when k <> 'c' then 'manual' end, k <> 'c',
        case when k = 'c' then 'c5000000-0000-4000-8000-0000000000c5'::uuid end,
        case when k = 'x' then now() end, case when k = 'o' then now() end, '{}', '{}')
    returning id into v_prev;
  end loop;
  update public.invoice i
     set net_total = s.t, vat_total = round(s.t * 0.1, 2), gross_total = s.t + round(s.t * 0.1, 2)
    from (select coalesce(sum(line_amount), 0) t from public.invoice_line
           where invoice_id = pg_temp.iid(n) and split_at is null and superseded_at is null) s
   where i.id = pg_temp.iid(n);
end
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
create function pg_temp.approve(n int, loc uuid default null) returns text language sql as $$
  select pg_temp.err(format('select public.approve_invoice(%L, %L)', pg_temp.iid(n), loc)) $$;
create function pg_temp.preview(n int) returns jsonb language sql as $$
  select public.invoice_approval_preview(pg_temp.iid(n), null) $$;
grant execute on all functions in schema pg_temp to authenticated;

select pg_temp.mk(1, array['c', 'c']);         -- only cost-centre lines
select pg_temp.mk(2, array['c', 'x', 'o']);    -- stock lines, but split or superseded only
select pg_temp.mk(3, array['c', 's']);         -- one live stock line
select pg_temp.mk(4, array['c']);              -- for the no-location case
select pg_temp.mk(5, array['c']);              -- for an ignored p_location

set local role authenticated;
select set_config('request.jwt.claims', json_build_object('sub', 'a0000000-0000-4000-8000-00000000000a',
  'role', 'authenticated', 'tenant_id', '11111111-1111-4111-8111-111111111111', 'app_role', 'owner', 'aal', 'aal1')::text, true);

-- Two active locations.
select is(pg_temp.preview(1) -> 'locations' ->> 'required', 'false', 'no stock line: the preview does not ask the location');
select is(pg_temp.preview(1) -> 'blockers', '[]'::jsonb, 'and lists no location_required blocker');
select is(pg_temp.preview(2) -> 'locations' ->> 'required', 'false', 'split or superseded stock lines only: not asked either');
select is(pg_temp.preview(3) -> 'locations' ->> 'required', 'true', 'a live stock line: the location is asked, as before');
select is(pg_temp.preview(3) -> 'blockers' -> 0 ->> 'code', 'location_required', 'and blocks until chosen, as before');
select is(jsonb_array_length(pg_temp.preview(1) -> 'locations' -> 'options'), 2, 'the options are still listed');

select is(pg_temp.approve(1), 'ok', 'an all non-stock invoice approves with no location');
select is(pg_temp.approve(2), 'ok', 'so does one whose stock lines are all split or superseded');
select is(pg_temp.approve(3), 'P0001 location_required', 'a stock invoice still needs the location');
select is(pg_temp.approve(3, '10000000-0000-4000-8000-0000000000a2'), 'ok', 'and approves once chosen');

reset role;
select is((select count(*)::int from public.stock_movement m join public.invoice_line l on l.id = m.ref_id
            where l.invoice_id in (pg_temp.iid(1), pg_temp.iid(2))), 0, 'the non-stock invoices post no stock');
select is((select count(*)::int from public.raw_lot r join public.invoice_line l on l.id = r.invoice_line_id
            where l.invoice_id = pg_temp.iid(3) and r.location_id = '10000000-0000-4000-8000-0000000000a2'), 1,
  'the stock invoice posts its lot in the chosen location');
select is((select amount from public.payable where invoice_id = pg_temp.iid(1)), 22.00::numeric,
  'the non-stock invoice still gets its payable');
select is((select after -> 'location_id' from public.audit_event where entity_id = pg_temp.iid(1)
            and action = 'invoice.approved'), 'null'::jsonb, 'its audit records no location');

-- No active location at all: a non-stock invoice still approves.
update public.location set is_active = false where tenant_id = '11111111-1111-4111-8111-111111111111';
set local role authenticated;
select is(pg_temp.preview(4) -> 'blockers', '[]'::jsonb, 'no active location: a non-stock invoice is not blocked');
select is(pg_temp.approve(4), 'ok', 'and approves');
select is(pg_temp.approve(5, '10000000-0000-4000-8000-0000000000a1'), 'ok', 'a location passed for a non-stock invoice (here inactive) is ignored');

select * from finish();
rollback;
