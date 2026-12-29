-- P2-2 S8 (docs/plans/2026-11-14-p2-2-trace-sell-through.md section 5 "Shared lists changed on purpose", "Unchanged on purpose", D-P1): what P2-2 leaves alone. The trace and sell-through reads add
-- functions and four indexes and nothing else: the md5 of pg_get_functiondef of the procedures and helpers the plan keeps unchanged equals its value on main (e5eade0, taken from a database built
-- from main's migrations), the catalogue of public and app functions minus the 22 new ones is main's, and no table, column, constraint, trigger, policy or enum value was added, so the demo purge list
-- (ADR-018), the tenant export and erasure lists (ADR-040) and every ledger stay as they were. The cron jobs and the alert registry are main's. Catalogue hashes are taken over the public and app
-- schemas only. pgTAP 194 and 196 (the purge list and its ledgers) run unchanged in the same suite. Fake data: none needed.
--
-- P2-7 (XML e-invoice upload, docs/plans/2026-11-14-p2-7-xml-invoice-upload.md section 5 "Shared lists changed on purpose") re-pins this file on purpose, step by step. The
-- catalogue pins below keep main's values (taken from a database built from main's migrations, CI-proven on PG17) and leave out the P2-7 additions by name, from the temp table
-- p27_objs; a test then proves every listed addition exists, so an exclusion that matches nothing cannot hide anything. Each P2-7 migration adds its objects to that table, and so
-- does each later addition since main (BQ-1's app helper), so the table holds every addition since main, not only P2-7's.
begin;
create extension if not exists pgtap with schema extensions;
select plan(19);


-- 0. What P2-7 adds (kind, name), left out of the catalogue pins of main's values below -------------------------------------------------------------------------------
-- S5 (20261204100400): review_replace_with_xml (public).
-- S4 (20261204100300): the precheck and the import (public), their helpers and constants (app).
-- S3 (20261204100200): the table invoice_vat_summary (its columns, constraints, trigger and policy are left out with it).
-- S1 (20261204100000): the six XML columns, the nature and details of a line, their checks, the immutability guard and the exact-file index.
create temp table p27_objs (kind text not null, name text not null);
-- SP1 (docs/plans/2026-11-15-sp01-tenant-config.md section 3.8), re-pinned on purpose by SP1: its additions since main, in a separate insert so a neighbouring milestone's edits do not touch these lines. Each SP1 migration adds its objects here.
-- Step 3 (20261206200000_tenant_sale_vat.sql): the tenant sale VAT list.
insert into p27_objs values
  ('table', 'tenant_vat_rate'),
  ('trigger', 'menu_item_price.menu_item_price_sale_vat'), ('trigger', 'sale_settings.sale_settings_sale_vat'), ('trigger', 'tenant.tenant_seed_settings'),
  ('app_fn', 'sale_vat_rates'), ('app_fn', 'check_sale_vat_rate'), ('app_fn', 'seed_tenant_settings');
-- Step 5 (20261206200200_tenant_close_codes.sql): the per-tenant receipt and payment codes (seed_tenant_settings is re-created, already listed above).
insert into p27_objs values
  ('table', 'tenant_close_code'),
  ('app_fn', 'tenant_receipt_types'), ('app_fn', 'tenant_payment_types');
-- Step 7 (20261206200400_tenant_locale_settings.sql): the tenant's default locale and its settings read and write (check_sale_vat_rate is re-created, already listed above).
insert into p27_objs values
  ('column', 'tenant.default_locale'), ('constraint', 'tenant.tenant_default_locale_check'),
  ('public_fn', 'tenant_settings'), ('public_fn', 'set_tenant_settings');
-- Opening stock (docs/plans/2026-11-18-opening-stock.md section 3.11), re-pinned on purpose by opening stock: its additions since main, in a separate insert placed right after SP1's (this plan merges before the comanda per uscita and P2-4), so a neighbouring milestone's edits do not touch these lines. Each opening-stock migration adds its objects here.
-- Step 4 (20261206210100_stock_movement_opening_shape.sql): the shape CHECK of an opening ledger row.
insert into p27_objs values
  ('constraint', 'stock_movement.stock_movement_opening_ck');
-- Step 5 (20261206210200_stock_opening_tables.sql): the operation and draft tables (their columns, constraints, triggers, policies and indexes go with the table names).
insert into p27_objs values
  ('table', 'stock_opening'), ('table', 'opening_draft_line');
-- Step 6 (20261206210300_stock_opening_draft.sql): the helpers, the cut-off and the draft procedures.
insert into p27_objs values
  ('app_fn', 'require_opening_writer'), ('app_fn', 'opening_max_lines'), ('app_fn', 'opening_location_state'), ('app_fn', 'opening_check_bookable'),
  ('app_fn', 'opening_check_date'), ('app_fn', 'opening_line_values'), ('app_fn', 'opening_draft_line_json'),
  ('public_fn', 'opening_draft'), ('public_fn', 'opening_draft_put'), ('public_fn', 'opening_draft_remove'), ('public_fn', 'opening_draft_clear');
-- Step 7 (20261206210400_post_opening_stock.sql): the confirm and the two reads of the screen.
insert into p27_objs values
  ('public_fn', 'post_opening_stock'), ('public_fn', 'opening_history'), ('public_fn', 'opening_stock_summary');
-- Step 9 (20261206210500_reverse_opening_stock.sql): the correction by reversal.
insert into p27_objs values
  ('app_fn', 'opening_reversal_reasons'), ('public_fn', 'reverse_opening_stock');
-- Comanda per uscita (docs/plans/2026-11-18-comanda-uscite.md section 3.15), re-pinned on purpose by comanda-uscite: its additions since main, in
-- a separate insert placed right after opening stock's.
-- Step 3 (20261206220000_uscita_core.sql): order_line.uscita, its CHECK and the held index; uscita_call (its columns, constraints, triggers, policy
-- and indexes go with the table name); the four helpers.
insert into p27_objs values
  ('column', 'order_line.uscita'), ('constraint', 'order_line.order_line_uscita_ck'), ('index', 'order_line_uscita_held_idx'),
  ('table', 'uscita_call'),
  ('app_fn', 'uscita_default'), ('app_fn', 'order_uscita'), ('app_fn', 'held_lines'), ('app_fn', 'line_held');
-- Step 5 (20261206220200_uscita_fire_call.sql): the call and its two JSON helpers.
insert into p27_objs values
  ('public_fn', 'call_uscita'), ('app_fn', 'uscita_call_json'), ('app_fn', 'uscita_lines_json');
-- Step 8 (20261206220400_uscita_open_sessions.sql): the backfill and the NOT VALID check (the default and the comment change no structure pinned here).
insert into p27_objs values
  ('app_fn', 'uscite_backfill_open_sessions'), ('constraint', 'order_line.order_line_uscita_set_ck');
-- Step 13 (20261206220500_uscita_kitchen.sql): kitchen_event.uscita, its CHECK and the uscita ticket index; the ticket instant helper and the
-- remap (kitchen_event_shape_ck and the four keyed helpers keep their names; their new texts are pinned by 426, 427 and 229).
insert into p27_objs values
  ('column', 'kitchen_event.uscita'), ('constraint', 'kitchen_event.kitchen_event_uscita_check'), ('index', 'kitchen_event_uscita_ticket_idx'),
  ('app_fn', 'line_ticket_at'), ('app_fn', 'uscite_kitchen_remap_open_sessions');
-- Step 17 (20261206220600_uscita_tables_order_view.sql): the waiter-read helper (tables_list, order_view and session_unsent_lines keep their names).
insert into p27_objs values
  ('app_fn', 'session_uscite');
-- SP2 (docs/plans/2026-11-26-sp02-memberships.md section 3.8), re-pinned on purpose by SP2: its additions since main, in a separate insert placed
-- right after comanda per uscita's. Each SP2 migration adds its objects here.
-- Step S1 (20261207100000_organisation.sql): tenant.organisation_id and its foreign key into platform.organisation, the trigger that fills and
-- checks it, and its two app helpers (platform.organisation itself is outside public and app, so no pin below sees it).
insert into p27_objs values
  ('column', 'tenant.organisation_id'), ('constraint', 'tenant.tenant_organisation_id_fkey'), ('trigger', 'tenant.tenant_set_organisation'),
  ('app_fn', 'ensure_organisation'), ('app_fn', 'tenant_set_organisation');
-- Step S3 (20261207100100_memberships.sql): the key (tenant_id, auth_id) and the plain auth_id index, the PIN single-membership trigger, the
-- member-elsewhere guard (app_user_insert is re-created under its own name, which is all the policy pin hashes, so it is not listed) and the selection table
-- app.session_tenant under the new kind app_table (its columns, constraints, policy and index go with the table name; the hook keeps its name and its
-- new text is pinned by 346).
insert into p27_objs values
  ('constraint', 'app_user.app_user_tenant_auth_key'), ('index', 'app_user_auth_id_idx'), ('index', 'app_user_tenant_auth_key'),
  ('trigger', 'app_user.app_user_pin_single_membership'),
  ('app_fn', 'app_user_pin_single_membership'), ('app_fn', 'auth_member_elsewhere'),
  ('app_table', 'session_tenant');
-- Step S4 (20261207100200_select_tenant.sql): the switch interval, the session's choice and the login's own venues.
insert into p27_objs values
  ('app_fn', 'tenant_switch_min_interval'), ('public_fn', 'select_tenant'), ('public_fn', 'my_memberships');
-- SP3 (docs/plans/2026-11-27-sp03-platform-layer.md §4), re-pinned on purpose by SP3: its additions since SP2, in a separate insert placed right after SP2's.
-- Each SP3 migration adds its objects here. Step 3 (20261208100200_platform_staff_guards.sql; was SP2's list only): the app helper and the trigger on
-- public.app_user that keep platform staff and venue members apart.
insert into p27_objs values
  ('app_fn', 'app_user_platform_staff_guard'), ('trigger', 'app_user.app_user_platform_staff_guard');
-- Step 4 (20261208100300_platform_bootstrap.sql; re-pinned on purpose by SP3, was: not listed):
insert into p27_objs values
  ('public_fn', 'platform_bootstrap_admin');
-- Step 5 (20261208100400_platform_script_audit.sql; re-pinned on purpose by SP3, was: not listed):
insert into p27_objs values
  ('public_fn', 'platform_record_script_run');
-- Step 9 (20261208100500_platform_mfa.sql; re-pinned on purpose by SP3, was: not listed):
insert into p27_objs values
  ('public_fn', 'platform_mfa_attempt_allowed'), ('public_fn', 'platform_mfa_record_failure'), ('public_fn', 'platform_mfa_record_enrolled');
-- Step 9 (20261208100550_platform_mfa_enrol_check.sql; re-pinned on purpose by SP3, was: not listed):
insert into p27_objs values
  ('public_fn', 'platform_mfa_enrol_check');
-- Step 10 (20261208100600_platform_staff_role.sql; re-pinned on purpose by SP3, was: not listed): the console check.
insert into p27_objs values
  ('app_fn', 'require_console');
-- Step 11 (20261208100700_platform_metadata.sql; re-pinned on purpose by SP3, was: not listed): the console's metadata reads.
insert into p27_objs values
  ('public_fn', 'platform_tenants'), ('public_fn', 'platform_tenant'), ('public_fn', 'platform_audit'), ('public_fn', 'platform_open_tenant');
-- Step 12 (20261208100800_platform_notices.sql; re-pinned on purpose by SP3, was: not listed): the notices and the console shell's read.
insert into p27_objs values
  ('public_fn', 'platform_notices'), ('public_fn', 'platform_notice_mark'), ('public_fn', 'platform_me'), ('public_fn', 'platform_add_notice');
-- Step 13 (20261208100900_console_session.sql; re-pinned on purpose by SP3, was: not listed): the console mode switches (select_tenant keeps SP2's line).
insert into p27_objs values
  ('public_fn', 'select_console'), ('public_fn', 'platform_leave_console');
-- MCP connector (docs/plans/2026-11-29-mcp-connector.md §9), re-pinned on purpose by the MCP connector: its additions since SP3, in a separate insert
-- placed right after SP3's. Each MCP migration adds its objects here (tables carry their columns, constraints, triggers, policies and indexes).
-- Step 3 (20261208101300_connector_switch.sql; was: not listed): the switch's event table, its reader and its writer.
insert into p27_objs values
  ('table', 'tenant_connector_event'), ('app_fn', 'connector_enabled'), ('public_fn', 'set_connector_enabled');
-- Step 4 (20261208101400_connector_grant.sql; was: not listed): the grant table, its guard, the three constants and the three procedures.
insert into p27_objs values
  ('table', 'connector_grant'), ('app_fn', 'connector_grant_guard'), ('app_fn', 'connector_roles'), ('app_fn', 'connector_grant_days'),
  ('app_fn', 'connector_grant_hourly_cap'), ('public_fn', 'connector_grant'), ('public_fn', 'connector_revoke'), ('public_fn', 'connector_grants'), ('public_fn', 'connector_state');
-- Step 6 (20261208101500_hook_connector_branch.sql): the hook keeps its name (its new text is pinned by 346 and 450). Step 7 (20261208101600_connector_guards.sql):
-- the connector test, the live-grant read, the two path lists (the three gate helpers keep their names; 452 pins their new text); connector_guard is outside
-- public and app. Step 8 (20261208101700_connector_call.sql): the call log (app_table), its guard, the tool list, the limits and the two procedures.
insert into p27_objs values
  ('app_fn', 'is_connector'), ('app_fn', 'connector_grant_live'), ('app_fn', 'connector_paths'), ('app_fn', 'connector_write_paths'),
  ('app_table', 'connector_call'), ('app_fn', 'connector_call_guard'), ('app_fn', 'connector_tools'), ('app_fn', 'connector_limits'),
  ('public_fn', 'connector_call_begin'), ('public_fn', 'connector_calls');
-- Re-pinned on purpose by the MCP connector (PR 3a): step 10a (20261208101800_connector_reads.sql) the per-call context (app_table), its read, the argument check,
-- the dispatch and connector_read (the three gate helpers keep their names; 454 pins them); step 10b (20261208101900_connector_refusals.sql) the factor-removal
-- trigger's function (the seven re-created definers keep their names; 455 pins them).
insert into p27_objs values
  ('app_table', 'connector_context'), ('app_fn', 'connector_ctx'), ('app_fn', 'connector_args'), ('app_fn', 'connector_dispatch'),
  ('public_fn', 'connector_read'), ('app_fn', 'connector_factor_removed');
-- Re-pinned on purpose by the MCP connector (PR 3b): 20261208102000_connector_booking.sql, the used-confirmation table (app_table), the key, body and code
-- helpers, the two booking procedures and the consent page's venue list. The six-argument app.create_staff_reservation_at keeps the five-argument name, so the
-- app catalogue pin below is re-pinned instead (one more overload).
insert into p27_objs values
  ('app_table', 'connector_booking_nonce'), ('app_fn', 'connector_booking_mac'), ('app_fn', 'connector_booking_body'), ('app_fn', 'connector_booking_code'),
  ('public_fn', 'connector_booking_prepare'), ('public_fn', 'connector_booking_commit'), ('public_fn', 'connector_eligible_tenants');
-- re-pinned on purpose by the MCP catalogue write tools (20261208102300_connector_catalogue_write.sql): the pending table, the prepare and commit, and their app helpers.
insert into p27_objs values
  ('app_table', 'connector_write_pending'), ('public_fn', 'connector_write_prepare'), ('public_fn', 'connector_write_commit'),
  ('app_fn', 'connector_write_tools'), ('app_fn', 'connector_hidden_text'), ('app_fn', 'connector_write_body'), ('app_fn', 'create_ingredient'),
  ('app_fn', 'connector_recipe_view'), ('app_fn', 'connector_ricette'), ('app_fn', 'connector_write_apply'), ('app_fn', 'connector_write_code'),
  ('app_fn', 'connector_write_context');
-- re-pinned on purpose by the MCP invoice tools (20261224100000_connector_invoice_write.sql): the app helpers of fattura_dettaglio and the three invoice writes.
insert into p27_objs values
  ('app_fn', 'connector_invoice_tools'), ('app_fn', 'connector_patch_shape'), ('app_fn', 'connector_invoice_body'), ('app_fn', 'connector_digest'),
  ('app_fn', 'connector_invoice_header'), ('app_fn', 'connector_invoice_lines'), ('app_fn', 'connector_invoice_blockers'), ('app_fn', 'connector_invoice_detail'),
  ('app_fn', 'connector_invoice_state'), ('app_fn', 'connector_invoice_changes'), ('app_fn', 'connector_invoice_correct'), ('app_fn', 'connector_invoice_approve'),
  ('app_fn', 'connector_invoice_header_patch'), ('app_fn', 'connector_invoice_pay'), ('app_fn', 'connector_invoice_apply'), ('app_fn', 'connector_write_refusal');
-- re-pinned on purpose by the reservations board (20261208102400_reservation_board.sql): the waiter-readable table list of the board view.
insert into p27_objs values ('public_fn', 'reservation_board');
-- re-pinned on purpose by web push (20261209100000_web_push.sql, ADR-051): the three tables, the trigger on reservation, the four public functions and their app helpers.
insert into p27_objs values
  ('table', 'push_subscription'), ('table', 'push_outbox'), ('table', 'push_delivery'), ('trigger', 'reservation_event.reservation_event_push_enqueue'),
  ('public_fn', 'push_subscribe'), ('public_fn', 'push_unsubscribe'), ('public_fn', 'push_claim'), ('public_fn', 'push_finish'),
  ('app_fn', 'push_endpoint_ok'), ('app_fn', 'push_max_subscriptions'), ('app_fn', 'push_enqueue_reservation'), ('app_fn', 'push_due'),
  ('app_fn', 'push_claim_at'), ('app_fn', 'push_finish_at');
insert into p27_objs values
  ('app_fn', 'invoice_xml_guard'),
  ('public_fn', 'invoice_xml_precheck'), ('public_fn', 'import_xml_invoices'), ('public_fn', 'review_replace_with_xml'),
  ('app_fn', 'xml_max_bodies'), ('app_fn', 'xml_max_lines'), ('app_fn', 'xml_document_types'), ('app_fn', 'xml_notes_allowed'), ('app_fn', 'xml_natures'),
  ('app_fn', 'xml_buyer_state'), ('app_fn', 'xml_str'), ('app_fn', 'xml_int'), ('app_fn', 'xml_amount'), ('app_fn', 'xml_keys_ok'), ('app_fn', 'xml_check_payload'),
  ('column', 'invoice.document_type'), ('column', 'invoice.xml_format'), ('column', 'invoice.xml_sha256'), ('column', 'invoice.xml_body_index'),
  ('column', 'invoice.xml_body_count'), ('column', 'invoice.xml_notes'), ('column', 'invoice_line.vat_nature'), ('column', 'invoice_line.xml_details'),
  ('constraint', 'invoice.invoice_document_type_ck'), ('constraint', 'invoice.invoice_xml_format_ck'), ('constraint', 'invoice.invoice_xml_sha256_ck'),
  ('constraint', 'invoice.invoice_xml_body_ck'), ('constraint', 'invoice.invoice_xml_notes_ck'), ('constraint', 'invoice.invoice_xml_meta_ck'),
  ('constraint', 'invoice.invoice_xml_mime_ck'), ('constraint', 'invoice_line.invoice_line_vat_nature_ck'), ('constraint', 'invoice_line.invoice_line_xml_details_ck'),
  ('trigger', 'invoice.invoice_xml_guard'),
  ('index', 'invoice_xml_file_uq'),
  ('table', 'invoice_vat_summary'),
  -- BQ-1 (20261205100000, docs/plans/2026-11-14-bq1-tables-unsent-count.md) adds one app helper; it is left out of the catalogue pins of main's values the same way.
  ('app_fn', 'session_unsent_lines');
-- Manual ingredient price (20261208102200_manual_ingredient_price.sql), re-pinned on purpose by the manual ingredient price: the basis row's price column and its check, the new public
-- writer and the app helper that appends a basis row (the enum value 'manual' is re-pinned in the enum pin below).
insert into p27_objs values
  ('column', 'ingredient_cost_basis.unit_price'), ('constraint', 'ingredient_cost_basis.ingredient_cost_basis_manual_price_check'),
  ('public_fn', 'set_ingredient_manual_price'), ('app_fn', 'append_ingredient_cost_basis');
-- Invoice fixed costs (20261209100100_invoice_fixed_cost.sql), left out on purpose by invoice fixed costs: the link ledger (its columns, constraints, triggers,
-- policy and index go with the table), the three public procedures and the three app helpers (the enum fixed_cost_category is left out of the enum pin below).
insert into p27_objs values
  ('table', 'invoice_fixed_cost_link'),
  ('public_fn', 'fixed_cost_months');
-- Fixed costs by cost centre (20261209101900_fixed_costs_by_cost_centre.sql), re-pinned on purpose: the two link procedures and the three
-- link helpers above are dropped (so they left this list); the new app helper and the switch on the centre are left out instead.
insert into p27_objs values ('app_fn', 'fixed_cost_centres'), ('column', 'cost_centre.counts_as_fixed');
-- Approval location (20261209100200_approval_location_stock_only.sql), left out on purpose: the app helper that says whether an
-- invoice has a live stock line (approve_invoice, approval_blockers and invoice_approval_preview ask the location only then).
insert into p27_objs values ('app_fn', 'invoice_has_live_stock');
-- Utility bills, credit notes and the competence month (20261212100000), left out on purpose: the competence-month procedure, the two invoice columns
-- and the competence month check.
insert into p27_objs values
  ('public_fn', 'set_invoice_competence_month'), ('column', 'invoice.utility_bill'), ('column', 'invoice.competence_month'),
  ('constraint', 'invoice.invoice_competence_month_ck');
-- Ingredient groups and drinks for resale (20261212100100_ingredient_groups_drinks.sql), left out on purpose: the two ingredient columns and the
-- group check (app.validate_recipe_lines, app.connector_write_apply and app.connector_write_code are re-created with the same signatures).
insert into p27_objs values
  ('column', 'ingredient.stock_group'), ('column', 'ingredient.is_drink'), ('constraint', 'ingredient.ingredient_stock_group_ck');
-- Spesa del mese (20261213100000_monthly_spend.sql), left out on purpose: the owner/admin report and the shared line-allocation helper
-- (app.fixed_cost_centres is re-created with the same signature and reads it).
insert into p27_objs values ('public_fn', 'monthly_spend'), ('app_fn', 'invoice_line_allocations');
-- Merge ingredients (20261213100100_merge_ingredients.sql), left out on purpose: the two procedures, their four helpers, the two ingredient columns,
-- their check, foreign key and index, the guard that refuses a merged ingredient on invoice lines and supplier items (public.ingredient_costs
-- is re-created with the same signature).
insert into p27_objs values
  ('public_fn', 'merge_ingredients'), ('public_fn', 'merge_ingredients_preview'), ('app_fn', 'merge_ingredients_plan'),
  ('app_fn', 'merge_recipe_plan'), ('app_fn', 'merge_recipe_lines'), ('app_fn', 'merge_recipe_content'),
  ('column', 'ingredient.merged_into'), ('column', 'ingredient.merged_at'), ('constraint', 'ingredient.ingredient_merged_ck'),
  ('constraint', 'ingredient.ingredient_merged_into_fk'), ('index', 'ingredient_merged_into_idx'),
  ('app_fn', 'ingredient_not_merged_guard'), ('trigger', 'invoice_line.invoice_line_ingredient_not_merged'),
  ('trigger', 'supplier_item.supplier_item_ingredient_not_merged');
-- Comanda printing PR 2 (20261217100000_comanda_tickets.sql), left out on purpose: the read of the tickets for the printed comanda.
insert into p27_objs values ('public_fn', 'comanda_tickets');
-- Label printing PR 1 (20261214100000_print_settings.sql), left out on purpose: the two reads, the three tenant print columns and their two checks
-- (public.set_tenant_settings is re-created with the same signature).
insert into p27_objs values
  ('public_fn', 'print_settings'), ('public_fn', 'raw_lot_label'),
  ('column', 'tenant.label_length_mm'), ('column', 'tenant.print_scale_pct'), ('column', 'tenant.comanda_print'),
  ('constraint', 'tenant.tenant_label_length_mm_check'), ('constraint', 'tenant.tenant_print_scale_pct_check');
-- SP5 PR 1 (20261209100300_entitlements_catalogue.sql, 20261209100400_entitlements_functions.sql), left out on purpose: the three append-only entitlement tables
-- and the observation log (app_table), the tenant insert trigger, the resolution and check helpers, and the two public RPCs (connector_enabled keeps its line above).
insert into p27_objs values
  ('table', 'tenant_subscription_event'), ('table', 'tenant_feature_override'), ('table', 'tenant_entitlement_mode_event'), ('app_table', 'entitlement_observation'),
  ('trigger', 'tenant.tenant_provision_plan'), ('app_fn', 'tenant_provision_plan'), ('app_fn', 'feature_override_guard'),
  ('app_fn', 'tenant_plan'), ('app_fn', 'entitlement_mode'), ('app_fn', 'feature_direct'), ('app_fn', 'feature_enabled'), ('app_fn', 'feature_limit'),
  ('app_fn', 'features'), ('app_fn', 'feature_checked_name'), ('app_fn', 'feature_checked'), ('app_fn', 'require_feature_for'), ('app_fn', 'require_feature'),
  ('app_fn', 'connector_switch'),
  ('public_fn', 'feature_check'), ('public_fn', 'my_features'),
-- SP5 PR 2 (20261209101300_entitlements_gate_trigger.sql, 20261209101500_entitlements_cron_skip.sql), left out on purpose: the direct-write trigger function and its three triggers,
-- and the enforce-only skip test the cron jobs share (app and its service_role wrapper).
  ('app_fn', 'gate_feature'), ('app_fn', 'feature_skipped'), ('public_fn', 'feature_skipped'),
  ('trigger', 'cost_centre.cost_centre_gate_feature'), ('trigger', 'location.location_gate_feature'), ('trigger', 'invoice.invoice_gate_feature'),
-- SP5 PR 3 (20261209101700_entitlements_console.sql), left out on purpose: the console's entitlement read and three writes.
  ('public_fn', 'platform_tenant_entitlements'), ('public_fn', 'platform_set_plan'), ('public_fn', 'platform_set_feature_override'),
  ('public_fn', 'platform_set_entitlement_mode');
-- Service closures (20261229100000_reservation_service_closures.sql), left out on purpose: the closed_services column with its check, its validator and the connector's closure check.
insert into p27_objs values
  ('column', 'reservation_settings.closed_services'), ('constraint', 'reservation_settings.reservation_settings_closed_services_check'),
  ('app_fn', 'reservation_closed_services_ok'), ('app_fn', 'connector_booking_closure');
select is((select count(*)::int from p27_objs o where case o.kind
              when 'app_fn' then exists (select 1 from pg_proc p where p.pronamespace = 'app'::regnamespace and p.proname = o.name)
              when 'public_fn' then exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = o.name)
              when 'table' then exists (select 1 from pg_class c where c.relnamespace = 'public'::regnamespace and c.relname = o.name and c.relkind = 'r')
              -- Added on purpose by SP2 (step S3): a table SP2 creates in schema app (the pins below exclude it like a public table).
              when 'app_table' then exists (select 1 from pg_class c where c.relnamespace = 'app'::regnamespace and c.relname = o.name and c.relkind = 'r')
              when 'column' then exists (select 1 from pg_attribute a join pg_class c on c.oid = a.attrelid
                                          where c.relnamespace = 'public'::regnamespace and c.relname || '.' || a.attname = o.name and a.attnum > 0 and not a.attisdropped)
              when 'constraint' then exists (select 1 from pg_constraint k join pg_class t on t.oid = k.conrelid
                                              where t.relnamespace = 'public'::regnamespace and t.relname || '.' || k.conname = o.name)
              when 'trigger' then exists (select 1 from pg_trigger g join pg_class t on t.oid = g.tgrelid
                                           where t.relnamespace = 'public'::regnamespace and not g.tgisinternal and t.relname || '.' || g.tgname = o.name)
              when 'policy' then exists (select 1 from pg_policy pol join pg_class t on t.oid = pol.polrelid
                                          where t.relnamespace = 'public'::regnamespace and t.relname || '.' || pol.polname = o.name)
              when 'index' then exists (select 1 from pg_indexes i where i.schemaname = 'public' and i.indexname = o.name)
            end), (select count(*)::int from p27_objs), 'every addition since main (P2-7, BQ-1) left out of the pins below exists (none of the exclusions matches nothing)');

-- 1. The unchanged procedures and helpers (21 of them) ------------------------------------------------------------------------------------------------
create temp table unchanged (sig text primary key, md5 text not null);
insert into unchanged values
  ('public.approve_invoice(uuid, uuid)', '0cabbfc429a2c2e4fe1b0ab484884ffc' /* re-pinned on purpose by approval-location (20261209100200: the location only for live stock lines); was 6b4682a200fa7d7ad6cf848f37556812 */), -- re-pinned on purpose by SP5 (PR 2): 20261209100500_entitlements_gate_invoices.sql re-creates public.approve_invoice (one app.require_feature line added or the SP5 enforce skip); was e3550b15314a20a78426ac7dd4d4bd2a
  ('public.produce_batch(uuid, numeric, jsonb, integer, integer, uuid)', 'd1bdb73532d8485e6842e7ebfe9d91d4'), -- re-pinned on purpose by SP5 (PR 2): 20261209100900_entitlements_gate_production.sql re-creates public.produce_batch (one app.require_feature line added or the SP5 enforce skip); was beb3cb1d11d08cf5093bf79fe1d4d02e
  ('public.split_batch(uuid, integer, integer, uuid)', '7edcdd41d74da0d0f26e00a5c3f82b5e'), -- re-pinned on purpose by SP5 (PR 2): 20261209100900_entitlements_gate_production.sql re-creates public.split_batch (one app.require_feature line added or the SP5 enforce skip); was 2b6b097d7e6089bf47f871e08af7e120
  ('public.discard_batch(uuid, numeric, text)', 'cd7e9fd9b2298b7714f4e653da0bf072'), -- re-pinned on purpose by SP5 (PR 2): 20261209100900_entitlements_gate_production.sql re-creates public.discard_batch (one app.require_feature line added or the SP5 enforce skip); was ca7a329aa1cc3e74f04d2afebe740c21
  ('public.adjust_batch(uuid, numeric)', '2179932756b247481b26417d6be7ae3f'), -- re-pinned on purpose by SP5 (PR 2): 20261209100900_entitlements_gate_production.sql re-creates public.adjust_batch (one app.require_feature line added or the SP5 enforce skip); was 183b24bb94f35ce98cab78be9d266f93
  ('public.fire_course(uuid, jsonb)', '0395b299c544f05104cb2aaaedc729cf' /* re-pinned on purpose by comanda-uscite (step 5; was d31530c3) */), -- re-pinned on purpose by SP5 (PR 2): 20261209101000_entitlements_gate_orders.sql re-creates public.fire_course (one app.require_feature line added or the SP5 enforce skip); was 13a4f9d5d90a3ed9cff409a4a5a40b36
  ('public.void_line(uuid, jsonb)', '45d2069d574d5e83596b4f09a0ee1aaf' /* re-pinned on purpose by comanda-uscite (step 7; was d1c3cfff) */), -- re-pinned on purpose by SP5 (PR 2): 20261209101000_entitlements_gate_orders.sql re-creates public.void_line (one app.require_feature line added or the SP5 enforce skip); was 4b2c9df7d910b054edb208f621f10305
  ('public.push_menu_item(uuid, jsonb)', 'd49ef560be9ef2f37a350bde02673105'), -- re-pinned on purpose by SP5 (PR 2): 20261209101200_entitlements_gate_reservations_weight_push.sql re-creates public.push_menu_item (one app.require_feature line added or the SP5 enforce skip); was b6893d6fefa09c2f856212813b31d9da
  ('app.push_list_json(uuid, text, timestamp with time zone)', 'c72146f85b64c299cc45052812d9a2d4'),
  ('app.menu_push_periods(uuid, timestamp with time zone, timestamp with time zone)', '9a8ca48215fb1935bf1f208b8eb1feb6'),
  ('app.discards_vs_push_json(uuid, date, timestamp with time zone)', 'c316fc120376c51c1bb3820d5251273b'),
  ('app.forecast_json(uuid, text, date, timestamp with time zone)', 'ac7930444dba421b830ef8901ab6b80e'),
  ('app.reservations_day_json(uuid, text, date, timestamp with time zone)', '530c10042127e4fc051046d7041f60c3' /* re-pinned on purpose by service closures (20261229100000_reservation_service_closures.sql; was 1352702ca1e2e04db40103c899829602): closedServices, sent only when there is one */),
  ('app.kpi_sales_lines(uuid, date, date)', '062abe6d320266baa73fd790a495bb74'),
  ('app.order_line_portions(numeric, integer, integer)', 'd2aa06dd9d58279d904107b6bf0f9bb4'),
  ('app.demo_purge_tables()', '420d4be1e82b0c768360361070bdf29b' /* re-pinned on purpose by invoice fixed costs (December 2026); was 388c1f5828f79d565ef17fa20f3278db: invoice_fixed_cost_link joins the purge list */ /* re-pinned on purpose by web push (was ff9b354f1efa632693281432010d2277): push_delivery and push_outbox join the list */ /* re-pinned on purpose by the MCP connector (PR 1, step 4; review finding 1): the demo reset also deletes connector_grant and tenant_connector_event ; was 184b7f9825ba4b3c658d4c2e903cfe15 */ /* re-pinned on purpose by comanda-uscite (step 3; was 7921893e) */ /* re-pinned on purpose by opening stock (step 5; was 5a0d9d6e) */),
  ('app.tenant_has_operational_data(uuid)', '79f31c13b79b96ff0cecd8b38a3507b5'),
  ('app.payload_money_keys(jsonb)', '028401e1ca05beeced0dc1a7fb66572f'),
  ('app.tenant_id()', '3554ca0bba12f4e646ec6564d3da3509' /* re-pinned on purpose by the MCP connector (PR 3a; was e5404d9d82574fe4a76d9c1ec3a9263f): the per-call context of connector_read as a second source (lead V5, option B, ADR-050 addendum 3); re-pinned on purpose by the MCP connector (PR 2, step 7; was 9120a54efc015457eae0667af6f4fe60): `and not app.is_connector()` (lead V5, ADR-050 addendum) */),
  ('app.role()', '20c68a6de547c0d43772793721080fb5' /* re-pinned on purpose by the MCP connector (PR 3a; was dd85c28301d5b1e8d50e31d23365d6ae): the per-call context of connector_read as a second source (lead V5, option B, ADR-050 addendum 3); re-pinned on purpose by the MCP connector (PR 2, step 7; was 69915b58e501ac26de0f54d2df409994): `and not app.is_connector()` (lead V5, ADR-050 addendum) */),
  ('app.app_user_id()', '624b235ae728e379f8768fb55e2853d7' /* re-pinned on purpose by the MCP connector (PR 3a; was 07766f349f494c2c9937a7dbc26351ba): the per-call context of connector_read as a second source (lead V5, option B, ADR-050 addendum 3); re-pinned on purpose by the MCP connector (PR 2, step 7; was 1571cf2fb0444cbe443e91eb09cf6045): `and not app.is_connector()` (lead V5, ADR-050 addendum) */);
select is((select count(*)::int from unchanged u where to_regprocedure(u.sig) is not null), 21, 'all 21 "unchanged on purpose" functions exist (the casts name the exact signatures)');
select is((select string_agg(u.sig, ', ' order by u.sig) from unchanged u where md5(pg_get_functiondef(to_regprocedure(u.sig))) <> u.md5), null,
          'each equals its value on main (demo_purge_tables: its value after P2-7 S3, which adds invoice_vat_summary to the list): approve_invoice, produce_batch, split_batch, discard_batch, adjust_batch, fire_course, void_line, push_menu_item, push_list_json, menu_push_periods, discards_vs_push_json, forecast_json, reservations_day_json, kpi_sales_lines, order_line_portions, demo_purge_tables, tenant_has_operational_data, payload_money_keys, tenant_id, role, app_user_id');
-- Re-pinned on purpose by P2-7 S3 (was 244dbb02cefe9a6ea25146717a2bcbb4 and 58 names on main): invoice_vat_summary joins the list right before invoice (ADR-018; pgTAP 362 checks the position).
select is(md5(pg_get_functiondef('app.demo_purge_tables()'::regprocedure)), '420d4be1e82b0c768360361070bdf29b' /* re-pinned on purpose by invoice fixed costs (December 2026); was 388c1f5828f79d565ef17fa20f3278db: invoice_fixed_cost_link joins the purge list */ /* re-pinned on purpose by web push (was ff9b354f1efa632693281432010d2277): push_delivery and push_outbox join the list */ /* re-pinned on purpose by the MCP connector (PR 1, step 4; review finding 1): the demo reset also deletes connector_grant and tenant_connector_event ; was 184b7f9825ba4b3c658d4c2e903cfe15 */ /* re-pinned on purpose by comanda-uscite (step 3; was 7921893e) */ /* re-pinned on purpose by opening stock (step 5; was 5a0d9d6e) */, 'app.demo_purge_tables is main''s plus invoice_vat_summary (ADR-018)');
select is(cardinality(app.demo_purge_tables()), 67 /* re-pinned on purpose by invoice fixed costs (December 2026); was 66: invoice_fixed_cost_link */ /* re-pinned on purpose by web push (was 64: push_delivery, push_outbox) */ /* re-pinned on purpose by the MCP connector (PR 1, step 4; was 62: tenant_connector_event, connector_grant) */ /* re-pinned on purpose by comanda-uscite (step 3; was 61: uscita_call) */ /* re-pinned on purpose by opening stock (step 5; was 59) */, 'and the purge list holds 61 names (main''s 58, the P2-7 table and opening stock''s two)');

-- 2. The function catalogue: main's plus the 22 new functions -----------------------------------------------------------------------------------------
select is((select count(*)::int || ',' || md5(string_agg(p.oid::regprocedure::text, ',' order by p.oid::regprocedure::text collate "C")) from pg_proc p
            where p.pronamespace = 'public'::regnamespace
              and p.proname not in ('trace_lot_search', 'lot_capture', 'trace_lot', 'trace_batch', 'trace_order_line', 'trace_line_search', 'push_sell_through', 'reservations_covers')
              and p.proname not in (select o.name from p27_objs o where o.kind = 'public_fn')),
          '197,c6198abb810f014217e0bf905304b18d', 'the public functions other than the eight new ones are exactly those of main (197)');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace
              and p.proname in ('trace_lot_search', 'lot_capture', 'trace_lot', 'trace_batch', 'trace_order_line', 'trace_line_search', 'push_sell_through', 'reservations_covers')), 8, 'and the eight new public functions exist (205 in all)');
