-- M19b steps 7 and 9 (docs/plans/2026-10-31-m19b-kitchen-done.md §3.2, §5; ADR-024): what M19b must not touch. Step 7: kitchen_event joins the demo purge list
-- immediately before order_line_cost, so it is deleted before the order lines, the sessions and the users it references, and the list is otherwise the M21 list. Step 9: the procedures, helpers, lists and checks of M17-M21 are byte for byte what they were.
begin;
create extension if not exists pgtap with schema extensions;
select plan(31);

-- The purge list -------------------------------------------------------------------------------------------------------------------
select is((select array_agg(n order by o) from unnest(app.demo_purge_tables()) with ordinality t(n, o) where n not in ('invoice_fixed_cost_link' /* re-pinned on purpose by invoice fixed costs (December 2026) */, 'push_delivery', 'push_outbox' /* re-pinned on purpose by web push (ADR-051) */, 'connector_grant', 'tenant_connector_event' /* re-pinned on purpose by the MCP connector (PR 1, step 4; review finding 1): the demo reset also deletes connector_grant and tenant_connector_event */, 'uscita_call' /* comanda-uscite, step 3, on purpose */, 'opening_draft_line', 'stock_opening' /* opening stock, step 5, on purpose */, 'invoice_vat_summary', 'kitchen_event', 'daily_kpi', 'dashboard_open', 'menu_push', 'service_override', 'service_schedule', 'reservation_email', 'reservation_event', 'reservation_table', 'reservation_contact', 'reservation', 'table_group_member', 'table_group', 'dining_table_booking', 'reservation_settings')),
          array['alert', 'audit_event',
                'staff_meal_confirmation', 'staff_meal_rule', 'batch_cost', 'batch_movement', 'batch_input', 'batch',
                'count_line', 'count_session', 'stock_movement', 'raw_lot',
                'price_history', 'payable', 'invoice_duplicate_decision', 'invoice_line', 'invoice',
                'ingredient_cost_basis', 'fixed_cost_period',
                'applied_op', 'order_line_cost', 'order_line', 'table_session', 'dining_table', 'sale_settings', 'menu_item_price', 'menu_item',
                'recipe_price', 'recipe_line', 'recipe', 'recipe_key',
                'supplier_item', 'supplier', 'ingredient', 'location', 'cost_centre',
                'staff_session', 'auth_attempt', 'venue_device', 'device_enrolment',
                'day_close',
                'app_user', 'tenant'],
          'the purge list is the one M21 merged plus kitchen_event, in the same order (M22''s daily_kpi and dashboard_open are left out: M22 merge; M23''s menu_push too, step 1; M25c''s service_override and service_schedule too, step 1), and the nine reservation tables of the reservations feature (A1)');
select is((select count(*)::int from unnest(app.demo_purge_tables()) n where n = 'kitchen_event'), 1, 'kitchen_event is listed once');
select is((select o from unnest(app.demo_purge_tables()) with ordinality t(n, o) where n = 'kitchen_event') + 1,
          (select o from unnest(app.demo_purge_tables()) with ordinality t(n, o) where n = 'order_line_cost'), 'kitchen_event is listed immediately before order_line_cost');
select ok((select o from unnest(app.demo_purge_tables()) with ordinality t(n, o) where n = 'kitchen_event')
        < least((select o from unnest(app.demo_purge_tables()) with ordinality t(n, o) where n = 'order_line'),
                (select o from unnest(app.demo_purge_tables()) with ordinality t(n, o) where n = 'table_session'),
                (select o from unnest(app.demo_purge_tables()) with ordinality t(n, o) where n = 'app_user')),
        'and so before order_line, table_session and app_user, which it references');

