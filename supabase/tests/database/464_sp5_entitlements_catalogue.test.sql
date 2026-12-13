-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1, §6): the procedure catalogue. Every volatile public function that `authenticated` can execute has
-- a decision here: a feature key (its body must call app.require_feature('<key>', ...)), `core` (the always-on module) or `none` (deliberately ungated:
-- integrity side effects, reads, the venue's own connector switch and the connector token's functions, which app.connector_enabled gates, platform and
-- session plumbing, GDPR erasure, the demo purge). A new procedure without a decision fails this test; SP6 reuses the pattern. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

create temp table decision (proc text primary key, key text not null) on commit drop;
insert into decision (proc, key) values
  ('accept_reservation', 'reservations'),
  ('acknowledge_alert', 'alerts'),
  ('add_order_line', 'orders'),
  ('adjust_batch', 'production'),
  ('apply_op', 'orders'),
  ('approve_invoice', 'invoices'),
  ('assign_reservation_tables', 'reservations'),
  ('call_uscita', 'orders'),
  ('close_table', 'orders'),
  ('confirm_ingredient_allergens', 'core'),
  ('confirm_staff_meal', 'production'),
  ('connector_booking_commit', 'none'),
  ('connector_booking_prepare', 'none'),
  ('connector_call_begin', 'none'),
  ('connector_grant', 'none'),
  ('connector_read', 'none'),
  ('connector_revoke', 'none'),
  ('connector_write_commit', 'none'),
  ('connector_write_prepare', 'none'),
  ('consume_raw_fefo', 'none'),
  ('count_cancel', 'stock'),
  ('count_close', 'stock'),
  ('count_record_lines', 'stock'),
  ('count_start', 'stock'),
  ('create_dining_table', 'orders'),
  ('create_enrolment_code', 'core'),
  ('create_menu_item', 'orders'),
  ('create_recipe', 'core'),
  ('create_recipe_version', 'core'),
  ('create_staff', 'core'),
  ('create_staff_reservation', 'reservations'),
  ('create_table_group', 'orders'),
  ('deactivate_table_group', 'orders'),
  ('decline_reservation', 'reservations'),
  ('discard_batch', 'production'),
  ('end_my_staff_session', 'core'),
  ('enter_day_close', 'day_close'),
  ('enter_fixed_costs', 'costing'),
  ('erase_reservation_contact', 'none'),
  ('feature_check', 'none'),
  ('finish_pin_change', 'core'),
  ('fire_course', 'orders'),
  ('forecast', 'none'),
  ('import_ingredients', 'core'),
  ('import_recipes', 'core'),
  ('import_suppliers', 'core'),
  ('import_xml_invoices', 'invoices'),
  ('kitchen_mark_line', 'kitchen'),
  ('kitchen_set_ticket', 'kitchen'),
  ('mark_reservation', 'reservations'),
  ('merge_ingredients', 'core'),
  ('mfa_record_enrolled', 'core'),
  ('mfa_record_failure', 'core'),
  ('mfa_record_unenrolled', 'core'),
  ('move_reservation', 'reservations'),
  ('open_table', 'orders'),
  ('opening_draft_clear', 'stock'),
  ('opening_draft_put', 'stock'),
  ('opening_draft_remove', 'stock'),
  ('platform_mfa_record_enrolled', 'none'),
  ('platform_mfa_record_failure', 'none'),
  ('post_opening_stock', 'stock'),
  ('post_transfer', 'stock'),
  ('post_waste', 'stock'),
  ('produce_batch', 'production'),
  ('purge_demo_data', 'none'),
  ('push_menu_item', 'push_forecast'),
  ('push_subscribe', 'core'),
  ('push_unsubscribe', 'core'),
  ('raise_test_alert', 'alerts'),
  ('record_dashboard_open', 'none'),
  ('record_pin_change', 'core'),
  ('reject_invoice', 'invoices'),
  ('remove_order_line', 'orders'),
  ('retry_extraction', 'invoices.extraction'),
  ('reverse_movement', 'stock'),
  ('reverse_opening_stock', 'stock'),
  ('review_clear_duplicate', 'invoices'),
  ('review_replace_with_xml', 'invoices'),
  ('review_set_supplier', 'invoices'),
  ('review_split_line', 'invoices'),
  ('review_unsplit_line', 'invoices'),
  ('review_update_header', 'invoices'),
  ('review_update_line', 'invoices'),
  ('revoke_device', 'core'),
  ('seat_reservation', 'reservations'),
  ('select_console', 'none'),
  ('select_tenant', 'none'),
  ('set_connector_enabled', 'core'),
  ('set_ingredient_cost_basis', 'costing'),
  ('set_ingredient_critical', 'stock'),
  ('set_ingredient_manual_price', 'costing'),
  ('set_ingredient_rules', 'alerts'),
  -- the competence month of an invoice (utility bills, 2026-12-12), added on purpose.
  ('set_invoice_competence_month', 'invoices'),
  -- re-pinned on purpose by fixed costs by cost centre (founder, December 2026): set_invoice_fixed_cost is dropped (20261209101900).
  ('set_payable_status', 'payables'),
  ('set_preferred_supplier_item', 'core'),
  ('set_recipe_active', 'core'),
  ('set_recipe_rules', 'alerts'),
  ('set_reservation_settings', 'reservations'),
  ('set_sale_settings', 'orders'),
  ('set_service_periods', 'day_close'),
  ('set_session_service', 'orders'),
  ('set_staff_meal_rule', 'production'),
  ('set_supplier_delivery', 'core'),
  ('set_table_booking', 'reservations'),
  ('set_tenant_settings', 'core'),
  ('set_weight_settings', 'weight_sales'),
  ('split_batch', 'production'),
  ('split_reservation_tables', 'reservations'),
  ('unlock_device', 'core'),
  ('update_cost_settings', 'costing'),
  ('update_dining_table', 'orders'),
  ('update_menu_item', 'orders'),
  ('update_order_line', 'orders'),
  ('update_staff', 'core'),
  ('update_table_session', 'orders'),
  ('void_line', 'orders');

