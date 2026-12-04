-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §3, lead notes L1 and L2; platform plan §10a SP5 tests 1, 4, 5 (SQL side) and 7). Tenant A has legacy-full in observe; tenant B
-- is in enforce with reservations, stock, alerts, costing and invoices switched off by override and everything else on. Covers: a gated write procedure refused for B and not for A
-- (test 1); the public booking procedures answer feature_disabled for B's slug (L2); the direct-write trigger (L1): refused in enforce, logged in observe, a service-role write
-- passes, a write inside a gated procedure is not checked twice; fire_course with stock off still writes batch and stock movements and the line's cost (test 4); the cron jobs
-- skip B only (test 7). Fake data only.
begin;
-- A scheduled pg_cron job on the local stack can commit an app.job_run row mid-test; this lock makes it wait for the rollback (tests/guards/pgtap-job-run-lock.test.ts).
lock table app.job_run in share row exclusive mode;
delete from app.job_run;
create extension if not exists pgtap with schema extensions;
select plan(72);

insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test'),
  ('b0000000-0000-4000-8000-00000000000b', 'owner-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT11111111115');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare A'),
  ('b1000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222', 'b0000000-0000-4000-8000-00000000000b', 'owner', 'Titolare B');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
  select '22222222-2222-4222-8222-222222222222', k, false, 'test_off' from unnest(array['reservations', 'stock', 'alerts', 'costing', 'invoices']) k;
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('22222222-2222-4222-8222-222222222222', 'enforce');

create function pg_temp.claims(p_who text, p_role text default 'authenticated') returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub',
    case p_who when 'a' then 'a0000000-0000-4000-8000-00000000000a' else 'b0000000-0000-4000-8000-00000000000b' end,
    'role', p_role, 'tenant_id', case p_who when 'a' then '11111111-1111-4111-8111-111111111111' else '22222222-2222-4222-8222-222222222222' end,
    'app_role', 'owner', 'aal', 'aal1')::text, true)
$$;
-- The checked mark lasts for the transaction and this file is one transaction, so every helper call starts clean, as a request would.
create function pg_temp.unmark() returns void language sql as $$
  select set_config(app.feature_checked_name(k), '', true) from unnest(array['costing', 'stock', 'invoices', 'reservations', 'orders']) k
$$;
-- A statement as a role with a JWT; 'ok' or 'SQLSTATE message'.
create function pg_temp.as_user(p_who text, p_stmt text) returns text language plpgsql as $$
declare
  state text;
  msg text;
begin
  perform pg_temp.unmark();
  perform pg_temp.claims(p_who);
  set local role authenticated;
  execute p_stmt;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return 'ok';
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  get stacked diagnostics state = returned_sqlstate, msg = message_text;
  return state || ' ' || msg;
end
$$;
create function pg_temp.anon(p_stmt text) returns text language plpgsql as $$
declare
  v_out text;
  state text;
  msg text;
begin
  set local role anon;
  execute p_stmt into v_out;
  reset role;
  return coalesce(v_out, 'ok');
exception when others then
  reset role;
  get stacked diagnostics state = returned_sqlstate, msg = message_text;
  return state || ' ' || msg;
end
$$;
create function pg_temp.mac(p_fn text, p_slug text, p_ts bigint) returns text language sql as $$
  select encode(extensions.hmac('resv-gate|v1|' || p_fn || '|' || p_slug || '|' || p_ts::text, 'test-gate-key-0123456789-abcdefghij', 'sha256'), 'hex')
$$;
create function pg_temp.pub(p_fn text, p_slug text, p_extra text default '') returns text language plpgsql as $$
declare
  v_ts bigint := extract(epoch from clock_timestamp())::bigint;
begin
  return pg_temp.anon(format('select public.%I(%L, %s, %L%s)::text', p_fn, p_slug, v_ts, pg_temp.mac(p_fn, p_slug, v_ts), case when p_extra = '' then '' else ', ' || p_extra end));
end
$$;
create function pg_temp.obs(p_tenant uuid, p_key text) returns text language sql as $$
  select coalesce(string_agg(entry || ' ' || hits, ', ' order by entry), '-') from app.entitlement_observation where tenant_id = p_tenant and feature_key = p_key
$$;

delete from vault.secrets where name in ('reservation_gate_key', 'reservation_gate_key_next', 'reservation_hash_salt');
select vault.create_secret('test-gate-key-0123456789-abcdefghij', 'reservation_gate_key');
select vault.create_secret('test-salt-0123456789-abcdef', 'reservation_hash_salt');

