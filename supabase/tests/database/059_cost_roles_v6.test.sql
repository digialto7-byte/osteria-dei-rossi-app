-- M8 step 5 (V6.1, Q16 = V6): the chef reads no euro cost anywhere, and the waiter nothing. A catalogue
-- scan over everything the chef can read: every public relation, every public function whose name
-- speaks of cost, margin or price. Fixture: one row in every public table (as 004), so the scan is not
-- vacuous. The only cost-derived read left to the chef is plate_margins_pct (percentages), and the
-- only price he reads is recipe_price (sale_price, target_gp_pct), which M7 granted him.
-- Fixed costs: owner and admin since the founder decision of 2026-12-02 (was the owner's alone); chef and waiter none.
begin;
create extension if not exists pgtap with schema extensions;
select plan(29);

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
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111',
   'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo'),
  ('b1000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222',
   'b0000000-0000-4000-8000-00000000000b', 'owner', 'Titolare B Demo'),
  ('c1000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111',
   'c0000000-0000-4000-8000-00000000000c', 'chef', 'Chef Demo'),
  ('d1000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111',
   'd0000000-0000-4000-8000-00000000000d', 'waiter', 'Cameriere Demo'),
  ('f1000000-0000-4000-8000-00000000000f', '11111111-1111-4111-8111-111111111111',
   'f0000000-0000-4000-8000-00000000000f', 'admin', 'Supporto Demo');
-- M1 master data (one row per table).
insert into public.location (tenant_id, name) values ('11111111-1111-4111-8111-111111111111', 'Cella');
insert into public.ingredient (id, tenant_id, name, base_unit, allergens) values
  ('1a000000-0000-4000-8000-00000000001a', '11111111-1111-4111-8111-111111111111', 'Manzo', 'kg', '{}');
insert into public.supplier (id, tenant_id, name, vat_number) values
  ('5a000000-0000-4000-8000-00000000005a', '11111111-1111-4111-8111-111111111111',
   'Fornitore Demo Srl', 'IT12345678903');
insert into public.supplier_item (id, tenant_id, supplier_id, ingredient_id, supplier_code, pack_qty,
                                  pack_unit, last_price)
  values ('51000000-0000-4000-8000-000000000051', '11111111-1111-4111-8111-111111111111', '5a000000-0000-4000-8000-00000000005a',
          '1a000000-0000-4000-8000-00000000001a', 'MAN-1', 1, 'kg', 12.5);

-- M2 invoices.
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, original_filename)
  values ('e1000000-0000-4000-8000-0000000000e1', '11111111-1111-4111-8111-111111111111',
          '11111111-1111-4111-8111-111111111111/2026/e1000000-0000-4000-8000-0000000000e1.pdf',
          'application/pdf', 2048, 'fattura.pdf');

-- M4 cost centres.
insert into public.cost_centre (id, tenant_id, name)
  values ('c5000000-0000-4000-8000-0000000000c5', '11111111-1111-4111-8111-111111111111', 'Pulizie');

-- P2-7 S3: the per-rate VAT summary row of the invoice (the fixture needs a row in every public table).
insert into public.invoice_vat_summary (tenant_id, invoice_id, position, vat_rate, taxable, tax)
  values ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', 1, 10, 25.50, 2.55);
-- Opening stock step 5: one operation and one draft line (the fixture needs a row in every public table).
insert into public.stock_opening (tenant_id, location_id, effective_on, request_id, line_count, created_by)
  select '11111111-1111-4111-8111-111111111111', (select id from public.location where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1),
         '2000-01-01', gen_random_uuid(), 1, (select id from public.app_user where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1);
insert into public.opening_draft_line (id, tenant_id, location_id, ingredient_id, qty, unit_cost, created_by, updated_by)
  select gen_random_uuid(), '11111111-1111-4111-8111-111111111111', (select id from public.location where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1),
         '1a000000-0000-4000-8000-00000000001a', 1, 12.5, u.id, u.id
    from (select id from public.app_user where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1) u;
-- SP5 PR 1: one override and one mode event (the subscription event comes from the tenant insert trigger); the fixture needs a row in every public table.
insert into public.tenant_feature_override (tenant_id, feature_key, enabled, reason_code)
  values ('11111111-1111-4111-8111-111111111111', 'reservations', true, 'fixture');
insert into public.tenant_entitlement_mode_event (tenant_id, mode) values ('11111111-1111-4111-8111-111111111111', 'observe');
-- MCP connector PR 1 (steps 3 and 4): one switch event and one grant (the fixture needs a row in every public table).
insert into public.tenant_connector_event (tenant_id, enabled, created_by)
  select '11111111-1111-4111-8111-111111111111', true, u.id from (select id from public.app_user where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1) u;
