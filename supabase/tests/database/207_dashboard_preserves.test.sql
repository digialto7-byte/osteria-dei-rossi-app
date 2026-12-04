-- Owner dashboard plan step 6 (docs/plans/2026-10-28-owner-dashboard.md §5): what the dashboard must NOT change.
--  * the functions it reads or calls are the ones from before this branch (source digests pinned; PR B's three as merged). A
--    milestone that changes one deliberately updates the digest in its own migration's test, so the change is visible;
--  * no new table (so app.demo_purge_tables() and 194 need nothing), no new alert kind, no new audit entity type or action;
--  * the cost-named public functions are unchanged (059 scans them): dashboard_summary is not cost-named.
begin;
create extension if not exists pgtap with schema extensions;
select plan(21);

-- Pinned digests -----------------------------------------------------------------------------------------------------------
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'today_counts' and pronamespace = 'public'::regnamespace), '1,7ff7871c5ef75b08075c58438802bb39', 'public.today_counts: one definition, unchanged (PR B''s, as merged)');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'payable_is_overdue' and pronamespace = 'app'::regnamespace), '1,d2d5fa42ea79e869334b38a5b9f7b570', 'app.payable_is_overdue: one definition, unchanged (PR B''s, as merged)');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'use_by_is_pending' and pronamespace = 'app'::regnamespace), '1,29438b2a51d431a7e4942bd9a53fd910', 'app.use_by_is_pending: one definition, unchanged (PR B''s, as merged)');
-- plate_cost_rows: re-pinned on purpose by P2-0b A2 (was 5051176976aaa0f679c57d73776f1d09)
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'plate_cost_rows' and pronamespace = 'app'::regnamespace), '1,02f4584b0613a4102e19069e483489d8', 'app.plate_cost_rows: one definition, re-pinned on purpose by P2-0b A2');
-- plate_costs: re-pinned on purpose by P2-0b A2 (was 2c2da11e6ad92433228f873625d3debc)
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'plate_costs' and pronamespace = 'public'::regnamespace), '1,2832dfe66f4003d7fc86387a6975b346', 'public.plate_costs: one definition, re-pinned on purpose by P2-0b A2');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'plate_margins_pct' and pronamespace = 'public'::regnamespace), '1,ba5647b24552e1479640bc682ad62946', 'public.plate_margins_pct: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'fixed_cost_status' and pronamespace = 'public'::regnamespace), '1,4ceabfd93d18a326859331376052f501', 'public.fixed_cost_status: one definition, unchanged');
-- A5 (20261117100000_batch_movement_business_date.sql): waste_costs was replaced on purpose, its batch side now counts by the business day of created_at. The pin is the new definition (pgTAP 257 proves the behaviour).
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'waste_costs' and pronamespace = 'public'::regnamespace), '1,f10d3bc1b843fd4237fb21d5ee63a301', 'public.waste_costs: one definition, unchanged');
-- A5 (20261121100000_raw_waste_business_date.sql): raw_waste_costs was replaced on purpose, raw waste now counts by the business day of created_at. The pin is the new definition (pgTAP 258 proves the behaviour).
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'raw_waste_costs' and pronamespace = 'public'::regnamespace), '1,883f7b8c12822d6c72b75ae8102fa563', 'public.raw_waste_costs: one definition (A5 replacement)');
-- M25b (20261118100000_payable_list_range.sql): payable_list was replaced on purpose (two parameters, a date range); pgTAP 267 proves the behaviour.
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'payable_list' and pronamespace = 'public'::regnamespace), '1,449cf223a8623b660989d0f94ec2cb87', 'public.payable_list: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'batch_list' and pronamespace = 'public'::regnamespace), '1,7bd4160b02c0751cccaf47672d57813a', 'public.batch_list: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'stock_lots' and pronamespace = 'public'::regnamespace), '1,fac2496d69c66139d648253c839868f3', 'public.stock_lots: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'usable_on_hand' and pronamespace = 'app'::regnamespace), '1,8730662c9d7c4ade0559a379144aa66e', 'app.usable_on_hand: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'payable_reminder_rule' and pronamespace = 'app'::regnamespace), '1,caf44c21ceee8e35529d134da5147879', 'app.payable_reminder_rule: one definition, unchanged (keeps its inline 7; the dashboard''s app.payable_due_soon_days() is only a twin, pinned by the parity test)');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'expiry_rule' and pronamespace = 'app'::regnamespace), '1,4b2fd5089aa5086a84a004a8ef7c6ff0', 'app.expiry_rule: one definition, unchanged');