-- Test 1: reservations off for B in enforce ------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.as_user('b', $$ select public.set_reservation_settings('{"venuePhone": "+39 000 0000000"}'::jsonb) $$), 'P0001 feature_disabled',
  'SP5 test 1: set_reservation_settings is refused for B with P0001 feature_disabled');
select is(pg_temp.as_user('a', $$ select public.set_reservation_settings('{"venuePhone": "+39 000 0000000"}'::jsonb) $$), 'ok', 'and not for A');
select is(pg_temp.as_user('b', $$ select public.set_table_booking('{}'::jsonb) $$), 'P0001 feature_disabled', 'set_table_booking is a reservations procedure too');
select is(pg_temp.as_user('b', $$ select public.count_start('full', null) $$), 'P0001 feature_disabled', 'stock: count_start is refused for B');
select is(pg_temp.as_user('b', $$ select public.post_waste(gen_random_uuid(), 1, 'kg', 'spoilage', null, null) $$), 'P0001 feature_disabled', 'stock: so is post_waste');
select is(pg_temp.as_user('b', $$ select public.enter_fixed_costs('1998-10-01', 1, 1, 1) $$), 'P0001 feature_disabled', 'costing: enter_fixed_costs is refused for B');
select is(pg_temp.as_user('b', $$ select public.acknowledge_alert(gen_random_uuid()) $$), 'P0001 feature_disabled', 'alerts: acknowledge_alert is refused for B');
select is(pg_temp.as_user('b', $$ select public.reject_invoice(gen_random_uuid(), null) $$), 'P0001 feature_disabled', 'invoices: reject_invoice is refused for B');
select is(pg_temp.as_user('b', $$ select public.create_table_group('{}'::jsonb) $$) like 'P0001 feature_disabled', false, 'orders is on for B: create_table_group is not refused as a feature');
select is(pg_temp.as_user('a', $$ select public.count_start('full', null) $$) like '%feature_disabled', false, 'and A (legacy-full) is not refused by a feature');
select is((select count(*)::int from app.entitlement_observation where tenant_id = '22222222-2222-4222-8222-222222222222'), 0, 'enforce logs no observation');

-- L2: the public booking procedures (anon, no secret key) -------------------------------------------------------------------------------------------------------------
select app.set_reservation_settings_at('11111111-1111-4111-8111-111111111111', 'a1000000-0000-4000-8000-00000000000a',
  '{"publicSlug": "osteria-demo-a", "privacyControllerName": "Osteria Demo S.r.l. (demo)", "privacyContactEmail": "privacy@example.com", "venuePhone": "+39 000 0000000", "enabled": true}', now());
select app.set_reservation_settings_at('22222222-2222-4222-8222-222222222222', 'b1000000-0000-4000-8000-00000000000b',
  '{"publicSlug": "osteria-demo-b", "privacyControllerName": "Osteria Demo B S.r.l. (demo)", "privacyContactEmail": "privacy-b@example.com", "venuePhone": "+39 000 0000001", "enabled": true}', now());
