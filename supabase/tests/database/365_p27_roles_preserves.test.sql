-- P2-7 S6 (docs/plans/2026-11-14-p2-7-xml-invoice-upload.md section 3.9, 5 S6): the role matrix of the three new public functions (invoice_xml_precheck, import_xml_invoices,
-- review_replace_with_xml) and what P2-7 leaves alone. Owner and admin (at aal2) pass the gate; chef, waiter, a PIN waiter and an admin at aal1 get 42501 (the P2-1 gate leaves
-- app.role() null); owner B passes the gate in its own tenant (tenant isolation of the ids is pgTAP 363 and 364). Each function is a security definer with an empty search_path,
-- executable by authenticated only. The 21 procedures and helpers P2-7 keeps unchanged are pinned by the md5 of their source (taken from a native build of main's migrations plus
-- P2-7's: none of P2-7's migrations replaces them, which tests/config/p2-7-preserves.test.ts also proves). The catalogue gains no table but invoice_vat_summary, no trigger but
-- invoice_xml_guard and the two of invoice_vat_summary, no policy but invoice_vat_summary_select and the re-created Storage insert policy; the cron jobs are main's.
-- pgTAP 341 (gate coverage) and 359 (catalogue pins), 194 and 196 (purge list and ledgers) run unchanged in the same suite. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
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
insert into public.app_user (id, tenant_id, auth_id, role, display_name, login_method) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111', 'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo', 'email'),
  ('b1000000-0000-4000-8000-00000000000b', '22222222-2222-4222-8222-222222222222', 'b0000000-0000-4000-8000-00000000000b', 'owner', 'Titolare B Demo', 'email'),
  ('c1000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111', 'c0000000-0000-4000-8000-00000000000c', 'chef', 'Chef Demo', 'email'),
  ('d1000000-0000-4000-8000-00000000000d', '11111111-1111-4111-8111-111111111111', 'd0000000-0000-4000-8000-00000000000d', 'waiter', 'Cameriere Demo', 'pin'),
  ('f1000000-0000-4000-8000-00000000000f', '11111111-1111-4111-8111-111111111111', 'f0000000-0000-4000-8000-00000000000f', 'admin', 'Admin Demo', 'email');

create function pg_temp.act_as(p_who text) returns void language sql as $$
  select set_config('request.jwt.claims', (jsonb_build_object('sub',
    case p_who when 'owner' then 'a0000000-0000-4000-8000-00000000000a' when 'admin' then 'f0000000-0000-4000-8000-00000000000f' when 'admin1' then 'f0000000-0000-4000-8000-00000000000f'
               when 'chef' then 'c0000000-0000-4000-8000-00000000000c' when 'ownerb' then 'b0000000-0000-4000-8000-00000000000b' else 'd0000000-0000-4000-8000-00000000000d' end,
    'role', 'authenticated', 'tenant_id', case when p_who = 'ownerb' then '22222222-2222-4222-8222-222222222222' else '11111111-1111-4111-8111-111111111111' end,
    'app_role', case when p_who = 'ownerb' then 'owner' when p_who in ('pin', 'waiter') then 'waiter' when p_who = 'admin1' then 'admin' else p_who end,
    'aal', case when p_who = 'admin' then 'aal2' else 'aal1' end) || case when p_who = 'pin' then jsonb_build_object('login', 'pin') else '{}'::jsonb end)::text, true) $$;
-- ok, or the SQLSTATE, of a statement run as the authenticated role.
create function pg_temp.state_of(stmt text) returns text language plpgsql as $$
begin
  execute stmt;
  return 'ok';
exception when others then
  return sqlstate;
end
$$;
grant execute on function pg_temp.state_of(text) to authenticated;
-- The three functions in order. Past the gate each answers something else: the precheck an object, the import invalid_request (an empty payload), the replace not_found (unknown ids).
create function pg_temp.matrix() returns text language sql as $$
  select pg_temp.state_of($q$ select public.invoice_xml_precheck(repeat('a', 64), 'IT12345678903', 'IT00000000000', null) $q$) || ','
      || pg_temp.state_of($q$ select public.import_xml_invoices('{}'::jsonb) $q$) || ','
      || pg_temp.state_of($q$ select public.review_replace_with_xml(gen_random_uuid(), gen_random_uuid()) $q$)