select is((select count(*)::int || ',' || md5(string_agg(p.oid::regprocedure::text, ',' order by p.oid::regprocedure::text collate "C")) from pg_proc p
            where p.pronamespace = 'app'::regnamespace
              and p.proname not in ('require_trace_reader', 'lot_code_norm', 'trace_constants', 'batch_family', 'batch_root', 'trace_lot_search_json', 'lot_capture_json', 'trace_lot_json', 'trace_batch_json',
                                    'trace_line_search_json', 'trace_line_json', 'push_sell_through_json', 'require_covers_reader', 'reservations_covers_json')
              and p.proname not in (select o.name from p27_objs o where o.kind = 'app_fn')),
          '433,0a3618ccb6d95b0adfa5ce155fc151eb' /* re-pinned on purpose by the MCP connector (PR 3b; was 432,04d11932103a517862e0443c6e504017): the six-argument overload of app.create_staff_reservation_at */ /* re-pinned on purpose by comanda-uscite (step 13; was 432,842f4e64b6e0508ee30877add21f58c9: the four keyed kitchen helpers take the uscita key) */, 'the app functions other than the 14 new ones are exactly those of main (432)');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'app'::regnamespace
              and p.proname in ('require_trace_reader', 'lot_code_norm', 'trace_constants', 'batch_family', 'batch_root', 'trace_lot_search_json', 'lot_capture_json', 'trace_lot_json', 'trace_batch_json',
                                'trace_line_search_json', 'trace_line_json', 'push_sell_through_json', 'require_covers_reader', 'reservations_covers_json')), 14, 'and the 14 new app functions exist (446 in all)');