-- What M19b must not touch (md5 of prosrc taken on the tree before M19b's migrations, i.e. main with M21 merged, 0c73030) -----------------------
-- re-pinned on purpose by P2-0b A4 (was 83ac74bc4f6a90819913e66747f4f6b6)
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'fire_course' and pronamespace = 'public'::regnamespace), '1,bcc563f77e39c64fe60e44e884ebe03e' /* re-pinned on purpose by comanda-uscite (step 5; was 1,da02adc28182bd691664b5d890339b6d) */, 'public.fire_course: one definition, re-pinned on purpose by P2-0b A4');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'void_line' and pronamespace = 'public'::regnamespace), '1,539b71280e30433f866b9484ad5d318b' /* re-pinned on purpose by comanda-uscite (step 7; was 1,5d175ff95794d3bce2b55d26491989df) */, 'public.void_line: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'close_table' and pronamespace = 'public'::regnamespace), '1,883534f4a8466e0eeef298d805c10b29', 'public.close_table: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'session_bill' and pronamespace = 'public'::regnamespace), '1,79d824714f8b3b26aa79dbb92cf48833', 'public.session_bill: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'order_view' and pronamespace = 'public'::regnamespace), '1,04b4cc964ca981ca2ac791c8e75ef3ae' /* re-pinned on purpose by comanda-uscite (step 17; was 1,a05c5bcd) */, 'public.order_view: one definition, re-pinned on purpose by comanda-uscite M7 (adds uscite; pgTAP 428), earlier by DS-BQ-2 (opener and coperto)'); -- re-pinned on purpose by DS-BQ-2 (was 44a075d2755ea0a66cb585eb0fd401b0)
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'tables_list' and pronamespace = 'public'::regnamespace), '1,01097e73e95951f0ac349e5d19697d6a' /* re-pinned on purpose by comanda-uscite (step 17; was 1,1bea4a58) */, 'public.tables_list: one definition, re-pinned on purpose by comanda-uscite M7 (adds session.uscite; pgTAP 428), earlier by BQ-1 (20261205100000 adds session.unsentCount; the pin was f9dc48f18477964c93416dcc1f9cfdbe), earlier re-pinned by reservations (A7b, joinedTo.overtime limited to the booking seated on the lead''s open session)');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'apply_op' and pronamespace = 'public'::regnamespace), '1,5b6710a9fe6eca1c7d44ae84d880db5e', 'public.apply_op: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'apply_op_dispatch' and pronamespace = 'app'::regnamespace), '1,3350471e2c0daf230b5ee542702d50ad' /* re-pinned on purpose by comanda-uscite (step 5; was 1,43cfcbb590e039e1990b44a341b54b62) */, 'app.apply_op_dispatch: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'close_session_at' and pronamespace = 'app'::regnamespace), '1,fb0435c35f0dad485b601f986a3dadff' /* re-pinned on purpose by comanda-uscite (step 18; was 1,249f1f5a) */, 'app.close_session_at: one definition, re-pinned on purpose by comanda-uscite M8 (the uscita_waiting refusal; pgTAP 429)'); -- re-pinned on purpose by SP1 (step 6; was 1,845becea17ad49fb545ea34367d9a01f)
-- order_line_json: re-pinned on purpose by P2-0b A3 (the value below is its definition after that step)
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'order_line_json' and pronamespace = 'app'::regnamespace), '1,c7f679ff420141480c58b1ec2a32d4cb' /* re-pinned on purpose by comanda-uscite (step 4; was 1,43d4be8ca3857ea169503ac63ea1b78f) */, 'app.order_line_json: one definition, re-pinned on purpose by P2-0b A3');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'order_line_guard' and pronamespace = 'app'::regnamespace), '1,912d89d98c588c74b95367a573bf4679' /* re-pinned on purpose by comanda-uscite (step 3; was 1,8565b2a85167dc17b683b10c6ed05154) */, 'app.order_line_guard: one definition, re-pinned on purpose by P2-0b A1 (was 0be1a328ad7b827a4292f2276950a259)');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'require_kitchen_reader' and pronamespace = 'app'::regnamespace), '1,8ae61ca46d37ea7e3e9178f8a7c987c4', 'app.require_kitchen_reader: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'business_date' and pronamespace = 'app'::regnamespace), '1,091124d73dbb308b0915f7738e72e53c', 'app.business_date: one definition, unchanged');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'sync_op_kinds' and pronamespace = 'app'::regnamespace), '1,cfbbea7d96040a19a6fc4c85730b01cc' /* re-pinned on purpose by comanda-uscite (step 5; was 1,6b730013524c0b221afa005927fb092f) */, 'app.sync_op_kinds: one definition, unchanged');
-- re-pinned on purpose by P2-0b A4 (was cb226f12ad010a3c293dfec5220c24db)
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'ledger_checks_body' and pronamespace = 'app'::regnamespace), '1,f6d517a90ca6c7c359374ee0d7d7b170', 'app.ledger_checks_body: one definition, re-pinned on purpose by P2-0b A4');