$$;
grant execute on function pg_temp.matrix() to authenticated;

-- 1. The role matrix ------------------------------------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.act_as('owner');
select is(pg_temp.matrix(), 'ok,P0001,P0002', 'owner: past the gate on all three (answer, invalid_request, not_found)');
select pg_temp.act_as('admin');
select is(pg_temp.matrix(), 'ok,P0001,P0002', 'admin at aal2: past the gate on all three');
select pg_temp.act_as('chef');
select is(pg_temp.matrix(), '42501,42501,42501', 'chef: 42501 on all three');
select pg_temp.act_as('waiter');
select is(pg_temp.matrix(), '42501,42501,42501', 'waiter: 42501 on all three');
select pg_temp.act_as('pin');
select is(pg_temp.matrix(), '42501,42501,42501', 'a PIN waiter: 42501 on all three');
select pg_temp.act_as('admin1');
select is(pg_temp.matrix(), '42501,42501,42501', 'admin at aal1 (the P2-1 gate): 42501 on all three');
select pg_temp.act_as('ownerb');
select is(pg_temp.matrix(), 'ok,P0001,P0002', 'owner B: past the gate in its own tenant');
reset role;
-- No session at all: the role is null.
set local role authenticated;
select set_config('request.jwt.claims', '', true);
select is(pg_temp.matrix(), '42501,42501,42501', 'no token: 42501 on all three');
reset role;
set local role anon;
select is(pg_temp.state_of($q$ select public.import_xml_invoices('{}'::jsonb) $q$), '42501', 'anon cannot execute the import (permission denied)');
select is(pg_temp.state_of($q$ select public.invoice_xml_precheck(repeat('a', 64), 'IT12345678903', null, null) $q$), '42501', 'nor the precheck');
select is(pg_temp.state_of($q$ select public.review_replace_with_xml(gen_random_uuid(), gen_random_uuid()) $q$), '42501', 'nor the replace');
reset role;

-- 2. Definers, search_path, grants ---------------------------------------------------------------------------------------------------------------------------------
select is((select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('invoice_xml_precheck', 'import_xml_invoices', 'review_replace_with_xml')
              and p.prosecdef and p.proconfig = array['search_path=""']), 3, 'the three are security definers with an empty search_path');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('invoice_xml_precheck', 'import_xml_invoices', 'review_replace_with_xml')
              and has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')), 3,
          'executable by authenticated only (not anon, not service_role)');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'app'::regnamespace and p.proname like 'xml\_%'
              and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('service_role', p.oid, 'execute'))), 0,
          'the app.xml_* helpers are closed to every API role');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'app'::regnamespace and p.proname like 'xml\_%'), 11, 'and there are eleven of them');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'app'::regnamespace and p.proname = 'invoice_xml_guard' and not has_function_privilege('authenticated', p.oid, 'execute')
              and not has_function_privilege('anon', p.oid, 'execute')), 1, 'the immutability guard cannot be called by an API role');