-- 3. No new table, column, constraint, trigger, policy or enum value (D-P1) ---------------------------------------------------------------------------
select is((select count(*)::int || ',' || md5(string_agg(c.relnamespace::regnamespace::text || '.' || c.relname, ',' order by c.relnamespace::regnamespace::text, c.relname collate "C"))
             from pg_class c where c.relnamespace in ('public'::regnamespace, 'app'::regnamespace) and c.relkind in ('r', 'p', 'v', 'm')
               and c.relname not in (select o.name from p27_objs o where o.kind in ('table', 'app_table'))),
          '70,540ac1ec44f4ed942101410e45ba09f1', 'the tables and views of public and app are main''s (70): no new table');
select is((select count(*)::int || ',' || md5(string_agg(c.relnamespace::regnamespace::text || '.' || c.relname || '.' || a.attname || ':' || format_type(a.atttypid, a.atttypmod) || ':' || a.attnotnull::text || ':' || a.attgenerated::text,
                                                          ',' order by c.relnamespace::regnamespace::text, c.relname, a.attname collate "C"))
             from pg_class c join pg_attribute a on a.attrelid = c.oid
            where c.relnamespace in ('public'::regnamespace, 'app'::regnamespace) and c.relkind in ('r', 'p') and a.attnum > 0 and not a.attisdropped
              and c.relname not in (select o.name from p27_objs o where o.kind in ('table', 'app_table'))
              and c.relname || '.' || a.attname not in (select o.name from p27_objs o where o.kind = 'column')),
          '749,9ed80b28c7e8a568a80ffd7c460ca1d9', 'the columns of those tables, with type, nullability and generation, are main''s (749): no origin column, no new column');
