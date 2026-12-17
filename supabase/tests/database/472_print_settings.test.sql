-- Label and comanda printing, PR 1 (docs/plans/2026-12-13-label-and-comanda-printing.md, ADR-052): the three print settings on tenant,
-- public.print_settings() (any role), the printing keys of public.set_tenant_settings (owner and admin, ranges, types, audit, the answer)
-- and public.raw_lot_label (owner, admin, chef; tenant isolation; no cost key).
begin;
create extension if not exists pgtap with schema extensions;
select plan(47);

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

create function pg_temp.act_as(auth_id uuid, tenant uuid, app_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object(
    'sub', auth_id, 'role', 'authenticated', 'tenant_id', tenant, 'app_role', app_role,
    'aal', case app_role when 'admin' then 'aal2' else 'aal1' end)::text, true)
$$;
create function pg_temp.as_role(r text) returns void language sql as $$
  select case r
    when 'owner' then pg_temp.act_as('a0000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'owner')
    when 'admin' then pg_temp.act_as('ad000000-0000-4000-8000-0000000000ad', '11111111-1111-4111-8111-111111111111', 'admin')
    when 'chef' then pg_temp.act_as('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef')
    when 'waiter' then pg_temp.act_as('e0000000-0000-4000-8000-00000000000e', '11111111-1111-4111-8111-111111111111', 'waiter')
    else pg_temp.act_as('b0000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222', 'owner')
  end $$;
-- 'ok', or 'SQLSTATE message'.
create function pg_temp.run(stmt text) returns text language plpgsql as $$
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
create function pg_temp.patch(p jsonb) returns text language sql as $$
  select pg_temp.run(format('select public.set_tenant_settings(%L::jsonb)', p)) $$;
create function pg_temp.audit_rows(p_tenant uuid) returns int language sql security definer as $$
  select count(*)::int from public.audit_event where tenant_id = p_tenant and action = 'tenant.settings_changed' $$;
-- The settings audit row that changed this key (all rows of the test share one transaction time, so no ordering by created_at).
create function pg_temp.audit_for(p_tenant uuid, p_key text) returns jsonb language sql security definer as $$
  select jsonb_build_object('before', before, 'after', after) from public.audit_event
   where tenant_id = p_tenant and action = 'tenant.settings_changed' and after ? p_key $$;
grant execute on function pg_temp.act_as(uuid, uuid, text), pg_temp.as_role(text), pg_temp.run(text), pg_temp.patch(jsonb),
  pg_temp.audit_rows(uuid), pg_temp.audit_for(uuid, text) to authenticated;

-- A received lot in each tenant (the shape of 415's fixtures).
insert into public.location (id, tenant_id, name) values
  ('10000000-0000-4000-8000-0000000000a1', '11111111-1111-4111-8111-111111111111', 'Cucina (demo)'),
  ('10000000-0000-4000-8000-0000000000b1', '22222222-2222-4222-8222-222222222222', 'Cucina B (demo)');
insert into public.supplier (id, tenant_id, name) values
  ('5a000000-0000-4000-8000-00000000005a', '11111111-1111-4111-8111-111111111111', 'Caseificio (demo)'),
  ('5b000000-0000-4000-8000-00000000005b', '22222222-2222-4222-8222-222222222222', 'Mulino B (demo)');
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, supplier_id) values
  ('e1000000-0000-4000-8000-0000000000e1', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/2026/e1000000-0000-4000-8000-0000000000e1.pdf', 'application/pdf', 2048, 'review',
   '5a000000-0000-4000-8000-00000000005a'),
  ('e2000000-0000-4000-8000-0000000000e2', '22222222-2222-4222-8222-222222222222',
   '22222222-2222-4222-8222-222222222222/2026/e2000000-0000-4000-8000-0000000000e2.pdf', 'application/pdf', 2048, 'review',
   '5b000000-0000-4000-8000-00000000005b');
insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price, line_amount, field_confidence, extracted) values
  ('a1000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', 1, 'Riga demo', 1, 10, 10, '{}', '{}'),
  ('a2000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'e2000000-0000-4000-8000-0000000000e2', 1, 'Riga demo', 1, 10, 10, '{}', '{}');
insert into public.ingredient (id, tenant_id, name, base_unit, is_stock) values
  ('a3000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'Mozzarella (demo)', 'kg', true),
  ('a3000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222', 'Farina B (demo)', 'kg', true);
insert into public.raw_lot (id, tenant_id, ingredient_id, location_id, supplier_id, invoice_line_id, lot_code, expiry, received_on, qty_received, base_unit, source_qty, source_unit, base_factor, created_by) values
  ('a4000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'a3000000-0000-4000-8000-000000000001',
   '10000000-0000-4000-8000-0000000000a1', '5a000000-0000-4000-8000-00000000005a', 'a1000000-0000-4000-8000-000000000001',
   'MOZ-77', date '2020-03-20', date '2020-03-12', 2, 'kg', 2, 'kg', 1, 'a1000000-0000-4000-8000-00000000000a'),
  ('a4000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222', 'a3000000-0000-4000-8000-000000000002',
   '10000000-0000-4000-8000-0000000000b1', '5b000000-0000-4000-8000-00000000005b', 'a2000000-0000-4000-8000-000000000001',
   null, null, date '2020-03-10', 5, 'kg', 5, 'kg', 1, 'b1000000-0000-4000-8000-00000000000b');

set local role authenticated;

-- 1. Defaults, read by every role of the tenant.
select pg_temp.as_role('waiter');
select is(public.print_settings(), '{"labelLengthMm": 40, "printScalePct": 100, "comandaPrint": false}'::jsonb, 'waiter reads the defaults');
select pg_temp.as_role('chef');
select is(public.print_settings() ->> 'labelLengthMm', '40', 'chef reads the settings');
select pg_temp.as_role('owner');
select is(public.print_settings() ->> 'printScalePct', '100', 'owner reads the settings');
select set_config('request.jwt.claims', '{"role": "authenticated"}', true);
select is(pg_temp.run('select public.print_settings()'), '42501 permission denied: the print settings need a signed-in user of a tenant',
  'no tenant: 42501');

-- 2. Writes: owner and admin; chef and waiter refused before anything is read.
select pg_temp.as_role('waiter');
select matches(pg_temp.patch('{"labelLengthMm": 50}'), '^42501', 'waiter cannot change the print settings');
select pg_temp.as_role('chef');
select matches(pg_temp.patch('{"comandaPrint": true}'), '^42501', 'chef cannot change the print settings');
select pg_temp.as_role('owner');
select is(pg_temp.audit_rows('11111111-1111-4111-8111-111111111111'), 0, 'no audit row yet');
select is(pg_temp.patch('{"labelLengthMm": 50, "printScalePct": 95}'), 'ok', 'owner sets the label length and the scale');
select is(public.print_settings(), '{"labelLengthMm": 50, "printScalePct": 95, "comandaPrint": false}'::jsonb, 'both are stored');
select is(pg_temp.audit_rows('11111111-1111-4111-8111-111111111111'), 1, 'one audit row');
select is(pg_temp.audit_for('11111111-1111-4111-8111-111111111111', 'label_length_mm'),
  '{"before": {"label_length_mm": 40, "print_scale_pct": 100}, "after": {"label_length_mm": 50, "print_scale_pct": 95}}'::jsonb,
  'the audit row names only the changed keys');
select is(public.set_tenant_settings('{"labelLengthMm": 50}'::jsonb) -> 'changed', 'false'::jsonb, 'the same value again: not changed');
select is(pg_temp.audit_rows('11111111-1111-4111-8111-111111111111'), 1, 'and no new audit row');
select is(public.set_tenant_settings('{"comandaPrint": true}'::jsonb) -> 'settings' -> 'printing',
  '{"labelLengthMm": 50, "printScalePct": 95, "comandaPrint": true}'::jsonb, 'the answer carries the printing settings');
select is(pg_temp.audit_for('11111111-1111-4111-8111-111111111111', 'comanda_print'),
  '{"before": {"comanda_print": false}, "after": {"comanda_print": true}}'::jsonb, 'comanda_print audited');
select pg_temp.as_role('admin');
select is(pg_temp.patch('{"comandaPrint": false, "locale": "it"}'), 'ok', 'admin (aal2) writes, mixed with an older key');
select is(public.print_settings() ->> 'comandaPrint', 'false', 'admin switched it off');
select set_config('request.jwt.claims', json_build_object('sub', 'ad000000-0000-4000-8000-0000000000ad', 'role', 'authenticated',
  'tenant_id', '11111111-1111-4111-8111-111111111111', 'app_role', 'admin', 'aal', 'aal1')::text, true);
select matches(pg_temp.patch('{"labelLengthMm": 60}'), '^42501', 'admin without aal2 is refused (the menu-writer gate)');

-- 3. Ranges and types.
select pg_temp.as_role('owner');
select is(pg_temp.patch('{"labelLengthMm": 25.0}'), 'ok', 'label length 25.0 (lower bound, a whole number with a decimal part)');
select is(public.print_settings() ->> 'labelLengthMm', '25', '25.0 is stored as 25');
select is(pg_temp.patch('{"labelLengthMm": 120}'), 'ok', 'label length 120 (upper bound)');
select is(pg_temp.patch('{"labelLengthMm": 24}'), 'P0001 print_setting_invalid', 'label length 24 refused');
select is(pg_temp.patch('{"labelLengthMm": 121}'), 'P0001 print_setting_invalid', 'label length 121 refused');
select is(pg_temp.patch('{"labelLengthMm": 40.5}'), 'P0001 print_setting_invalid', 'a label length must be whole');
select is(pg_temp.patch('{"labelLengthMm": "40"}'), '22023 invalid_request', 'a label length as text is 22023');
select is(pg_temp.patch('{"printScalePct": 50}'), 'ok', 'scale 50 (lower bound)');
select is(pg_temp.patch('{"printScalePct": 200}'), 'ok', 'scale 200 (upper bound)');
select is(pg_temp.patch('{"printScalePct": 49}'), 'P0001 print_setting_invalid', 'scale 49 refused');
select is(pg_temp.patch('{"printScalePct": 201}'), 'P0001 print_setting_invalid', 'scale 201 refused');
select is(pg_temp.patch('{"printScalePct": null}'), '22023 invalid_request', 'a null scale is 22023');
select is(pg_temp.patch('{"comandaPrint": "yes"}'), '22023 invalid_request', 'comandaPrint must be a boolean');
select is(pg_temp.patch('{"printScalePct": 100, "labelLengthMm": 999}'), 'P0001 print_setting_invalid', 'one bad key refuses the whole patch');
select is(public.print_settings() ->> 'printScalePct', '200', 'and nothing of it was written');
select is(pg_temp.patch('{"labelWidthMm": 62}'), '22023 invalid_request', 'an unknown key is still refused');

-- 4. Tenant isolation of the settings.
select pg_temp.as_role('b');
select is(public.print_settings(), '{"labelLengthMm": 40, "printScalePct": 100, "comandaPrint": false}'::jsonb,
  'tenant B still has its defaults');

-- 5. The decant label.
select pg_temp.as_role('chef');
select is(public.raw_lot_label('a4000000-0000-4000-8000-000000000001'),
  '{"rawLotId": "a4000000-0000-4000-8000-000000000001", "ingredientId": "a3000000-0000-4000-8000-000000000001",
    "ingredientName": "Mozzarella (demo)", "receivedOn": "2020-03-12", "expiry": "2020-03-20", "supplierLotCode": "MOZ-77",
    "supplierName": "Caseificio (demo)"}'::jsonb, 'chef reads the decant label');
select is(public.raw_lot_label('a4000000-0000-4000-8000-000000000001') ?| array['unitCost', 'cost', 'unit_cost', 'price'], false,
  'no cost key');
select pg_temp.as_role('admin');
select is(public.raw_lot_label('a4000000-0000-4000-8000-000000000001') ->> 'supplierLotCode', 'MOZ-77', 'admin reads it');
select pg_temp.as_role('owner');
select is(public.raw_lot_label('a4000000-0000-4000-8000-000000000001') ->> 'ingredientName', 'Mozzarella (demo)', 'owner reads it');
select is(pg_temp.run($$ select public.raw_lot_label('a4000000-0000-4000-8000-000000000002') $$), 'P0002 lot_not_found',
  'another tenant''s lot: not found');
select is(pg_temp.run($$ select public.raw_lot_label('a4000000-0000-4000-8000-0000000000ff') $$), 'P0002 lot_not_found',
  'an unknown lot: not found');
select pg_temp.as_role('waiter');
select matches(pg_temp.run($$ select public.raw_lot_label('a4000000-0000-4000-8000-000000000001') $$), '^42501',
  'waiter is refused before any read');
select pg_temp.as_role('b');
select is(public.raw_lot_label('a4000000-0000-4000-8000-000000000002') -> 'expiry', 'null'::jsonb, 'a lot without expiry: null');
select is(public.raw_lot_label('a4000000-0000-4000-8000-000000000002') -> 'supplierLotCode', 'null'::jsonb, 'and without lot code: null');

-- 6. Hygiene: search_path pinned, no grant to anon.
reset role;
select is((select proconfig from pg_proc where oid = 'public.print_settings()'::regprocedure), array['search_path=""'],
  'print_settings pins search_path');
select is((select proconfig from pg_proc where oid = 'public.raw_lot_label(uuid)'::regprocedure), array['search_path=""'],
  'raw_lot_label pins search_path');
select is(has_function_privilege('anon', 'public.raw_lot_label(uuid)', 'execute')
  or has_function_privilege('anon', 'public.print_settings()', 'execute'), false, 'anon executes neither');

select * from finish();
rollback;