-- 3. What P2-7 leaves alone ------------------------------------------------------------------------------------------------------------------------------------------
create temp table unchanged (sch text, name text, want text);
insert into unchanged values
  ('app', 'app_user_id', '1,0aae94add862502e88ecf39532115524' /* re-pinned on purpose by the MCP connector (PR 3a; was 1,f7f9fddbe4d935d472343fd32b7179ff): the per-call context of connector_read as a second source (ADR-050 addendum 3); re-pinned on purpose by the MCP connector (PR 2, step 7; was 1,937b81ab6692f2bb603e820e5fddb3b3): `and not app.is_connector()` (lead V5, ADR-050 addendum) */),
  ('app', 'approval_blockers', '1,daa1cc9dfaa9eb216b9ef013736dd0e8' /* re-pinned on purpose by utility bills, credit notes and the competence month (20261212100000; was ded3a598706fab73ed789bb4316cb5da) */ /* re-pinned on purpose by approval-location (20261209100200: the location only for live stock lines); was 1,069570c... */),
  ('app', 'approval_lines', '1,124ea91c42da301fbc82f5243187f912'),
  ('app', 'automap_invoice', '1,f501fb644475a8f42c207a2e7a45e5a8'),
  -- Re-pinned on purpose (lead decision 2026-11-14, ADR-044 "Statistics-independent automap"): 20261204100500 replaces only its
  -- article lookup; main's source had md5 652871486f6b63a84f5ffc5c34bf3a4a. Semantics: 022 unchanged, 366 new.
  ('app', 'automap_lines', '1,3fed6c953febabdbd05787e570896d6f'),
  ('app', 'find_duplicate_invoice_in', '1,a52d2c5fbb662d5f043f9c6e6366da8c'),
  ('app', 'invoice_dup_lock_key', '1,7893c954bc1e351dda2a2c43e78b5e0a'),
  ('app', 'invoice_guard', '1,4c1707ecbf9460f17888b4ea3439b54f'),
  ('app', 'propagate_mapping', '1,dd5d3c1a8d8c0af7f8b3e2b6cb6ec5e7'),
  ('app', 'role', '1,f65339244c30fde0c48e2a816d189c07' /* re-pinned on purpose by the MCP connector (PR 3a; was 1,6f3ed42056733d8eb07f30c5fe3a4011): the per-call context of connector_read as a second source (ADR-050 addendum 3); re-pinned on purpose by the MCP connector (PR 2, step 7; was 1,cefd8c2cb6a62ff30395b893221cbb17): `and not app.is_connector()` (lead V5, ADR-050 addendum) */),
  ('app', 'tenant_id', '1,b2899e5c2948c90ceed13285fa4b821a' /* re-pinned on purpose by the MCP connector (PR 3a; was 1,119864b97fa052a5a1c504c9843c6a11): the per-call context of connector_read as a second source (ADR-050 addendum 3); re-pinned on purpose by the MCP connector (PR 2, step 7; was 1,bd42ec4cf9b574fea9e60e0da8ce6c7a): `and not app.is_connector()` (lead V5, ADR-050 addendum) */),
  ('public', 'approve_invoice', '1,a6540057e023d62c11f6cccc7a60a5d4' /* re-pinned on purpose by approval-location (20261209100200: the location only for live stock lines); was 1,ee09346... */), -- re-pinned on purpose by SP5 (PR 2): 20261209100500_entitlements_gate_invoices.sql re-creates public.approve_invoice (one app.require_feature line added or the SP5 enforce skip); was 531a08289065893b6a0dea9e964f20d4
  ('public', 'extraction_claim', '1,d17d0e3b0d912aa5965ee401b749a651'), -- re-pinned on purpose by SP5 (PR 2): 20261209101500_entitlements_cron_skip.sql re-creates public.extraction_claim (one app.require_feature line added or the SP5 enforce skip); was 6927592eb042a4b63c24e0a29ca7ac21
  ('public', 'extraction_complete', '1,3c2b5935462942a2223e08fb2e420ff0' /* re-pinned on purpose by utility bills, credit notes and the competence month (20261212100000; was 6cb0b3efb41fd011b12e753f58c44a1a) */),
  ('public', 'extraction_quality', '1,75bab4fc59f879e820043c8f9811f77a'),
  ('public', 'invoice_approval_preview', '1,ec583597622af2e022552ebc5bcae84e' /* re-pinned on purpose by approval-location (20261209100200: the location only for live stock lines); was 1,c499a30... */),
  ('public', 'reject_invoice', '1,7dc2e30d7fc7aa640b30c20dfb74878c'), -- re-pinned on purpose by SP5 (PR 2): 20261209100500_entitlements_gate_invoices.sql re-creates public.reject_invoice (one app.require_feature line added or the SP5 enforce skip); was b833a742f191eb4b9d846de85155f3e5
  ('public', 'review_clear_duplicate', '1,faa947aeb2a230ed69905f60929a75cb'), -- re-pinned on purpose by SP5 (PR 2): 20261209100500_entitlements_gate_invoices.sql re-creates public.review_clear_duplicate (one app.require_feature line added or the SP5 enforce skip); was 11bdd6c4053b8b16696f3b4557604643
  ('public', 'review_set_supplier', '1,6398dc52f9f0d6c909845bef4acfea56'), -- re-pinned on purpose by SP5 (PR 2): 20261209100500_entitlements_gate_invoices.sql re-creates public.review_set_supplier (one app.require_feature line added or the SP5 enforce skip); was 4186419dc5be5067fbc21dd702d1ebf9
  ('public', 'review_update_header', '1,2e35796a95d9a82d56e1920d60bd2ba4'), -- re-pinned on purpose by SP5 (PR 2): 20261209100500_entitlements_gate_invoices.sql re-creates public.review_update_header (one app.require_feature line added or the SP5 enforce skip); was e406a8eaa79098ec565735ebf923bdee
  ('public', 'review_update_line', '1,5899692c29e21a0d157d264285972bfe');; -- re-pinned on purpose by SP5 (PR 2): 20261209100500_entitlements_gate_invoices.sql re-creates public.review_update_line (one app.require_feature line added or the SP5 enforce skip); was 92843d874a2c7ad5983ec9a4e536ad39