-- The constraints of the schemas our migrations own (public, and app; SP2 S1 also creates platform, which these pins do not cover: pgTAP 430 does) are pinned by structure, not by
-- pg_get_constraintdef text or ::regclass text, both of which depend on the server version or the session's search_path: schema, table, name,
-- type, our key columns in order, the referenced table and columns when they are ours (a reference into a Supabase-managed or shim schema such
-- as auth.users counts as 'external', our side only), FK update/delete/match actions and the deferrable/deferred/validated flags. Supabase and
-- shim schemas (auth, storage, realtime, extensions, cron, net, vault) are out of scope. Any constraint added, removed, renamed or re-keyed in
-- our schemas changes the value. CHECK bodies are not hashed; P2-2's migrations are kept free of DDL by tests/config/p2-2-preserves.test.ts.
-- Value from a native build of main's migrations (e5eade0 + docs-only merges): app 30, public 584. P2-2 adds no constraint.
select diag('constraints per owned schema: ' || (select string_agg(x, ', ' order by x) from (
          select n.nspname || ' ' || count(*) as x from pg_constraint c join pg_namespace n on n.oid = c.connamespace
           where n.nspname in ('public', 'app') group by n.nspname) s));
select is((select count(*)::int || ',' || md5(string_agg(
             n.nspname || '.' || t.relname || '.' || c.conname || ':' || c.contype::text
             || ':' || coalesce((select string_agg(a.attname, ',' order by k.ord) from unnest(c.conkey) with ordinality k(n, ord)
                                   join pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.n), '')
             || ':' || case when rn.nspname in ('public', 'app') then rn.nspname || '.' || rt.relname || '(' ||
                              coalesce((select string_agg(a.attname, ',' order by k.ord) from unnest(c.confkey) with ordinality k(n, ord)
                                         join pg_attribute a on a.attrelid = c.confrelid and a.attnum = k.n), '') || ')'
                            when c.contype = 'f' then 'external' else '' end
             || ':' || c.confupdtype::text || c.confdeltype::text || c.confmatchtype::text
             || ':' || c.condeferrable::text || c.condeferred::text || c.convalidated::text,
             ',' order by n.nspname, t.relname, c.conname collate "C"))
             from pg_constraint c
             join pg_namespace n on n.oid = c.connamespace
             join pg_class t on t.oid = c.conrelid
             left join pg_class rt on rt.oid = c.confrelid
             left join pg_namespace rn on rn.oid = rt.relnamespace
            where n.nspname in ('public', 'app')
              and t.relname not in (select o.name from p27_objs o where o.kind in ('table', 'app_table'))
              and t.relname || '.' || c.conname not in (select o.name from p27_objs o where o.kind = 'constraint')),
          '612,bc47c5af6639c13773911053a19c39e6' /* re-pinned on purpose by SP2 (step S3; was 613,e99102142829f573e86af7c2bcfa2d4d: app_user_auth_id_key removed, H5) */ /* re-pinned on purpose by SP2 (step S1; was 614,0a0ad4954ee4c9d060eef6cae44a6a98: tenant_vat_number_key removed, H1; an exclusion cannot hide a removal) */ /* earlier: re-pinned on purpose by comanda-uscite (step 13; was 614,46cfcd4ce5b529bb3557d02974fd813f: kitchen_event_shape_ck gains the uscita ticket branch) */, 'the constraints of public and app are main''s by structure (612 since SP2 S1 and S3 dropped tenant_vat_number_key and app_user_auth_id_key): none added, removed, renamed or re-keyed');