-- What M19b replaces on purpose: the board read, pinned to its M19b text (changing it again is a decision, not a drive-by)
-- re-pinned on purpose by P2-0b A5 (was 5d6b9927d39c5351533a5b8b5e109f5a)
-- re-pinned on purpose by comanda-uscite (step 13; was 962c2144f46fbc972931a5b5190589c4): the board by uscita
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'kitchen_ticket_rows' and pronamespace = 'app'::regnamespace), '1,5810c07d2ee1323ad565e7ba70fe73e7', 'app.kitchen_ticket_rows: one definition, re-pinned on purpose by P2-0b A5 and comanda-uscite step 13');
select is((select count(*)::int || ',' || min(md5(prosrc)) from pg_proc where proname = 'kitchen_tickets' and pronamespace = 'public'::regnamespace), '1,a42b896d6e92d4cf2fa224c3e010e2e4', 'public.kitchen_tickets: one definition, the M19b text');

-- Kitchen marks are not offline ops (AT12), nothing else is added to the check constraints or the registries ------------------------------------
select is((select app.sync_op_kinds()), array['open_table', 'add_line', 'edit_line', 'remove_line', 'fire', 'void_line', 'call_uscita' /* added on purpose by comanda-uscite (step 5) */]::text[], 'AT12: app.sync_op_kinds() is still the six of M20: kitchen writes are not op kinds');
select is((select count(*)::int from app.alert_kind), 15, 'the alert registry still holds 15 kinds');
select is((select md5(string_agg(k::text, '|' order by k.kind collate "C")) from app.alert_kind k), '09b9c6302f3c9c7c4265a70f73212d40', 'and every row is the one before M19b (md5)');
select is((select md5(pg_get_constraintdef(oid)) from pg_constraint where conrelid = 'public.audit_event'::regclass and conname = 'audit_event_entity_type_check'),
          '029d37df2031dd4c6a9a74c3353b29ec' /* on purpose by opening stock (step 5; was 72e5b28132df039351b652a126ed03a3) */, 'audit_event_entity_type_check re-pinned on purpose by reservations (A2)'); /* re-pinned on purpose by the MCP connector (PR 1, steps 3 and 4: tenant.connector_enabled/disabled, connector_grant.created/revoked, entity type connector_grant; was 8dfaecfa6f53bcbea28c6b96bc14c7ef) */ -- re-pinned on purpose by the MCP connector (PR 3b; was 16c8c01316d8775842e9651844f6c83e): entity type reservation and reservation.created_by_connector
select is((select md5(pg_get_constraintdef(oid)) from pg_constraint where conrelid = 'public.audit_event'::regclass and conname = 'audit_event_action_check'),
          'ae4ce8ea8b5faa6ffee558cd0dc3fa2f' /* re-pinned on purpose by web push (app_user.push_subscribed, app_user.push_unsubscribed; was 8a1a9fa11205023b62a35386e6ec02aa) */ /* re-pinned on purpose by the MCP catalogue write tools (four connector audit actions; was 249529e17fab537ac9dc1c0e35c255a3) */ /* re-pinned on purpose by the manual ingredient price (ingredient.cost_basis_changed, ingredient.manual_price_set; was 12b15705c578f08f1ec4e07a8c30dcbe) */ /* on purpose by opening stock (step 5; was 014e2adc1b25094e2196b7f889851fef) */ /* re-pinned on purpose by P2-7 S4: invoice.imported_xml */, 'audit_event_action_check re-pinned on purpose by reservations (A2)'); /* re-pinned on purpose by the MCP connector (PR 1, steps 3 and 4: tenant.connector_enabled/disabled, connector_grant.created/revoked, entity type connector_grant; was f1bcb630ef53cdc857e3c2b5944bd31f) */ -- md5 re-pinned on purpose by P2-1 A3 (six MFA audit actions) -- re-pinned on purpose by the MCP connector (PR 3b; was 322fcf6abf1a60fd0e6800f899efc4b7): entity type reservation and reservation.created_by_connector