-- No new table, kind or check -----------------------------------------------------------------------------------------------
-- re-pinned on purpose by web push (ADR-051): push_delivery, push_outbox, push_subscription join the public tables.
select is((select string_agg(tablename::text, ',' order by tablename::text collate "C") from pg_tables where schemaname = 'public'),
          'alert,app_user,applied_op,audit_event,auth_attempt,batch,batch_cost,batch_input,batch_movement,connector_grant,cost_centre,count_line,count_session,daily_kpi,dashboard_open,day_close,device_enrolment,dining_table,dining_table_booking,fixed_cost_period,ingredient,ingredient_cost_basis,invoice,invoice_duplicate_decision,invoice_fixed_cost_link,invoice_line,invoice_vat_summary,kitchen_event,location,menu_item,menu_item_price,menu_push,opening_draft_line,order_line,order_line_cost,payable,price_history,push_delivery,push_outbox,push_subscription,raw_lot,recipe,recipe_key,recipe_line,recipe_price,reservation,reservation_contact,reservation_email,reservation_event,reservation_settings,reservation_table,sale_settings,service_override,service_schedule,staff_meal_confirmation,staff_meal_rule,staff_session,stock_movement,stock_opening,supplier,supplier_item,table_group,table_group_member,table_session,tenant,tenant_close_code,tenant_connector_event,tenant_vat_rate,uscita_call,venue_device' /* re-pinned on purpose by the MCP connector (PR 1, steps 3 and 4: tenant_connector_event and connector_grant) */ /* uscita_call added on purpose by comanda-uscite (step 3) */, -- re-pinned on purpose by opening stock (step 5): opening_draft_line, stock_opening
          'the public tables are those of main plus M20''s applied_op: the dashboard adds none (list updated by M20, plan step 7, by M21 for day_close, step 1, by M19b for kitchen_event, step 1, and by M22 for daily_kpi and dashboard_open, step 1, and by M23 for menu_push, step 1)'); -- re-pinned on purpose by SP1 (tenant_vat_rate, tenant_close_code)
select is((select count(*)::int from app.alert_kind), 15, 'the alert registry still holds 15 kinds (the dashboard adds none)');
select is((select md5(pg_get_constraintdef(oid)) from pg_constraint where conrelid = 'public.audit_event'::regclass and conname = 'audit_event_entity_type_check'),
          '029d37df2031dd4c6a9a74c3353b29ec' /* on purpose by opening stock (step 5; was 72e5b28132df039351b652a126ed03a3) */, 'audit_event_entity_type_check re-pinned on purpose by reservations (A2)'); /* re-pinned on purpose by the MCP connector (PR 1, steps 3 and 4: tenant.connector_enabled/disabled, connector_grant.created/revoked, entity type connector_grant; was 8dfaecfa6f53bcbea28c6b96bc14c7ef) */ -- re-pinned on purpose by the MCP connector (PR 3b; was 16c8c01316d8775842e9651844f6c83e): entity type reservation and reservation.created_by_connector
select is((select md5(pg_get_constraintdef(oid)) from pg_constraint where conrelid = 'public.audit_event'::regclass and conname = 'audit_event_action_check'),
          'ae4ce8ea8b5faa6ffee558cd0dc3fa2f' /* re-pinned on purpose by web push (app_user.push_subscribed, app_user.push_unsubscribed; was 8a1a9fa11205023b62a35386e6ec02aa) */ /* re-pinned on purpose by the MCP catalogue write tools (four connector audit actions; was 249529e17fab537ac9dc1c0e35c255a3) */ /* re-pinned on purpose by the manual ingredient price (ingredient.cost_basis_changed, ingredient.manual_price_set; was 12b15705c578f08f1ec4e07a8c30dcbe) */ /* on purpose by opening stock (step 5; was 014e2adc1b25094e2196b7f889851fef) */ /* re-pinned on purpose by P2-7 S4: invoice.imported_xml */, 'audit_event_action_check re-pinned on purpose by reservations (A2)'); /* re-pinned on purpose by the MCP connector (PR 1, steps 3 and 4: tenant.connector_enabled/disabled, connector_grant.created/revoked, entity type connector_grant; was f1bcb630ef53cdc857e3c2b5944bd31f) */ -- md5 re-pinned on purpose by P2-1 A3 (six MFA audit actions) -- re-pinned on purpose by the MCP connector (PR 3b; was 322fcf6abf1a60fd0e6800f899efc4b7): entity type reservation and reservation.created_by_connector

-- Function lists (059 scans the cost-named ones) ----------------------------------------------------------------------------
select is((select string_agg(proname::text, ',' order by proname::text collate "C") from pg_proc
            where pronamespace = 'public'::regnamespace and proname ~* '(cost|margin|price)'),
-- re-pinned on purpose by fixed costs by cost centre (founder, December 2026): invoice_fixed_cost and set_invoice_fixed_cost dropped.
          'batch_costs,cost_settings,count_variance_costs,enter_fixed_costs,fixed_cost_months,fixed_cost_status,ingredient_costs,plate_costs,plate_margins_pct,raw_waste_costs,recipe_cost_at,recipe_costs,set_ingredient_cost_basis,set_ingredient_manual_price,update_cost_settings,waste_costs', -- re-pinned on purpose by invoice fixed costs (December 2026): fixed_cost_months, invoice_fixed_cost, set_invoice_fixed_cost
          'the cost-named public functions are unchanged (dashboard_summary is not among them)');
select is((select string_agg(proname::text, ',' order by proname::text collate "C") from pg_proc
            where pronamespace = 'public'::regnamespace and proname like 'dashboard%'),
          'dashboard_summary', 'the dashboard adds exactly one public function');

select * from finish();
rollback;