select is((select count(*)::int || ',' || md5(string_agg(t.tgrelid::regclass::text || '.' || t.tgname, ',' order by t.tgrelid::regclass::text, t.tgname collate "C"))
             from pg_trigger t join pg_class tc on tc.oid = t.tgrelid where not t.tgisinternal and tc.relnamespace in ('public'::regnamespace, 'app'::regnamespace)
               and tc.relname not in (select o.name from p27_objs o where o.kind in ('table', 'app_table'))
               and tc.relname || '.' || t.tgname not in (select o.name from p27_objs o where o.kind = 'trigger')),
          '124,9ca96081df348da6fa79feafb8f45e5d', 'the triggers are main''s (124): no new trigger');
select is((select count(*)::int || ',' || md5(string_agg(pol.polrelid::regclass::text || '.' || pol.polname, ',' order by pol.polrelid::regclass::text, pol.polname collate "C"))
             from pg_policy pol join pg_class pc on pc.oid = pol.polrelid where pc.relnamespace in ('public'::regnamespace, 'app'::regnamespace)
               and pc.relname not in (select o.name from p27_objs o where o.kind in ('table', 'app_table'))
               and pc.relname || '.' || pol.polname not in (select o.name from p27_objs o where o.kind = 'policy')),
          '71,c246f155f708cebe2d69133c8f1e1ae9', 'the row-level security policies are main''s (71)');