select is(left(pg_temp.pub('reservation_page', 'osteria-demo-a'), 1), '{', 'A''s booking page is served');
select is(pg_temp.pub('reservation_page', 'osteria-demo-b'), 'P0001 feature_disabled', 'B''s page: feature_disabled (the route answers «non disponibile»)');
select is(pg_temp.pub('reservation_slots', 'osteria-demo-b', '''1998-12-01''::date, 2'), 'P0001 feature_disabled', 'B''s slots');
select is(pg_temp.pub('request_reservation', 'osteria-demo-b', '''{}''::jsonb, ''203.0.113.7'''), 'P0001 feature_disabled', 'B''s booking request is refused before the body is read');
select is(pg_temp.pub('reservation_cancel_view', 'osteria-demo-b', format('%L::uuid, 0', gen_random_uuid())), 'P0001 feature_disabled', 'B''s cancel view');
select is(pg_temp.pub('cancel_reservation', 'osteria-demo-b', format('%L::uuid, 0', gen_random_uuid())), 'P0001 feature_disabled', 'B''s cancel');
select is((select count(*)::int from public.reservation where tenant_id = '22222222-2222-4222-8222-222222222222'), 0, 'and nothing was written for B');
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('22222222-2222-4222-8222-222222222222', 'observe');
select is(left(pg_temp.pub('reservation_page', 'osteria-demo-b'), 1), '{', 'SP5 test 5 (SQL): in observe B''s page is served');
select is(pg_temp.obs('22222222-2222-4222-8222-222222222222', 'reservations'), 'reservation_page 1', 'and one observation row is logged, named after the procedure');
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('22222222-2222-4222-8222-222222222222', 'enforce');

-- L1: the direct-write trigger ---------------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.as_user('b', $$ insert into public.cost_centre (name) values ('Bar (demo)') $$), 'P0001 feature_disabled', 'enforce: B''s direct cost_centre insert is refused');
select is(pg_temp.as_user('b', $$ insert into public.location (name) values ('Cella B2 (demo)') $$), 'P0001 feature_disabled', 'location insert is refused (stock)');
select is(pg_temp.as_user('b', $$ insert into public.invoice (id, file_path, file_mime, file_size_bytes) values (gen_random_uuid(), 'x/y.pdf', 'application/pdf', 100) $$),
  'P0001 feature_disabled', 'invoice insert (the upload) is refused (invoices)');
select is(pg_temp.as_user('a', $$ insert into public.cost_centre (name) values ('Bar A (demo)') $$), 'ok', 'A (legacy-full) writes its cost centre');
create function pg_temp.as_service(p_stmt text) returns text language plpgsql as $$
declare
  state text;
  msg text;
begin
  perform pg_temp.unmark();
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  set local role service_role;
  execute p_stmt;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return 'ok';
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  get stacked diagnostics state = returned_sqlstate, msg = message_text;
  return state || ' ' || msg;
end
$$;
select is(pg_temp.as_service($$ insert into public.cost_centre (tenant_id, name) values ('22222222-2222-4222-8222-222222222222', 'Bar B (demo)') $$), 'ok',
  'a service-role write passes for B in enforce (scripts, extraction, demo)');
select is(pg_temp.as_user('b', $$ update public.cost_centre set name = 'Bar B2 (demo)' where name = 'Bar B (demo)' $$), 'P0001 feature_disabled', 'an UPDATE by B''s own token is gated too');
select is(pg_temp.obs('22222222-2222-4222-8222-222222222222', 'costing'), '-', 'enforce wrote no observation');
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('22222222-2222-4222-8222-222222222222', 'observe');
select is(pg_temp.as_user('b', $$ insert into public.cost_centre (name) values ('Bar B3 (demo)') $$), 'ok', 'observe: the same direct write goes through');
select is(pg_temp.obs('22222222-2222-4222-8222-222222222222', 'costing'), 'table:cost_centre 1', 'and one observation row names the table');
select is(pg_temp.as_service($$ insert into public.cost_centre (tenant_id, name) values ('22222222-2222-4222-8222-222222222222', 'Bar B4 (demo)') $$), 'ok', 'a service-role write in observe');
select is(pg_temp.obs('22222222-2222-4222-8222-222222222222', 'costing'), 'table:cost_centre 1', 'logs nothing');

-- A write inside a gated procedure is not checked twice: reject_invoice (invoices) updates the invoice row (observe mode, invoices off for B).
insert into public.supplier (id, tenant_id, name, vat_number) values ('5b000000-0000-4000-8000-00000000005b', '22222222-2222-4222-8222-222222222222', 'Fornitore B (demo)', 'IT12345678903');
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, supplier_id) values
  ('e2000000-0000-4000-8000-0000000000e2', '22222222-2222-4222-8222-222222222222', '22222222-2222-4222-8222-222222222222/2026/e2000000-0000-4000-8000-0000000000e2.pdf',
   'application/pdf', 2048, 'review', '5b000000-0000-4000-8000-00000000005b'),
  ('e3000000-0000-4000-8000-0000000000e3', '22222222-2222-4222-8222-222222222222', '22222222-2222-4222-8222-222222222222/2026/e3000000-0000-4000-8000-0000000000e3.pdf',
   'application/pdf', 2048, 'review', '5b000000-0000-4000-8000-00000000005b');
select is(pg_temp.as_user('b', $$ select public.reject_invoice('e3000000-0000-4000-8000-0000000000e3', 'duplicato') $$), 'ok', 'observe: reject_invoice runs');
select is((select status from public.invoice where id = 'e3000000-0000-4000-8000-0000000000e3'), 'rejected', 'and updated the invoice row');
select is(pg_temp.obs('22222222-2222-4222-8222-222222222222', 'invoices'), 'reject_invoice 1', 'with ONE observation, the procedure''s: the trigger skipped the write it already covered (L1)');
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('22222222-2222-4222-8222-222222222222', 'enforce');
select is(pg_temp.as_user('b', $$ select public.reject_invoice('e2000000-0000-4000-8000-0000000000e2', 'duplicato') $$), 'P0001 feature_disabled', 'enforce: the procedure is refused, so the invoice is untouched');
select is((select status from public.invoice where id = 'e2000000-0000-4000-8000-0000000000e2'), 'review', 'invoice e2 still in review');

-- Test 4: stock off, orders on: fire_course still writes the batch and stock movements and the line's cost ------------------------------------------------------------------
-- B has the stew batch (10 portions) and a plate of 1 portion of it plus 150 g of polenta, one open table and one draft line.
insert into public.location (id, tenant_id, name) values ('10000000-0000-4000-8000-0000000000b1', '22222222-2222-4222-8222-222222222222', 'Cella B (demo)');
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, supplier_id) values
  ('e4000000-0000-4000-8000-0000000000e4', '22222222-2222-4222-8222-222222222222', '22222222-2222-4222-8222-222222222222' || '/2026/e4000000-0000-4000-8000-0000000000e4.pdf', 'application/pdf', 2048, 'review', '5b000000-0000-4000-8000-00000000005b');
insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price, line_amount, field_confidence, extracted) values
  ('a2000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'e4000000-0000-4000-8000-0000000000e4', 1, 'Riga demo', 1, 10, 10, '{}', '{}'),
  ('a2000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222', 'e4000000-0000-4000-8000-0000000000e4', 2, 'Riga demo', 1, 10, 10, '{}', '{}');
insert into public.ingredient (id, tenant_id, name, base_unit, is_stock) values ('a3000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'Polenta (demo)', 'kg', true);
insert into public.raw_lot (id, tenant_id, ingredient_id, location_id, supplier_id, invoice_line_id, lot_code, expiry, received_on, qty_received, base_unit, source_qty, source_unit, base_factor, created_by)
  values ('a4000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'a3000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-0000000000b1', '5b000000-0000-4000-8000-00000000005b',
          'a2000000-0000-4000-8000-000000000001', 'POL1', current_date + 30, current_date - 5, 5, 'kg', 5, 'kg', 1, 'b1000000-0000-4000-8000-00000000000b');
insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, ref_type, ref_id, effective_on, created_by)
  values ('22222222-2222-4222-8222-222222222222', 'a3000000-0000-4000-8000-000000000001', 'a4000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-0000000000b1', 'receipt', 5, 10, 'invoice_line',
          'a2000000-0000-4000-8000-000000000001', current_date - 5, 'b1000000-0000-4000-8000-00000000000b');
insert into public.price_history (tenant_id, ingredient_id, supplier_id, invoice_line_id, unit_price, base_unit, effective_on, created_by)
  values ('22222222-2222-4222-8222-222222222222', 'a3000000-0000-4000-8000-000000000001', '5b000000-0000-4000-8000-00000000005b', 'a2000000-0000-4000-8000-000000000002', 1.2, 'kg', current_date - 10, 'b1000000-0000-4000-8000-00000000000b');
insert into public.recipe_key (id, tenant_id, type, current_version, name_norm, created_by) values
  ('a5000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'batch', 1, 'spezzatino b (demo)', 'b1000000-0000-4000-8000-00000000000b'),
  ('a5000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222', 'plate', 1, 'piatto b (demo)', 'b1000000-0000-4000-8000-00000000000b');
insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, output_qty, output_unit, portions_per_batch, shelf_life_hours, created_by)
  values ('a6000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'a5000000-0000-4000-8000-000000000001', 1, now() - interval '9 days', 'Spezzatino B', 6, 'kg', 30, 72, 'b1000000-0000-4000-8000-00000000000b');
insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, created_by)
  values ('a6000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222', 'a5000000-0000-4000-8000-000000000002', 1, now() - interval '9 days', 'Piatto B', 'b1000000-0000-4000-8000-00000000000b');
insert into public.recipe_line (tenant_id, recipe_id, position, ingredient_id, sub_recipe_key, qty, unit, yield_factor, created_by) values
  ('22222222-2222-4222-8222-222222222222', 'a6000000-0000-4000-8000-000000000002', 1, null, 'a5000000-0000-4000-8000-000000000001', 1, 'porz', 1, 'b1000000-0000-4000-8000-00000000000b'),
  ('22222222-2222-4222-8222-222222222222', 'a6000000-0000-4000-8000-000000000002', 2, 'a3000000-0000-4000-8000-000000000001', null, 150, 'g', 1, 'b1000000-0000-4000-8000-00000000000b');
insert into public.batch (id, tenant_id, recipe_key, recipe_id, recipe_version, lot_code, lot_date, lot_recipe_code, lot_seq, produced_at, produced_by, output_qty, output_unit,
    portions_computed, portions_initial, shelf_life_hours, use_by, state, location_id, created_by)
  values ('a7000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'a5000000-0000-4000-8000-000000000001', 'a6000000-0000-4000-8000-000000000001', 1, '981023-LOT-1', '1998-10-23', 'LOT', 1,
    date_trunc('hour', now()) - interval '24 hours', 'b1000000-0000-4000-8000-00000000000b', 2, 'kg', 10, 10, 72, date_trunc('hour', now()) + interval '48 hours', 'fresh',
    '10000000-0000-4000-8000-0000000000b1', 'b1000000-0000-4000-8000-00000000000b');
insert into public.batch_movement (tenant_id, batch_id, type, portions, ref_type, ref_id, effective_on, created_by)
  values ('22222222-2222-4222-8222-222222222222', 'a7000000-0000-4000-8000-000000000001', 'produce', 10, 'batch', 'a7000000-0000-4000-8000-000000000001', '1998-10-23', 'b1000000-0000-4000-8000-00000000000b');
insert into public.batch_cost (batch_id, tenant_id, total_cost, unit_cost_frozen, incomplete, cost_at, created_by)
  values ('a7000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 25, 2.5, false, now(), 'b1000000-0000-4000-8000-00000000000b');
insert into public.menu_item (id, tenant_id, name, category, course_default, recipe_key, created_by, updated_by)
  values ('a8000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'Piatto B (demo)', 'Secondi', 'secondi', 'a5000000-0000-4000-8000-000000000002', 'b1000000-0000-4000-8000-00000000000b', 'b1000000-0000-4000-8000-00000000000b');
insert into public.dining_table (id, tenant_id, name, position, created_by, updated_by)
  values ('a9000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'Tavolo B (demo)', 1, 'b1000000-0000-4000-8000-00000000000b', 'b1000000-0000-4000-8000-00000000000b');
insert into public.table_session (id, tenant_id, dining_table_id, table_name, covers, opened_by, business_date, created_by, updated_by)
  values ('aa000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'a9000000-0000-4000-8000-000000000001', 'Tavolo B (demo)', 2, 'b1000000-0000-4000-8000-00000000000b', '1998-10-24',
          'b1000000-0000-4000-8000-00000000000b', 'b1000000-0000-4000-8000-00000000000b');
insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, segue, is_shared, unit_price, vat_rate, price_source, client_updated_at, created_by, updated_by)
  values ('ab000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'aa000000-0000-4000-8000-000000000001', 'a8000000-0000-4000-8000-000000000001', 'secondi', 1, false, false, 14, 10, 'menu',
          '1998-10-24 12:00+00', 'b1000000-0000-4000-8000-00000000000b', 'b1000000-0000-4000-8000-00000000000b');

select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'stock'), false, 'B: stock is off');
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'orders'), true, 'and orders is on');
select is(app.entitlement_mode('22222222-2222-4222-8222-222222222222'), 'enforce', 'in enforce');
select is(pg_temp.as_user('b', $$ select public.fire_course('aa000000-0000-4000-8000-000000000001', '{"lineIds": ["ab000000-0000-4000-8000-000000000001"]}'::jsonb) $$), 'ok',
  'SP5 test 4: fire_course is allowed (it checks orders only)');
select is((select count(*)::int from public.batch_movement where batch_id = 'a7000000-0000-4000-8000-000000000001' and type = 'consume'), 1, 'and wrote its batch consumption');
select is((select count(*)::int from public.stock_movement where ingredient_id = 'a3000000-0000-4000-8000-000000000001' and type = 'consumption'), 1, 'and its raw stock consumption (the stock ledger is never gated)');
select ok((select total_cost is not null and total_cost > 0 from public.order_line_cost where order_line_id = 'ab000000-0000-4000-8000-000000000001'), 'and froze the line''s cost');
select is((select state::text from public.order_line where id = 'ab000000-0000-4000-8000-000000000001'), 'fired', 'the line is fired');
select is(pg_temp.obs('22222222-2222-4222-8222-222222222222', 'stock'), '-', 'with no stock check logged or raised');

-- Test 7: the cron jobs skip B only (enforce), and every tenant again in observe -------------------------------------------------------------------------------------
-- alert-rules: a raw lot of 1 kg expiring tomorrow in each tenant raises raw_lot_expiring.
create function pg_temp.mk_expiring(p_tenant uuid, p_who uuid, p_n int) returns void language plpgsql as $$
declare
  v_loc uuid := gen_random_uuid();
  v_sup uuid := gen_random_uuid();
  v_inv uuid := gen_random_uuid();
  v_line uuid := gen_random_uuid();
  v_ing uuid := gen_random_uuid();
  v_lot uuid := gen_random_uuid();
begin
  insert into public.location (id, tenant_id, name) values (v_loc, p_tenant, 'Cella ' || p_n || ' (demo)');
  insert into public.supplier (id, tenant_id, name, vat_number) values (v_sup, p_tenant, 'Fornitore ' || p_n || ' (demo)', case p_n when 1 then 'IT44444444440' else 'IT33333333335' end);
  insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, supplier_id)
    values (v_inv, p_tenant, p_tenant || '/2026/' || v_inv || '.pdf', 'application/pdf', 2048, 'review', v_sup);
  insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price, line_amount, field_confidence, extracted)
    values (v_line, p_tenant, v_inv, 1, 'Riga demo', 1, 10, 10, '{}', '{}');
  insert into public.ingredient (id, tenant_id, name, base_unit, is_stock) values (v_ing, p_tenant, 'Latte ' || p_n || ' (demo)', 'kg', true);
  insert into public.raw_lot (id, tenant_id, ingredient_id, location_id, supplier_id, invoice_line_id, lot_code, expiry, received_on, qty_received, base_unit, source_qty, source_unit, base_factor, created_by)
    values (v_lot, p_tenant, v_ing, v_loc, v_sup, v_line, 'LAT' || p_n, current_date + 1, current_date - 5, 1, 'kg', 1, 'kg', 1, p_who);
  insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, ref_type, ref_id, effective_on, created_by)
    values (p_tenant, v_ing, v_lot, v_loc, 'receipt', 1, 10, 'invoice_line', v_line, current_date - 5, p_who);
end
$$;
select pg_temp.mk_expiring('11111111-1111-4111-8111-111111111111', 'a1000000-0000-4000-8000-00000000000a', 1);
select pg_temp.mk_expiring('22222222-2222-4222-8222-222222222222', 'b1000000-0000-4000-8000-00000000000b', 2);
select is((public.alert_rules_run(now()) ->> 'ok')::boolean, true, 'the hourly alert job runs');
select is((select count(*)::int from public.alert where tenant_id = '11111111-1111-4111-8111-111111111111' and kind = 'raw_lot_expiring'), 1, 'SP5 test 7: A (alerts on) got its expiry alert');
select is((select count(*)::int from public.alert where tenant_id = '22222222-2222-4222-8222-222222222222' and kind = 'raw_lot_expiring'), 0, 'B (alerts off, enforce) got none: the job skipped it');
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('22222222-2222-4222-8222-222222222222', 'observe');
select public.alert_rules_run(now() + interval '1 minute');
select is((select count(*)::int from public.alert where tenant_id = '22222222-2222-4222-8222-222222222222' and kind = 'raw_lot_expiring'), 1, 'in observe B is not skipped');
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('22222222-2222-4222-8222-222222222222', 'enforce');

-- extraction: a received invoice in each tenant; invoices (so invoices.extraction) is off for B.
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, created_at) values
  ('e5000000-0000-4000-8000-0000000000e5', '22222222-2222-4222-8222-222222222222', '22222222-2222-4222-8222-222222222222' || '/2026/e5000000-0000-4000-8000-0000000000e5.pdf', 'application/pdf', 2048, 'received', now() - interval '2 days'),
  ('e6000000-0000-4000-8000-0000000000e6', '11111111-1111-4111-8111-111111111111', '11111111-1111-4111-8111-111111111111' || '/2026/e6000000-0000-4000-8000-0000000000e6.pdf', 'application/pdf', 2048, 'received', now() - interval '1 day');
create function pg_temp.claim_extraction() returns text language plpgsql as $$
declare
  v_ids text;
begin
  set local role service_role;
  select coalesce(string_agg(c.id::text, ','), '-') into v_ids from public.extraction_claim(300, 3) c where c.id in ('e5000000-0000-4000-8000-0000000000e5', 'e6000000-0000-4000-8000-0000000000e6');
  reset role;
  return v_ids;
end
$$;
select is(pg_temp.claim_extraction(), 'e6000000-0000-4000-8000-0000000000e6', 'the extraction cron claims A''s older-by-one-day invoice, not B''s older one (B is skipped)');
select is(pg_temp.claim_extraction(), '-', 'and has nothing else to claim');
select is((select status from public.invoice where id = 'e5000000-0000-4000-8000-0000000000e5'), 'received', 'B''s invoice waits, untouched');

-- reservation-mail: a queued mail in each tenant.
create function pg_temp.mk_mail(p_n integer, p_tenant uuid) returns void language plpgsql as $$
begin
  insert into public.reservation (tenant_id, id, status, business_date, service_key, starts_at, ends_at, party, privacy_notice_version, privacy_ack_at)
    values (p_tenant, ('c0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid, 'pending', '1998-11-20', 'cena', '1998-11-20 19:00+00', '1998-11-20 21:00+00', 4, 'v1', '1998-11-08 09:00+00');
  insert into public.reservation_contact (tenant_id, reservation_id, name, phone, email, locale)
    values (p_tenant, ('c0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid, 'Cliente Demo', '390000000001', 'cliente.demo@example.com', 'en');
  insert into public.reservation_email (tenant_id, id, reservation_id, kind, next_attempt_at)
    values (p_tenant, ('d0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid, ('c0000000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid, 'received', now() - interval '1 hour');
end
$$;
select pg_temp.mk_mail(2, '22222222-2222-4222-8222-222222222222');
select is(app.reservation_mail_due(), false, 'only B has a mail due: the wake stays asleep');
select pg_temp.mk_mail(1, '11111111-1111-4111-8111-111111111111');
select is(app.reservation_mail_due(), true, 'with A''s mail due it wakes');
select is((select count(*)::int from jsonb_array_elements(app.reservation_mail_claim_at(10, now()))), 1, 'the claim hands out one mail');
select is((select string_agg(tenant_id::text || ' ' || status, ', ' order by tenant_id) from public.reservation_email), '11111111-1111-4111-8111-111111111111' || ' sending, ' || '22222222-2222-4222-8222-222222222222' || ' queued', 'A''s; B''s stays queued');

-- web push (delivers new reservations): a delivery in each tenant.
insert into public.push_subscription (tenant_id, app_user_id, endpoint, p256dh, auth) values
  ('11111111-1111-4111-8111-111111111111', 'a1000000-0000-4000-8000-00000000000a', 'https://updates.push.services.mozilla.com/wpush/v2/fake-a', 'B' || repeat('A', 86), repeat('A', 22)),
  ('22222222-2222-4222-8222-222222222222', 'b1000000-0000-4000-8000-00000000000b', 'https://updates.push.services.mozilla.com/wpush/v2/fake-b', 'B' || repeat('A', 86), repeat('A', 22));
insert into public.push_outbox (tenant_id, id, kind, business_date) values
  ('22222222-2222-4222-8222-222222222222', 'ca000000-0000-4000-8000-0000000000bb', 'reservation.new', '1998-11-20'),
  ('11111111-1111-4111-8111-111111111111', 'ca000000-0000-4000-8000-0000000000aa', 'reservation.new', '1998-11-20');
insert into public.push_delivery (tenant_id, outbox_id, subscription_id, next_attempt_at)
  select tenant_id, case when tenant_id = '22222222-2222-4222-8222-222222222222' then 'ca000000-0000-4000-8000-0000000000bb' else 'ca000000-0000-4000-8000-0000000000aa' end::uuid, id, now() - interval '1 hour'
    from public.push_subscription where endpoint like '%fake-%';
select is((select count(*)::int from jsonb_array_elements(app.push_claim_at(10, now()))), 1, 'the push claim hands out one delivery');
select is((select string_agg(tenant_id::text || ' ' || status, ', ' order by tenant_id) from public.push_delivery), '11111111-1111-4111-8111-111111111111' || ' sending, ' || '22222222-2222-4222-8222-222222222222' || ' queued', 'A''s; B''s stays queued');
update public.push_delivery set status = 'sent' where tenant_id = '11111111-1111-4111-8111-111111111111';
select is(app.push_due(), false, 'with only B''s delivery left the push wake stays asleep');

-- Integrity and housekeeping jobs are not skipped: exactly the six expected functions (and the service wrapper) mention feature_skipped.
select is((select string_agg(n.nspname || '.' || p.proname, ', ' order by n.nspname, p.proname) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname in ('app', 'public') and position('feature_skipped' in p.prosrc) > 0),
  'app.alert_rules_body, app.extraction_due, app.push_claim_at, app.push_due, app.reservation_mail_claim_at, app.reservation_mail_due, public.extraction_claim, public.feature_skipped' /* re-pinned on purpose by SP5 (PR 3, lead §11 b; was without app.extraction_due): the extraction wake skips a tenant whose extraction is off in enforce */,
  'only the alert, mail, push and extraction jobs (and the wrapper of the helper) ask for a feature');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'app' and p.proname in ('rollup_daily_kpi', 'ledger_checks_body', 'run_ledger_invariants', 'purge_auth_data', 'run_reservation_retention', 'run_mfa_failure_retention')), 6,
  'the six housekeeping functions exist (so the next check is not vacuous)');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'app' and p.proname in ('rollup_daily_kpi', 'ledger_checks_body', 'run_ledger_invariants', 'purge_auth_data', 'run_reservation_retention', 'run_mfa_failure_retention')
              and (position('feature_skipped' in p.prosrc) > 0 or position('require_feature' in p.prosrc) > 0)), 0,
  'kpi-rollup, ledger-invariants, auth-purge and the retention jobs never ask for a feature');

-- The trigger gates tenant tokens only: a connector token and a platform_staff token are not tenant writes (enforce, costing off for B).
create function pg_temp.as_claims(p_claims jsonb, p_role text, p_stmt text) returns text language plpgsql as $$
declare
  state text;
  msg text;
begin
  perform pg_temp.unmark();
  perform set_config('request.jwt.claims', p_claims::text, true);
  execute format('set local role %I', p_role);
  execute p_stmt;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return 'ok';
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  get stacked diagnostics state = returned_sqlstate, msg = message_text;
  return state || ' ' || msg;
end
$$;
select is(app.entitlement_mode('22222222-2222-4222-8222-222222222222'), 'enforce', 'B is in enforce');
select isnt(pg_temp.as_claims(jsonb_build_object('sub', 'b0000000-0000-4000-8000-00000000000b', 'role', 'authenticated', 'tenant_id', '22222222-2222-4222-8222-222222222222', 'app_role', 'owner', 'aal', 'aal2', 'client_id', 'client-claude'),
  'authenticated', $$ insert into public.cost_centre (name) values ('Bar C (demo)') $$), 'P0001 feature_disabled',
  'a connector token (client_id) is not gated by the trigger: it reaches its own guards (connector grants and RLS), never a tenant feature check');
select is(pg_temp.as_claims(jsonb_build_object('sub', 'b0000000-0000-4000-8000-00000000000b', 'role', 'platform_staff'),
  'platform_staff', $$ insert into public.cost_centre (tenant_id, name) values ('22222222-2222-4222-8222-222222222222', 'Bar P (demo)') $$), '42501 permission denied for table cost_centre',
  'a platform_staff token is not a tenant write either (the trigger only gates role authenticated); its own privileges decide');
select is(pg_temp.obs('22222222-2222-4222-8222-222222222222', 'costing'), 'table:cost_centre 1', 'and neither logged an observation');

-- Review of PR 2: apply_op is the orders feature. Every comanda write of the screens goes through the outbox and apply_op, so offline off must not stop it.
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code) values ('22222222-2222-4222-8222-222222222222', 'offline', false, 'test_off');
insert into public.dining_table (id, tenant_id, name, position, created_by, updated_by)
  values ('a9000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222', 'Tavolo B2 (demo)', 2, 'b1000000-0000-4000-8000-00000000000b', 'b1000000-0000-4000-8000-00000000000b');
create function pg_temp.sync_open(p_session uuid) returns text language sql as $$
  select pg_temp.as_user('b', format($q$ select public.apply_op(%L::jsonb) $q$, jsonb_build_object('opId', gen_random_uuid(), 'seq', 1, 'kind', 'open_table', 'clientTs', to_char(clock_timestamp() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
    'userId', 'b1000000-0000-4000-8000-00000000000b', 'payload', jsonb_build_object('tableId', 'a9000000-0000-4000-8000-000000000002', 'sessionId', p_session, 'covers', 2))))
$$;
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'offline'), false, 'B: offline is off');
select is(app.feature_enabled('22222222-2222-4222-8222-222222222222', 'orders'), true, 'orders is on');
select is(pg_temp.sync_open('ac000000-0000-4000-8000-000000000001'), 'ok', 'enforce, orders on, offline off: apply_op applies the op');
select is((select count(*)::int from public.table_session where id = 'ac000000-0000-4000-8000-000000000001'), 1, 'and the session was opened');
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code) values ('22222222-2222-4222-8222-222222222222', 'orders', false, 'test_off');
select is(pg_temp.sync_open('ac000000-0000-4000-8000-000000000002'), 'P0001 feature_disabled', 'orders off: apply_op is refused');
select is((select count(*)::int from public.table_session where id = 'ac000000-0000-4000-8000-000000000002'), 0, 'and nothing was opened');

select * from finish();
rollback;