select is((select count(*)::int from unchanged), 21, 'the list of unchanged-on-purpose functions has 21 entries (the plan''s list)');
select is((select count(*)::int from unchanged u where (select count(*)::int || ',' || coalesce(min(md5(p.prosrc)), '-') from pg_proc p where p.pronamespace = u.sch::regnamespace and p.proname = u.name) = u.want), 21,
          'each has one definition and its source is the one on main (md5 of the source)');
select is((select string_agg(u.sch || '.' || u.name, ', ') from unchanged u
            where (select count(*)::int || ',' || coalesce(min(md5(p.prosrc)), '-') from pg_proc p where p.pronamespace = u.sch::regnamespace and p.proname = u.name) <> u.want), null, 'none is named as changed');

-- 4. The catalogue gains only what the plan lists --------------------------------------------------------------------------------------------------------------------
select is((select count(*)::int from pg_class where relnamespace in ('public'::regnamespace, 'app'::regnamespace) and relkind in ('r', 'p', 'v', 'm')), 91 /* re-pinned on purpose by SP5 (PR 1); was 87: tenant_subscription_event, tenant_feature_override, tenant_entitlement_mode_event, app.entitlement_observation */ /* re-pinned on purpose by invoice fixed costs (December 2026); was 86: invoice_fixed_cost_link */ /* re-pinned on purpose by web push (was 83): push_subscription, push_outbox, push_delivery */ /* re-pinned on purpose by the MCP catalogue write tools (was 82): app.connector_write_pending */ /* re-pinned on purpose by the MCP connector (PR 3b; was 81): app.connector_booking_nonce */ /* re-pinned on purpose by the MCP connector (PR 3a; was 80): app.connector_context */ /* re-pinned on purpose by the MCP connector (PR 2, step 8; was 79): app.connector_call */ /* re-pinned on purpose by the MCP connector (PR 1, steps 3 and 4; was 77): tenant_connector_event, connector_grant */ /* re-pinned on purpose by SP2 (step S3; was 76): app.session_tenant */ /* earlier: re-pinned on purpose by comanda-uscite (step 3; was 75): uscita_call */, 'the tables and views of public and app: main''s 70, invoice_vat_summary, tenant_vat_rate and tenant_close_code, and opening stock''s stock_opening and opening_draft_line'); -- re-pinned on purpose by SP1 (step 3: 71 to 72; step 5: 72 to 73, tenant_close_code); re-pinned on purpose by opening stock (step 5: 73 to 75)
select is((select string_agg(c.relname::text, ',' order by c.relname) from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relname like 'invoice%'),
          'invoice,invoice_duplicate_decision,invoice_fixed_cost_link,invoice_line,invoice_vat_summary', 'the invoice tables are the three of main and the new one');