-- New objects --------------------------------------------------------------------------------------------------------------------------------
-- re-pinned on purpose by web push (ADR-051): push_delivery, push_outbox, push_subscription join the public tables.
select is((select string_agg(tablename::text, ',' order by tablename::text collate "C") from pg_tables where schemaname = 'public'),
          'alert,app_user,applied_op,audit_event,auth_attempt,batch,batch_cost,batch_input,batch_movement,connector_grant,cost_centre,count_line,count_session,daily_kpi,dashboard_open,day_close,device_enrolment,dining_table,dining_table_booking,fixed_cost_period,ingredient,ingredient_cost_basis,invoice,invoice_duplicate_decision,invoice_fixed_cost_link,invoice_line,invoice_vat_summary,kitchen_event,location,menu_item,menu_item_price,menu_push,opening_draft_line,order_line,order_line_cost,payable,price_history,push_delivery,push_outbox,push_subscription,raw_lot,recipe,recipe_key,recipe_line,recipe_price,reservation,reservation_contact,reservation_email,reservation_event,reservation_settings,reservation_table,sale_settings,service_override,service_schedule,staff_meal_confirmation,staff_meal_rule,staff_session,stock_movement,stock_opening,supplier,supplier_item,table_group,table_group_member,table_session,tenant,tenant_close_code,tenant_connector_event,tenant_vat_rate,uscita_call,venue_device' /* re-pinned on purpose by the MCP connector (PR 1, steps 3 and 4: tenant_connector_event and connector_grant) */ /* uscita_call added on purpose by comanda-uscite (step 3) */, -- re-pinned on purpose by opening stock (step 5): opening_draft_line, stock_opening
          'the public tables are those of M21 plus kitchen_event (and M22''s daily_kpi and dashboard_open: M22 merge; M23''s menu_push, step 1)'); -- re-pinned on purpose by SP1 (tenant_vat_rate, tenant_close_code)
select is((select string_agg(proname::text, ',' order by proname::text collate "C") from pg_proc where pronamespace = 'public'::regnamespace and proname in ('kitchen_mark_line', 'kitchen_set_ticket')),
          'kitchen_mark_line,kitchen_set_ticket', 'the public functions M19b adds are kitchen_mark_line and kitchen_set_ticket');