select is((select count(*)::int || ',' || md5(string_agg(e.enumtypid::regtype::text || '.' || e.enumlabel, ',' order by e.enumtypid::regtype::text, e.enumsortorder))
             from pg_enum e join pg_type et on et.oid = e.enumtypid where et.typnamespace in ('public'::regnamespace, 'app'::regnamespace)
               and et.typname <> 'fixed_cost_category' /* left out on purpose by invoice fixed costs (December 2026): a new enum of six values */),
-- re-pinned on purpose by opening stock (step 3; was 92,5e4c067f10066e0feb287bbfaeb3c636): stock_movement_type gains `opening` (20261206210000). Not in plan section 3.11; found by the full run.
          '94,1e39fedf30e8e1c7e60528395d6d33ae' /* re-pinned on purpose by the manual ingredient price (was 93,9b1ca14d6e57cf2c1d5b16bc4ecc4554): cost_basis.manual */, 'the enum values are main''s plus stock_movement_type.opening (93) and cost_basis.manual (94)');
select is((select count(*)::int || ',' || md5(string_agg(i.indexname, ',' order by i.indexname collate "C")) from pg_indexes i
            where i.schemaname in ('public', 'app') and i.indexname not in ('raw_lot_lot_code_norm_idx', 'raw_lot_received_idx', 'raw_lot_supplier_idx', 'batch_split_from_idx')
              and i.tablename not in (select o.name from p27_objs o where o.kind in ('table', 'app_table'))
              and i.indexname not in (select o.name from p27_objs o where o.kind = 'index')),
          '203,0696d2d2a5a7dabe69c3df89a9df7038' /* re-pinned on purpose by SP2 (step S3; was 204,ce37649de2f44ccc7974d12ecade4822: the unique index of app_user_auth_id_key removed, H5) */ /* re-pinned on purpose by SP2 (step S1; was 205,3526abba8c1553df5a2fda0c5db9ff70: the unique index of tenant_vat_number_key removed, H1) */, 'the indexes other than the four P2-2 adds are main''s (203 since SP2 S1 and S3 dropped the VAT and auth_id unique indexes)');
select is((select count(*)::int from pg_indexes i where i.indexname in ('raw_lot_lot_code_norm_idx', 'raw_lot_received_idx', 'raw_lot_supplier_idx', 'batch_split_from_idx')), 4, 'and the four are there');

-- 4. The cron jobs and the alert registry --------------------------------------------------------------------------------------------------------
select is((select string_agg(jobname, ',' order by jobname collate "C") from cron.job), 'alert-rules,auth-purge,extract-invoices,kpi-rollup,ledger-invariants,mfa-failure-retention,reservation-mail,reservation-retention,web-push' /* re-pinned on purpose by web push */,
          'the cron jobs are main''s (eight, no new job)');
select is((select count(*)::int || ',' || md5(string_agg(k::text, '|' order by k.kind collate "C")) from app.alert_kind k), '15,09b9c6302f3c9c7c4265a70f73212d40', 'the alert registry is main''s (15 kinds, every row unchanged)');

select * from finish();
rollback;