select is((select count(*)::int from pg_trigger t join pg_class c on c.oid = t.tgrelid where not t.tgisinternal and c.relnamespace in ('public'::regnamespace, 'app'::regnamespace)), 160 /* re-pinned on purpose by merge ingredients (was 158): invoice_line_ingredient_not_merged, supplier_item_ingredient_not_merged */ /* re-pinned on purpose by SP5 (PR 2); was 155: the three app.gate_feature triggers (cost_centre, location, invoice; 20261209101300) */ /* re-pinned on purpose by SP5 (PR 1); was 147: six append-only guards of the three entitlement tables, the override guard and tenant_provision_plan */ /* re-pinned on purpose by invoice fixed costs (December 2026); was 145: the two append-only guards of invoice_fixed_cost_link */ /* re-pinned on purpose by web push (was 144): reservation_event_push_enqueue */ /* re-pinned on purpose by the MCP connector (PR 2, step 8; was 142): connector_call's two guards */ /* re-pinned on purpose by the MCP connector (PR 1, steps 3 and 4; was 137): the two append-only guards of tenant_connector_event, connector_grant's update guard, no-delete and no-truncate */ /* re-pinned on purpose by SP3 (step 3; was 136): SP3's staff/member guard on app_user */ /* re-pinned on purpose by SP2 (step S3; was 135): app_user_pin_single_membership */ /* re-pinned on purpose by SP2 (step S1; was 134): the trigger tenant_set_organisation */ /* earlier: re-pinned on purpose by comanda-uscite (step 3; was 132): uscita_call's two append-only guards */,
          'the triggers: main''s 124, three, and SP1''s three (the two sale VAT checks and the tenant seed), and opening stock''s two append-only guards of stock_opening, and SP2''s tenant_set_organisation and app_user_pin_single_membership, and SP3''s staff/member guard on app_user'); -- re-pinned on purpose by SP1 (step 3: 127 to 130); re-pinned on purpose by opening stock (step 5: 130 to 132)
select is((select string_agg(c.relname || '.' || t.tgname, ',' order by c.relname, t.tgname collate "C") from pg_trigger t join pg_class c on c.oid = t.tgrelid
            where not t.tgisinternal and c.relnamespace = 'public'::regnamespace and (c.relname = 'invoice_vat_summary' or t.tgname = 'invoice_xml_guard')),
          'invoice.invoice_xml_guard,invoice_vat_summary.invoice_vat_summary_append_only,invoice_vat_summary.invoice_vat_summary_no_truncate', 'which are invoice_xml_guard and the two append-only guards of the VAT summary');
select is((select count(*)::int from pg_policy p join pg_class c on c.oid = p.polrelid where c.relnamespace in ('public'::regnamespace, 'app'::regnamespace)), 84 /* re-pinned on purpose by SP5 (PR 1); was 81: the select policies of the three entitlement tables */ /* re-pinned on purpose by invoice fixed costs (December 2026); was 80: invoice_fixed_cost_link_select */ /* re-pinned on purpose by web push (was 79): push_subscription_select */ /* re-pinned on purpose by the MCP connector (PR 1, step 3; was 78): tenant_connector_event_select */ /* re-pinned on purpose by SP2 (step S3; was 77): session_tenant_read_by_auth_hook */ /* earlier: re-pinned on purpose by comanda-uscite (step 3; was 76): uscita_call_select */, 'the row-level security policies: main''s 71, invoice_vat_summary_select, tenant_vat_rate_select and tenant_close_code_select, and opening stock''s stock_opening_select and opening_draft_line_select'); -- re-pinned on purpose by SP1 (step 3: 72 to 73; step 5: 73 to 74); re-pinned on purpose by opening stock (step 5: 74 to 76)
select is((select string_agg(p.policyname::text || ':' || p.cmd::text, ',' order by p.policyname) from pg_policies p where p.schemaname = 'storage' and p.tablename = 'objects' and p.policyname like 'invoices\_%'),
          'invoices_object_insert:INSERT,invoices_object_select:SELECT', 'the Storage policies of the invoices bucket are the same two names (the insert one re-created, no update, no delete)');
select is((select string_agg(jobname, ',' order by jobname collate "C") from cron.job), 'alert-rules,auth-purge,extract-invoices,kpi-rollup,ledger-invariants,mfa-failure-retention,reservation-mail,reservation-retention,web-push' /* re-pinned on purpose by web push */,
          'the cron jobs are main''s (eight, no new job)');
-- re-pinned on purpose by opening stock (step 3; was 92): stock_movement_type gains `opening` (20261206210000). Not in plan section 3.11; found by the full run.
select is((select count(*)::int from pg_enum e join pg_type et on et.oid = e.enumtypid where et.typnamespace in ('public'::regnamespace, 'app'::regnamespace)), 100 /* re-pinned on purpose by invoice fixed costs (December 2026); was 94: fixed_cost_category's six values */ /* re-pinned on purpose by the manual ingredient price (was 93): cost_basis.manual */, 'the enum values are main''s plus stock_movement_type.opening (93) and cost_basis.manual');

select * from finish();
rollback;