insert into public.connector_grant (tenant_id, auth_id, app_user_id, client_id, client_name, expires_at)
  select '11111111-1111-4111-8111-111111111111', u.auth_id, u.id, 'client-fixture', 'Claude', clock_timestamp() + interval '30 days'
    from (select id, auth_id from public.app_user where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1) u;
-- Invoice fixed costs (December 2026): one link of the fixture invoice (the fixture needs a row in every public table).
insert into public.invoice_fixed_cost_link (tenant_id, invoice_id, category, created_by)
  select '11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', 'utilities', u.id
    from (select id from public.app_user where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1) u;

-- M3 extracted invoice lines, with the M4 review states: a mapped line (position 1), a non-stock
-- line (position 2), and a split line with one child (position 3).
insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price,
                                 line_amount, field_confidence, extracted, unit, suggested_unit,
                                 ingredient_id, supplier_item_id, suggested_ingredient_id,
                                 suggested_supplier_item_id, mapping_source, credit_qty,
                                 corrected_fields, reviewed_at)
  values ('a2000000-0000-4000-8000-0000000000a1', '11111111-1111-4111-8111-111111111111',
          'e1000000-0000-4000-8000-0000000000e1', 1, 'Manzo fesa', 2, 12.75, 25.5, '{}', '{}',
          'kg', 'kg', '1a000000-0000-4000-8000-00000000001a',
          '51000000-0000-4000-8000-000000000051', '1a000000-0000-4000-8000-00000000001a',
          '51000000-0000-4000-8000-000000000051', 'auto', 1, '{qty}', now());
insert into public.invoice_line (tenant_id, invoice_id, position, raw_description, qty, unit_price,
                                 line_amount, field_confidence, extracted, is_stock, cost_centre_id)
  values ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', 2,
          'Detersivo piatti', 1, 8, 8, '{}', '{}', false, 'c5000000-0000-4000-8000-0000000000c5');
insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price,
                                 line_amount, field_confidence, extracted, split_at)
  values ('a2000000-0000-4000-8000-0000000000a3', '11111111-1111-4111-8111-111111111111',
          'e1000000-0000-4000-8000-0000000000e1', 3, 'Olio', 3, 10, 30, '{}', '{}', now());
insert into public.invoice_line (tenant_id, invoice_id, position, sub_position, parent_line_id,
                                 raw_description, qty, unit_price, line_amount, field_confidence,
                                 extracted)
  values ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', 3, 1,
          'a2000000-0000-4000-8000-0000000000a3', 'Olio', 1, 10, 10, '{}', '{}');

-- M5 review fix round 3: a duplicate decision (owner/admin only). Needs a second invoice.
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, original_filename)
  values ('e2000000-0000-4000-8000-0000000000e2', '11111111-1111-4111-8111-111111111111',
          '11111111-1111-4111-8111-111111111111/2026/e2000000-0000-4000-8000-0000000000e2.pdf',
          'application/pdf', 2048, 'fattura2.pdf');
insert into public.invoice_duplicate_decision (tenant_id, invoice_id, other_id, decided_by)
  values ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1',
          'e2000000-0000-4000-8000-0000000000e2', (select id from public.app_user limit 1));

-- M5 audit events (owner/admin only).
insert into public.audit_event (tenant_id, entity_type, entity_id, action, after, created_by)
  values ('11111111-1111-4111-8111-111111111111', 'invoice', 'e1000000-0000-4000-8000-0000000000e1',
          'invoice.approved', '{"status":"approved"}', (select id from public.app_user limit 1));

-- M6 alert (the owner reads it; a waiter has no policy, so nothing of it is visible to the waiter).
insert into public.alert (tenant_id, kind, entity_type, entity_id, business_date, severity, audience_roles,
                          cost_bearing, payload)
  values ('11111111-1111-4111-8111-111111111111', 'test_alert', 'tenant',
          '11111111-1111-4111-8111-111111111111', '1998-11-02', 'info', '{owner}', false, '{}');

-- M5 stock ledger: a lot (chef-readable, no cost) and its receipt movement (owner/admin only).
insert into public.raw_lot (id, tenant_id, ingredient_id, location_id, supplier_id, invoice_line_id,
                            received_on, qty_received, base_unit, source_qty, source_unit,
                            base_factor, created_by)
  values ('10700000-0000-4000-8000-0000000000a1', '11111111-1111-4111-8111-111111111111',
          '1a000000-0000-4000-8000-00000000001a', (select id from public.location limit 1),
          '5a000000-0000-4000-8000-00000000005a', 'a2000000-0000-4000-8000-0000000000a1',
          '1998-09-29', 2, 'kg', 2, 'kg', 1, (select id from public.app_user limit 1));
insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty,
                                   unit_cost, ref_type, ref_id, effective_on, created_by)
  values ('11111111-1111-4111-8111-111111111111', '1a000000-0000-4000-8000-00000000001a',
          '10700000-0000-4000-8000-0000000000a1', (select id from public.location limit 1),
          'receipt', 2, 12.75, 'invoice_line', 'a2000000-0000-4000-8000-0000000000a1',
          '1998-09-29', (select id from public.app_user limit 1));