select is((select md5(string_agg(proname::text, ',' order by proname::text collate "C")) from pg_proc
            where pronamespace = 'public'::regnamespace
              and proname not in ('invoice_xml_precheck', 'import_xml_invoices', 'review_replace_with_xml', 'finish_pin_change', 'mfa_accounts', 'set_mfa_enforcement', 'mfa_reset_service_begin', 'mfa_reset_service_failed', 'mfa_gate', 'mfa_status', 'mfa_attempt_allowed', 'mfa_record_failure', 'mfa_enrol_check', 'mfa_record_enrolled', 'mfa_unenrol_check', 'mfa_record_unenrolled', 'weight_settings', 'set_weight_settings', 'kitchen_mark_line', 'kitchen_set_ticket', 'avt_report', 'kpi_items', 'kpi_report', 'record_dashboard_open', 'unmapped_items', 'push_menu_item', 'push_list', 'forecast', 'discards_vs_push', 'business_date_of', 'kpi_services', 'day_services', 'service_periods', 'set_service_periods', 'set_session_service', 'reservation_settings', 'set_reservation_settings', 'table_booking', 'set_table_booking', 'create_table_group', 'deactivate_table_group', 'accept_reservation', 'decline_reservation', 'move_reservation', 'assign_reservation_tables', 'mark_reservation', 'seat_reservation', 'erase_reservation_contact', 'create_staff_reservation', 'reservations_day', 'reservation_detail', 'reservations_pending_count', 'split_reservation_tables', 'reservation_page', 'reservation_slots', 'request_reservation', 'reservation_cancel_view', 'cancel_reservation', 'reservation_mail_claim', 'reservation_mail_finish', 'trace_lot_search', 'lot_capture', 'trace_lot', 'trace_batch', 'trace_order_line', 'trace_line_search', 'push_sell_through', 'reservations_covers',
              'tenant_settings', 'set_tenant_settings',
              'reverse_opening_stock' /* left out on purpose by opening stock (step 9) */,
              'post_opening_stock', 'opening_history', 'opening_stock_summary' /* left out on purpose by opening stock (step 7) */,
              'opening_draft', 'opening_draft_put', 'opening_draft_remove', 'opening_draft_clear' /* left out on purpose by opening stock (step 6) */,
              'call_uscita' /* left out on purpose by comanda-uscite (step 5) */,
              'select_tenant', 'my_memberships' /* re-pinned on purpose by SP2 (step S4; was: not left out, the two functions are new) */,
              'platform_bootstrap_admin' /* SP3 step 4: re-pinned on purpose by SP3 (step 4; was: not left out, new in 20261208100300_platform_bootstrap.sql) */,
              'platform_record_script_run' /* SP3 step 5: re-pinned on purpose by SP3 (step 5; was: not left out, new in 20261208100400_platform_script_audit.sql) */,
              'platform_mfa_attempt_allowed' /* SP3 step 9: re-pinned on purpose by SP3 (step 9; was: not left out, new in 20261208100500_platform_mfa.sql) */,
              'platform_mfa_record_failure' /* SP3 step 9: re-pinned on purpose by SP3 (step 9; was: not left out, new in 20261208100500_platform_mfa.sql) */,
              'platform_mfa_record_enrolled' /* SP3 step 9: re-pinned on purpose by SP3 (step 9; was: not left out, new in 20261208100500_platform_mfa.sql) */,
              'platform_tenants' /* SP3 step 11: re-pinned on purpose by SP3 (step 11; was: not left out, new in 20261208100700_platform_metadata.sql) */,
              'platform_tenant' /* SP3 step 11: re-pinned on purpose by SP3 (step 11; was: not left out, new in 20261208100700_platform_metadata.sql) */,
              'platform_audit' /* SP3 step 11: re-pinned on purpose by SP3 (step 11; was: not left out, new in 20261208100700_platform_metadata.sql) */,
              'platform_open_tenant' /* SP3 step 11: re-pinned on purpose by SP3 (step 11; was: not left out, new in 20261208100700_platform_metadata.sql) */,
              'platform_notices' /* SP3 step 12: re-pinned on purpose by SP3 (step 12; was: not left out, new in 20261208100800_platform_notices.sql) */,
              'platform_notice_mark' /* SP3 step 12: re-pinned on purpose by SP3 (step 12; was: not left out, new in 20261208100800_platform_notices.sql) */,
              'platform_me' /* SP3 step 12: re-pinned on purpose by SP3 (step 12; was: not left out, new in 20261208100800_platform_notices.sql) */,
              'platform_add_notice' /* SP3 step 12: re-pinned on purpose by SP3 (step 12; was: not left out, new in 20261208100800_platform_notices.sql) */,
              'select_console' /* SP3 step 13: re-pinned on purpose by SP3 (step 13; was: not left out, new in 20261208100900_console_session.sql) */,
              'platform_leave_console' /* SP3 step 13: re-pinned on purpose by SP3 (step 13; was: not left out, new in 20261208100900_console_session.sql) */,
              'set_connector_enabled' /* MCP connector step 3: re-pinned on purpose by the MCP connector (PR 1, step 3; was: not left out, new in 20261208101300_connector_switch.sql) */,
              'connector_grant' /* MCP connector step 4: re-pinned on purpose by the MCP connector (PR 1, step 4; was: not left out, new in 20261208101400_connector_grant.sql) */,
              'connector_revoke' /* MCP connector step 4: re-pinned on purpose by the MCP connector (PR 1, step 4; was: not left out, new in 20261208101400_connector_grant.sql) */,
              'connector_grants' /* MCP connector step 4: re-pinned on purpose by the MCP connector (PR 1, step 4; was: not left out, new in 20261208101400_connector_grant.sql) */,
              'connector_state' /* MCP connector step 4: re-pinned on purpose by the MCP connector (PR 1, step 4; was: not left out, new in 20261208101400_connector_grant.sql) */,
              'connector_call_begin' /* MCP connector step 8: re-pinned on purpose by the MCP connector (PR 2, step 8; was: not left out, new in 20261208101700_connector_call.sql) */,
              'connector_calls' /* MCP connector step 8: re-pinned on purpose by the MCP connector (PR 2, step 8; was: not left out, new in 20261208101700_connector_call.sql) */,
              'connector_read' /* MCP connector step 10a: re-pinned on purpose by the MCP connector (PR 3a; was: not left out, new in 20261208101800_connector_reads.sql) */,
              'connector_booking_prepare' /* MCP connector step 10c: re-pinned on purpose by the MCP connector (PR 3b; was: not left out, new in 20261208102000_connector_booking.sql) */,
              'connector_booking_commit' /* MCP connector step 10c: re-pinned on purpose by the MCP connector (PR 3b; was: not left out, new in 20261208102000_connector_booking.sql) */,
              'connector_eligible_tenants' /* MCP connector step 10c: re-pinned on purpose by the MCP connector (PR 3b; was: not left out, new in 20261208102000_connector_booking.sql) */,
              'connector_write_prepare', 'connector_write_commit' /* MCP connector step 14: re-pinned on purpose by the MCP connector (catalogue write tools, step 14; was: not left out, new in 20261208102300_connector_catalogue_write.sql) */,
              'reservation_board' /* Prenotazioni board: re-pinned on purpose by the reservations board (was: not left out, new in 20261208102400_reservation_board.sql) */,
              'push_subscribe', 'push_unsubscribe', 'push_claim', 'push_finish' /* re-pinned on purpose by web push (ADR-051; was: not left out, new in 20261209100000_web_push.sql) */,
              'set_ingredient_manual_price' /* re-pinned on purpose by the manual ingredient price (was: not left out, new in 20261208102200_manual_ingredient_price.sql) */, 'fixed_cost_months', 'invoice_fixed_cost', 'set_invoice_fixed_cost' /* left out on purpose by invoice fixed costs (December 2026) */,
              'platform_mfa_enrol_check' /* SP3 step 9: re-pinned on purpose by SP3 (step 9; was: not left out, new in 20261208100550_platform_mfa_enrol_check.sql) */)), -- re-pinned on purpose by SP1 (step 7: tenant_settings and set_tenant_settings are left out too)
          '88008d44fe26ffc8ca1de35dc7a1a74e',
          'and the other public functions are exactly those of M21 (md5 of the sorted names; the five M22 adds are left out: M22 merge; M23''s push_menu_item, push_list, forecast and discards_vs_push too, steps 2 to 5; A5''s business_date_of, the waste-costs default range; M25c''s five service functions, steps 3 to 5; the reservations feature''s public functions, A2 on; P2-0b A2''s weight_settings and set_weight_settings, added to the list on purpose; P2-2''s trace functions, added on purpose as each step lands)');
select is((select string_agg(proname::text, ',' order by proname::text collate "C") from pg_proc
            where pronamespace = 'app'::regnamespace and proname like 'kitchen%' and proname not in ('kitchen_ticket_rows')),
          'kitchen_board_json,kitchen_line_done,kitchen_ticket_key,kitchen_ticket_lock,kitchen_ticket_open_lines,kitchen_ticket_state', 'and the app helpers M19b adds are the six of step 2 and the board json');
select is((select count(*)::int from pg_proc where pronamespace = 'app'::regnamespace and proname = 'require_kitchen_marker'), 1, 'plus app.require_kitchen_marker');

select * from finish();
rollback;