select is_empty($$ select p.proname from pg_proc p
                    where p.pronamespace = 'public'::regnamespace and p.prokind = 'f' and p.provolatile = 'v'
                      and has_function_privilege('authenticated', p.oid, 'execute')
                      and p.proname not in (select proc from decision) $$,
  'every volatile public function executable by authenticated has a feature decision (a new procedure must be added to the list)');
select is_empty($$ select d.proc from decision d
                    where not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = d.proc
                                         and p.provolatile = 'v' and has_function_privilege('authenticated', p.oid, 'execute')) $$,
  'every name in the list is such a function (no stale entry)');
select is_empty($$ select d.proc, d.key from decision d
                    where d.key not in ('core', 'none') and not exists (select 1 from platform.feature f where f.key = d.key) $$,
  'every key in the list is in the feature catalogue');
select is_empty($$ select d.proc, d.key from decision d join pg_proc p on p.pronamespace = 'public'::regnamespace and p.proname = d.proc
                    where d.key not in ('core', 'none') and position('app.require_feature(''' || d.key || ''', ''' || d.proc || ''')' in p.prosrc) = 0 $$,
  'each gated procedure calls app.require_feature with its own key and its own name');
select is_empty($$ select d.proc, d.key from decision d join pg_proc p on p.pronamespace = 'public'::regnamespace and p.proname = d.proc
                    where d.key in ('core', 'none') and position('app.require_feature' in p.prosrc) > 0
                      and d.proc not in ('feature_check', 'connector_booking_prepare', 'connector_booking_commit' /* re-pinned on purpose by SP5 (PR 3, lead §11 a; was feature_check only): the connector token has no tenant role, so they check reservations for the grant's tenant with require_feature_for, below */) $$,
  'and a core or none procedure calls no require_feature (a wrongly listed gate would show here)');
select is_empty($$ select p.proname from pg_proc p join decision d on d.proc = p.proname
                    where p.pronamespace = 'public'::regnamespace and d.key not in ('core', 'none')
                      and (length(p.prosrc) - length(replace(p.prosrc, 'app.require_feature(', ''))) / length('app.require_feature(') <> 1 $$,
  'a gated procedure checks exactly one key: integrity side effects are never gated');
select is((select d.key from decision d where d.proc = 'fire_course'), 'orders', 'fire_course is the orders feature');
select is((select (length(p.prosrc) - length(replace(p.prosrc, 'app.require_feature', ''))) / length('app.require_feature') from pg_proc p
            where p.proname = 'fire_course' and p.pronamespace = 'public'::regnamespace), 1, 'and checks nothing else, so stock off cannot stop its batch and cost writes');
select is((select d.key from decision d where d.proc = 'consume_raw_fefo'), 'none', 'consume_raw_fefo, the stock ledger writer, stays ungated');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace
            and p.proname in ('reservation_page', 'reservation_slots', 'request_reservation', 'reservation_cancel_view', 'cancel_reservation')
            and position('app.require_feature_for(v_tenant, ''reservations'', ''' || p.proname || ''')' in p.prosrc) > 0), 5,
  'the five public booking procedures check reservations for the slug''s tenant (L2)');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace
            and p.proname in ('connector_booking_prepare', 'connector_booking_commit')
            and position('app.require_feature_for(g.tenant_id, ''reservations'', ''' || p.proname || ''')' in p.prosrc) > 0), 2,
  'the connector booking procedures check reservations for the grant''s tenant (SP5 PR 3, lead §11 a)');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'begin_demo_data'
            and position('app.require_feature_for(p_tenant, ''demo_data'', ''begin_demo_data'')' in p.prosrc) > 0), 1, 'begin_demo_data checks demo_data');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'purge_demo_data'
            and position('require_feature' in p.prosrc) > 0), 0, 'purge_demo_data stays callable whatever the plan');

select * from finish();
rollback;