-- M5 price history and payable (owner/admin only).
insert into public.price_history (tenant_id, ingredient_id, supplier_id, supplier_item_id,
                                  invoice_line_id, unit_price, base_unit, effective_on, created_by)
  values ('11111111-1111-4111-8111-111111111111', '1a000000-0000-4000-8000-00000000001a',
          '5a000000-0000-4000-8000-00000000005a', '51000000-0000-4000-8000-000000000051',
          'a2000000-0000-4000-8000-0000000000a1', 12.75, 'kg', '1998-09-29',
          (select id from public.app_user limit 1));
insert into public.payable (tenant_id, invoice_id, supplier_id, gross_amount, credited_amount, amount,
                            due_date, due_date_source, created_by)
  values ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1',
          '5a000000-0000-4000-8000-00000000005a', 28.05, 0, 28.05, '1998-10-29', 'supplier_terms',
          (select id from public.app_user limit 1));

-- M7 recipes: a stew batch, a plate that uses it, and the plate's price (readable by owner, admin and
-- chef under Q16 = V6; the waiter reads none of it).
insert into public.recipe_key (id, tenant_id, type, current_version, name_norm, created_by) values
  ('ec000000-0000-4000-8000-0000000000e1', '11111111-1111-4111-8111-111111111111', 'batch', 1,
   'spezzatino (demo)', (select id from public.app_user limit 1)),
  ('ec000000-0000-4000-8000-0000000000e2', '11111111-1111-4111-8111-111111111111', 'plate', 1,
   'spezzatino con polenta (demo)', (select id from public.app_user limit 1));
insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, output_qty, output_unit,
                           portions_per_batch, shelf_life_hours, created_by) values
  ('ed000000-0000-4000-8000-0000000000d1', '11111111-1111-4111-8111-111111111111',
   'ec000000-0000-4000-8000-0000000000e1', 1, now(), 'Spezzatino (demo)', 6, 'kg', 30, 72,
   (select id from public.app_user limit 1));
insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, created_by) values
  ('ed000000-0000-4000-8000-0000000000d2', '11111111-1111-4111-8111-111111111111',
   'ec000000-0000-4000-8000-0000000000e2', 1, now(), 'Spezzatino con polenta (demo)',
   (select id from public.app_user limit 1));
insert into public.recipe_line (tenant_id, recipe_id, position, ingredient_id, qty, unit, created_by)
  values ('11111111-1111-4111-8111-111111111111', 'ed000000-0000-4000-8000-0000000000d1', 1,
          '1a000000-0000-4000-8000-00000000001a', 5, 'kg', (select id from public.app_user limit 1));
insert into public.recipe_price (recipe_id, tenant_id, sale_price, target_gp_pct, created_by)
  values ('ed000000-0000-4000-8000-0000000000d2', '11111111-1111-4111-8111-111111111111', 12, 70,
          (select id from public.app_user limit 1));

-- M8 cost basis history and fixed costs (owner/admin only; the waiter has no policy).
insert into public.ingredient_cost_basis (tenant_id, ingredient_id, basis, valid_from, created_by)
  values ('11111111-1111-4111-8111-111111111111', '1a000000-0000-4000-8000-00000000001a', 'last_price',
          now(), (select id from public.app_user limit 1));
insert into public.fixed_cost_period (tenant_id, month, rent, labour, utilities, created_by)
  values ('11111111-1111-4111-8111-111111111111', '1998-10-01', 3000, 9000, 1500,
          (select id from public.app_user limit 1));

-- M14 batch ledger: a batch of the stew, its raw input (a consumption of the fixture lot), the produce movement
-- (readable by owner, admin and chef; the waiter reads none) and the frozen cost (owner and admin only).
insert into public.stock_movement (id, tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost,
                                   ref_type, ref_id, effective_on, created_by)
  values ('0e000000-0000-4000-8000-0000000000c1', '11111111-1111-4111-8111-111111111111',
          '1a000000-0000-4000-8000-00000000001a', '10700000-0000-4000-8000-0000000000a1',
          (select id from public.location limit 1), 'consumption', -1, 12.75, 'batch',
          'ba000000-0000-4000-8000-0000000000b1', '1998-10-01', (select id from public.app_user limit 1));
insert into public.batch (id, tenant_id, recipe_key, recipe_id, recipe_version, lot_code, lot_date, lot_recipe_code,
                          lot_seq, produced_at, produced_by, output_qty, output_unit, portions_computed,
                          portions_initial, shelf_life_hours, use_by, location_id, created_by)
  values ('ba000000-0000-4000-8000-0000000000b1', '11111111-1111-4111-8111-111111111111',
          'ec000000-0000-4000-8000-0000000000e1', 'ed000000-0000-4000-8000-0000000000d1', 1, '981001-SPEZZA-1',
          '1998-10-01', 'SPEZZA', 1, '1998-10-01T08:00Z', (select id from public.app_user limit 1), 6.2, 'kg', 31, 31,
          72, '1998-10-04T08:00Z', (select id from public.location limit 1), (select id from public.app_user limit 1));
insert into public.batch_input (tenant_id, batch_id, ingredient_id, location_id, raw_lot_id, qty, stock_movement_id,
                                created_by)
  values ('11111111-1111-4111-8111-111111111111', 'ba000000-0000-4000-8000-0000000000b1',
          '1a000000-0000-4000-8000-00000000001a', (select id from public.location limit 1),
          '10700000-0000-4000-8000-0000000000a1', 1, '0e000000-0000-4000-8000-0000000000c1',
          (select id from public.app_user limit 1));
insert into public.batch_movement (tenant_id, batch_id, type, portions, ref_type, ref_id, effective_on, created_by)
  values ('11111111-1111-4111-8111-111111111111', 'ba000000-0000-4000-8000-0000000000b1', 'produce', 31, 'batch',
          'ba000000-0000-4000-8000-0000000000b1', '1998-10-01', (select id from public.app_user limit 1));
insert into public.batch_cost (batch_id, tenant_id, total_cost, unit_cost_frozen, incomplete, cost_at, created_by)
  values ('ba000000-0000-4000-8000-0000000000b1', '11111111-1111-4111-8111-111111111111', 12.75, 0.4113, false,
          '1998-10-01T08:00Z', (select id from public.app_user limit 1));


-- M13 counts: a session and a line with its entry (quantities only; owner, admin and chef read them).
insert into public.count_session (id, tenant_id, location_id, type, started_by)
  values ('51000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
          (select id from public.location where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1),
          'daily', 'a1000000-0000-4000-8000-00000000000a');
insert into public.count_line (tenant_id, session_id, ingredient_id, position, expected_qty, counted_qty,
                               entered_at, entered_by, created_by)
  values ('11111111-1111-4111-8111-111111111111', '51000000-0000-4000-8000-000000000001',
          '1a000000-0000-4000-8000-00000000001a', 1, 2, 1.5, now(), 'a1000000-0000-4000-8000-00000000000a',
          'a1000000-0000-4000-8000-00000000000a');

-- M8 price_variance alert (cost-bearing, owner only; the kind is registered by step 7, so here only if absent).
insert into app.alert_kind (kind, cost_bearing, default_severity, default_audience)
  values ('price_variance', true, 'warning', '{owner}') on conflict do nothing;
insert into public.alert (tenant_id, kind, entity_type, entity_id, business_date, severity, audience_roles,
                          cost_bearing, payload)
  values ('11111111-1111-4111-8111-111111111111', 'price_variance', 'price_history',
          '11111111-1111-4111-8111-111111111111', '1998-11-02', 'warning', '{owner}', true,
          '{"change_pct":11}');

-- M11 staff auth (owner/admin only; the waiter has no policy, and auth_attempt/staff_session have no API reader).
insert into public.venue_device (id, tenant_id, label, token_hash, created_by)
  values ('d2000000-0000-4000-8000-0000000000d2', '11111111-1111-4111-8111-111111111111',
          'Telefono sala (demo)', repeat('c', 64), (select id from public.app_user limit 1));
insert into public.device_enrolment (tenant_id, label, code_hash, expires_at, created_by)
  values ('11111111-1111-4111-8111-111111111111', 'Tablet cucina (demo)', repeat('b', 64),
          now() + interval '15 minutes', (select id from public.app_user limit 1));
insert into public.auth_attempt (tenant_id, device_id, app_user_id, outcome, finished_at)
  values ('11111111-1111-4111-8111-111111111111', 'd2000000-0000-4000-8000-0000000000d2',
          (select id from public.app_user limit 1), 'failure', now());
insert into public.staff_session (tenant_id, app_user_id, device_id, auth_session_id, ends_at)
  values ('11111111-1111-4111-8111-111111111111', (select id from public.app_user limit 1),
          'd2000000-0000-4000-8000-0000000000d2', '5e000000-0000-4000-8000-0000000000e5',
          now() + interval '1 day');

-- M15 staff meals: a rule on the stew batch and one confirmation (quantities only; owner, admin and chef read them).
insert into public.staff_meal_rule (id, tenant_id, recipe_key, default_count, created_by, updated_by)
  values ('5e000000-0000-4000-8000-0000000000a1', '11111111-1111-4111-8111-111111111111',
          'ec000000-0000-4000-8000-0000000000e1', 2, (select id from public.app_user limit 1),
          (select id from public.app_user limit 1));
insert into public.staff_meal_confirmation (tenant_id, rule_id, business_date, count, created_by)
  values ('11111111-1111-4111-8111-111111111111', '5e000000-0000-4000-8000-0000000000a1', '1998-10-24', 2,
          (select id from public.app_user limit 1));

-- M17 menu and tables (owner/admin only; the waiter reads them through definer functions, never directly).
insert into public.menu_item (id, tenant_id, name, category, course_default, recipe_key, created_by, updated_by)
  values ('11000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
          'Spezzatino con polenta (demo)', 'Secondi', 'secondi', 'ec000000-0000-4000-8000-0000000000e2',
          (select id from public.app_user limit 1), (select id from public.app_user limit 1));
insert into public.menu_item_price (tenant_id, menu_item_id, price, vat_rate, created_by)
  values ('11111111-1111-4111-8111-111111111111', '11000000-0000-4000-8000-000000000001', 14, 10,
          (select id from public.app_user limit 1));
insert into public.dining_table (id, tenant_id, name, position, created_by, updated_by)
  values ('13000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'Tavolo 1 (demo)', 1,
          (select id from public.app_user limit 1), (select id from public.app_user limit 1));
insert into public.sale_settings (tenant_id, coperto_amount, coperto_vat_rate, created_by, updated_by)
  values ('11111111-1111-4111-8111-111111111111', 1.5, 10, (select id from public.app_user limit 1),
          (select id from public.app_user limit 1));
insert into public.table_session (id, tenant_id, dining_table_id, table_name, covers, opened_by, business_date,
                                  coperto_amount, coperto_vat_rate, created_by, updated_by)
  values ('14000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
          '13000000-0000-4000-8000-000000000001', 'Tavolo 1 (demo)', 4, (select id from public.app_user limit 1),
          '1998-10-24', 1.5, 10, (select id from public.app_user limit 1), (select id from public.app_user limit 1));
insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, unit_price, vat_rate, price_source,
                               client_updated_at, created_by, updated_by)
  values ('15000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
          '14000000-0000-4000-8000-000000000001', '11000000-0000-4000-8000-000000000001', 'secondi', 1, 14, 10, 'menu',
          '1998-10-24 12:00+00', (select id from public.app_user limit 1), (select id from public.app_user limit 1));

-- M19 order_line_cost (owner/admin read it; the waiter and the chef read no row).
insert into public.order_line_cost (order_line_id, tenant_id, recipe_id, total_cost, unit_cost_at_sale, incomplete, cost_at,
                                    created_by)
  values ('15000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', null, null, null, true,
          '1998-10-24 12:00+00', (select id from public.app_user limit 1));

-- M20 applied_op (no API role reads it: the waiter, the chef, the owner and the admin get no grant and no policy).
insert into public.applied_op (tenant_id, op_id, user_id, kind, seq, client_ts, received_at, outcome, payload_hash, result, created_by)
  select '11111111-1111-4111-8111-111111111111', '0a000000-0000-4000-8000-000000000001', u.id, 'add_line', 1, '1998-10-24 12:00+00',
         '1998-10-24 12:00+00', 'applied', repeat('a', 64), '{}', u.id
    from public.app_user u where u.tenant_id = '11111111-1111-4111-8111-111111111111' limit 1;

-- M21 closing details on table_session (owner/admin read them; a waiter's session fixtures stay unreadable) and day_close (owner/admin only).
insert into public.table_session (tenant_id, dining_table_id, table_name, covers, opened_by, business_date, closed_at, closed_by,
                                  closed_business_date, receipt_type, receipt_number, payment_type, total, created_by, updated_by)
  values ('11111111-1111-4111-8111-111111111111', '13000000-0000-4000-8000-000000000001', 'Tavolo 1 (demo)', 2,
          (select id from public.app_user limit 1), '1998-10-23', '1998-10-23 21:00+00', (select id from public.app_user limit 1),
          '1998-10-23', 'scontrino', '0012-0034', 'card', 30.00, (select id from public.app_user limit 1), (select id from public.app_user limit 1));
insert into public.day_close (tenant_id, business_date, register_total, created_by)
  values ('11111111-1111-4111-8111-111111111111', '1998-10-23', 30.00, (select id from public.app_user limit 1));

-- M22 daily_kpi (owner/admin read it; the waiter and the chef read no row) and dashboard_open (the owner's weekly counter, same rule).
insert into public.daily_kpi (tenant_id, business_date, tables, covers, revenue_gross, items_net, coperto_net, plates, costed_net, food_cost, uncosted_net,
                              unmapped_plates, incomplete_plates, covers_by_hour)
  values ('11111111-1111-4111-8111-111111111111', '1998-10-23', 1, 2, 30.00, 27.2727, 0, 2, 27.2727, 8.40, 0, 0, 0, array_fill(0, array[24]));
insert into public.dashboard_open (tenant_id, app_user_id, iso_week, opens)
  values ('11111111-1111-4111-8111-111111111111', (select id from public.app_user limit 1), '1998-10-19', 1);
-- M19b kitchen_event (owner/admin read it; the chef and the waiter read no row).
insert into public.kitchen_event (tenant_id, subject, action, cause, order_line_id, created_by)
  values ('11111111-1111-4111-8111-111111111111', 'line', 'done', 'tap', '15000000-0000-4000-8000-000000000001',
          (select id from public.app_user limit 1));

-- Comanda per uscita uscita_call (owner/admin read it; the chef and the waiter read no row). Added on purpose by comanda-uscite (step 3).
insert into public.uscita_call (tenant_id, table_session_id, uscita, called_at, called_by, cause)
  values ('11111111-1111-4111-8111-111111111111', '14000000-0000-4000-8000-000000000001', 2, '1998-10-23 20:00+00',
          (select id from public.app_user limit 1), 'call');

-- M23 menu_push (owner/admin read it; the chef and the waiter read no row).
insert into public.menu_push (tenant_id, menu_item_id, action, push_until, push_price, created_by)
  values ('11111111-1111-4111-8111-111111111111', '11000000-0000-4000-8000-000000000001', 'start', '1998-10-24 23:00+00', 12.00,
          (select id from public.app_user limit 1));

-- M25c service_schedule and service_override (owner/admin read them; the chef and the waiter read no row).
insert into public.service_schedule (tenant_id, periods, created_by)
  values ('11111111-1111-4111-8111-111111111111', app.default_service_periods(), (select id from public.app_user where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1));
insert into public.service_override (tenant_id, table_session_id, service_key, created_by)
  values ('11111111-1111-4111-8111-111111111111', (select id from public.table_session where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1), 'cena',
          (select id from public.app_user where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1));

-- Reservations: a booking with its contact, event, e-mail and assignment on the fixture table, a group with that table, the bookable flag and the settings
-- (the reservation, its contact, assignments and events are readable by the waiter: no column names a cost; the rest is owner/admin only).
insert into public.reservation (id, tenant_id, business_date, service_key, starts_at, ends_at, party, privacy_notice_version, privacy_ack_at)
  values ('e1000000-0000-4000-8000-0000000000e1', '11111111-1111-4111-8111-111111111111', '1998-10-24', 'cena', '1998-10-24 19:00+00', '1998-10-24 21:00+00', 2, 'v1', '1998-10-20 10:00+00');
insert into public.reservation_contact (tenant_id, reservation_id, name, phone, email, locale)
  values ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', 'Cliente Demo', '390000000001', 'cliente.demo@example.com', 'it');
insert into public.reservation_event (tenant_id, reservation_id, kind) values ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', 'requested');
insert into public.reservation_email (tenant_id, reservation_id, kind) values ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', 'received');
-- Web push (ADR-051, on purpose): a browser subscription, an outbox row and its delivery (the fixture needs a row in every public table).
insert into public.push_subscription (tenant_id, id, app_user_id, endpoint, p256dh, auth)
  select '11111111-1111-4111-8111-111111111111', 'e6000000-0000-4000-8000-0000000000e6', u.id, 'https://fcm.googleapis.com/fcm/send/fixture', 'B' || repeat('A', 86), repeat('A', 22)
    from (select id from public.app_user where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1) u;
insert into public.push_outbox (tenant_id, id, kind, business_date) values ('11111111-1111-4111-8111-111111111111', 'e7000000-0000-4000-8000-0000000000e7', 'reservation.request', '1998-10-24');
insert into public.push_delivery (tenant_id, outbox_id, subscription_id)
  values ('11111111-1111-4111-8111-111111111111', 'e7000000-0000-4000-8000-0000000000e7', 'e6000000-0000-4000-8000-0000000000e6');
insert into public.table_group (tenant_id, id, name, seats, created_by)
  values ('11111111-1111-4111-8111-111111111111', 'e5000000-0000-4000-8000-0000000000e5', 'Gruppo Demo', 4, (select id from public.app_user where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1));
insert into public.table_group_member (tenant_id, table_group_id, dining_table_id)
  values ('11111111-1111-4111-8111-111111111111', 'e5000000-0000-4000-8000-0000000000e5', '13000000-0000-4000-8000-000000000001');
insert into public.reservation_table (tenant_id, reservation_id, dining_table_id, table_group_id, assigned_at, assigned_by)
  values ('11111111-1111-4111-8111-111111111111', 'e1000000-0000-4000-8000-0000000000e1', '13000000-0000-4000-8000-000000000001', 'e5000000-0000-4000-8000-0000000000e5', '1998-10-20 10:00+00',
          (select id from public.app_user where tenant_id = '11111111-1111-4111-8111-111111111111' limit 1));
insert into public.dining_table_booking (tenant_id, dining_table_id, bookable, seats) values ('11111111-1111-4111-8111-111111111111', '13000000-0000-4000-8000-000000000001', true, 4);
insert into public.reservation_settings (tenant_id) values ('11111111-1111-4111-8111-111111111111');

select is_empty(
  $$ select t.tablename::text from pg_tables t
      where t.schemaname = 'public'
        and (xpath('/row/c/text()',
               query_to_xml(format('select count(*) as c from public.%I', t.tablename),
                            false, true, '')))[1]::text::int = 0 $$,
  'every public table has a fixture row (extend the fixture when adding a table)');

create function pg_temp.act_as(auth_id uuid, tenant uuid, app_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object(
    'sub', auth_id, 'role', 'authenticated', 'tenant_id', tenant, 'app_role', app_role, 'aal', case when app_role = 'admin' then 'aal2' else 'aal1' end)::text, true)
$$;
create function pg_temp.err(stmt text) returns text language plpgsql as $$
declare
  state text;
begin
  execute stmt;
  return 'ok';
exception when others then
  get stacked diagnostics state = returned_sqlstate;
  return state;
end
$$;
-- The row count of a public relation as the current role sees it; a permission error counts as 0.
create function pg_temp.seen(rel text) returns bigint language plpgsql as $$
declare
  n bigint;
begin
  execute format('select count(*) from public.%I', rel) into n;
  return n;
exception when insufficient_privilege then
  return 0;
end
$$;
-- Every public function whose name speaks of cost, margin or price, called with null arguments (the
-- role check comes first in each): name -> sqlstate.
create temporary table fn_result (fn text, sqlstate text);
grant all on fn_result to authenticated;
create function pg_temp.call_cost_functions() returns void language plpgsql as $$
declare
  f record;
  state text;
begin
  delete from fn_result;
  for f in
    select p.proname, p.pronargs from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.proname ~* '(cost|margin|price)'
       and p.proname <> 'plate_margins_pct'
     order by p.proname
  loop
    begin
      execute format('select * from public.%I(%s)', f.proname,
        array_to_string(array_fill('null'::text, array[f.pronargs]), ', '));
      state := 'ok';
    exception when others then
      get stacked diagnostics state = returned_sqlstate;
    end;
    insert into fn_result values (f.proname, state);
  end loop;
end
$$;
create temporary table chef_visible_column (relation text, column_name text);
create temporary table waiter_visible_column (relation text, column_name text);
create temporary table admin_visible_column (relation text, column_name text);
grant all on chef_visible_column, waiter_visible_column, admin_visible_column to authenticated;
create function pg_temp.collect(target text) returns void language plpgsql as $$
declare
  rel record;
begin
  for rel in
    select c.relname
      from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm')
       and has_table_privilege('authenticated', c.oid, 'select')
  loop
    if pg_temp.seen(rel.relname) > 0 then
      execute format('insert into %I select %L, a.attname from pg_attribute a
         where a.attrelid = format(%L, %L)::regclass and a.attnum > 0 and not a.attisdropped
           and has_column_privilege(%L, a.attrelid, a.attnum, %L)',
        target, rel.relname, 'public.%I', rel.relname, 'authenticated', 'select');
    end if;
  end loop;
end
$$;
grant execute on function pg_temp.act_as(uuid, uuid, text), pg_temp.err(text), pg_temp.seen(text),
  pg_temp.call_cost_functions(), pg_temp.collect(text) to authenticated;

-- The chef.
set local role authenticated;
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef');
select pg_temp.collect('chef_visible_column');
select pg_temp.call_cost_functions();
reset role;

select isnt_empty($$ select 1 from chef_visible_column $$, 'the chef reads rows somewhere (the scan is not vacuous)');
select isnt_empty($$ select 1 from chef_visible_column where relation = 'recipe_price' and column_name = 'sale_price' $$,
  'the chef reads recipe_price.sale_price (the allow-list entry is real)');
select is_empty(
  $$ select relation || '.' || column_name from chef_visible_column
      where column_name ~* '(cost|margin|price|prezz|gp_pct|_eur$|amount|total|importo)'
        and (relation, column_name) not in (('recipe_price', 'sale_price'), ('recipe_price', 'target_gp_pct')) $$,
  'V6.1: no chef-readable column has a cost-like name, except recipe_price.sale_price and target_gp_pct');
select is_empty(
  $$ select relation from chef_visible_column
      where relation in ('price_history', 'stock_movement', 'supplier_item', 'payable', 'invoice_line',
                         'ingredient_cost_basis', 'fixed_cost_period', 'alert', 'audit_event', 'batch_cost') $$,
  'the chef reads no row of any cost table, batch_cost included (and no alert of the fixture, no audit event)');
select is((select count(*)::int from chef_visible_column where relation = 'alert'), 0,
  'the cost-bearing price_variance alert is invisible to the chef');

set local role authenticated;
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef');
select is(pg_temp.seen('price_history'), 0::bigint, 'chef: price_history 0 rows');
select is(pg_temp.seen('stock_movement'), 0::bigint, 'chef: stock_movement 0 rows');
select is(pg_temp.seen('supplier_item'), 0::bigint, 'chef: supplier_item 0 rows');
select is(pg_temp.seen('payable'), 0::bigint, 'chef: payable 0 rows');
select is(pg_temp.seen('invoice_line'), 0::bigint, 'chef: invoice_line 0 rows');
select is(pg_temp.seen('ingredient_cost_basis'), 0::bigint, 'chef: ingredient_cost_basis 0 rows');
select is(pg_temp.seen('fixed_cost_period'), 0::bigint, 'chef: fixed_cost_period 0 rows');
select is((select count(*)::int from public.alert where kind = 'price_variance'), 0, 'chef: no price_variance alert');
select is(pg_temp.err('select * from public.v_recipe_cost'), '42501', 'chef: v_recipe_cost is a permission error');
reset role;
select is((select array_agg(fn order by fn collate "C") from fn_result),
  array['batch_costs', 'cost_settings', 'count_variance_costs', 'enter_fixed_costs', 'fixed_cost_months', 'fixed_cost_status',
        'ingredient_costs', 'plate_costs', 'raw_waste_costs', 'recipe_cost_at', 'recipe_costs',
-- re-pinned on purpose by fixed costs by cost centre (founder, December 2026): invoice_fixed_cost and set_invoice_fixed_cost dropped.
        'set_ingredient_cost_basis', 'set_ingredient_manual_price', 'update_cost_settings', 'waste_costs'],
  'the cost-named functions are exactly the M8 ones plus M12''s raw_waste_costs, M13''s count_variance_costs, M14''s batch_costs and M15''s waste_costs (a new one without a case here fails this test)');
select is_empty($$ select fn from fn_result where sqlstate <> '42501' $$,
  'V6.1: every one of them raises 42501 for the chef');
select is_empty(
  $$ select a from unnest((select proargnames from pg_proc where oid = 'public.plate_margins_pct()'::regprocedure)) a
      where a !~ '^(recipe_key|food_cost_pct|gp_pct|status)$' $$,
  'V6.2: plate_margins_pct has only the key, food_cost_pct, gp_pct and status');
select is_empty(
  $$ select a from unnest((select proargnames from pg_proc where oid = 'public.plate_margins_pct()'::regprocedure)) a
      where a ~ '_eur$' $$, 'and no column ends in _eur');
set local role authenticated;
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'chef');
select is(pg_temp.err('select * from public.plate_margins_pct()'), 'ok', 'the chef can call plate_margins_pct');
reset role;

-- The waiter: nothing.
set local role authenticated;
select pg_temp.act_as('d0000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'waiter');
select pg_temp.collect('waiter_visible_column');
select pg_temp.call_cost_functions();
select is(pg_temp.err('select * from public.plate_margins_pct()'), '42501', 'waiter: plate_margins_pct is refused');
select is(pg_temp.err('select * from public.v_recipe_cost'), '42501', 'waiter: v_recipe_cost is refused');
select is(pg_temp.seen('recipe_price') + pg_temp.seen('ingredient_cost_basis') + pg_temp.seen('fixed_cost_period')
  + pg_temp.seen('price_history') + pg_temp.seen('alert'), 0::bigint, 'waiter: 0 rows in the price, cost and alert tables');
reset role;
select is_empty(
  $$ select relation || '.' || column_name from waiter_visible_column
      where column_name ~* '(cost|margin|price|prezz|gp_pct|_eur$|amount|total|importo)' $$,
  'waiter: no readable column has a cost-like name');
select is_empty($$ select fn from fn_result where sqlstate <> '42501' $$, 'waiter: every cost function raises 42501');

-- The admin reads costs and fixed costs (re-pinned on purpose: founder decision of December 2026, owner and admin read and enter fixed costs (invoice fixed costs)).
set local role authenticated;
select pg_temp.act_as('f0000000-0000-4000-8000-00000000000f', '11111111-1111-4111-8111-111111111111', 'admin');
select pg_temp.collect('admin_visible_column');
reset role;
select isnt_empty($$ select relation from admin_visible_column where relation = 'fixed_cost_period' $$,
  'admin: fixed_cost_period is readable (founder decision of December 2026)');
set local role authenticated;
select pg_temp.act_as('f0000000-0000-4000-8000-00000000000f', '11111111-1111-4111-8111-111111111111', 'admin');
select is(pg_temp.err('select public.fixed_cost_status()'), 'ok', 'admin: fixed_cost_status works (founder decision of December 2026)');
select is(pg_temp.err('select public.enter_fixed_costs(date_trunc(''month'', now())::date, 1, 1, 1)'), 'ok',
  'admin: enter_fixed_costs works (founder decision of December 2026)');
select is(pg_temp.err('select * from public.plate_costs()'), 'ok', 'admin: plate_costs works');
reset role;

select * from finish();
rollback;
