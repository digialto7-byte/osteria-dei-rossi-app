-- Demo data step 4 (migration 20261105100300_demo_purge.sql; ADR-018 revision 1): purge_demo_data resets the operational data of a
-- tenant that begin_demo_data marked. Fixture: the target D (a real tenant with its own founder-owner, an old real staff user,
-- an old device and an old audit row, all from BEFORE the marker) which then gets the demo owner and admin and two rows in EVERY
-- table of app.demo_purge_tables() (plus two app.alert_refusal rows), and two unmarked tenants R1 and R2 with the same rows.
-- The reset deletes D's operational rows and the demo users and nothing else: D keeps its row, its founder, its old real staff,
-- device and audit row; R1 and R2 keep every table's rows, byte for byte (md5 of the rows), and stay append-only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(96);

create function pg_temp.err(stmt text) returns text language plpgsql as $$
declare
  state text;
  msg text;
begin
  execute stmt;
  return 'ok';
exception when others then
  get stacked diagnostics state = returned_sqlstate, msg = message_text;
  return state || ':' || msg;
end
$$;

create function pg_temp.act_as(p_auth uuid, p_tenant uuid, p_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_auth, 'role', 'authenticated',
    'tenant_id', p_tenant, 'app_role', p_role, 'aal', case when p_role = 'admin' then 'aal2' else 'aal1' end)::text, true)
$$;

-- A digest of every row of the tenant in every table of the list, plus its alert_refusal rows.
create function pg_temp.snap(p_tenant uuid) returns text language plpgsql as $$
declare
  t text;
  r text;
  out text := '';
begin
  foreach t in array app.demo_purge_tables() loop
    execute format('select coalesce(md5(string_agg(x::text, %L order by x::text)), %L) from public.%I x where x.%I = $1',
                   ',', '-', t, case when t = 'tenant' then 'id' else 'tenant_id' end) into r using p_tenant;
    out := out || t || '=' || r || ';';
  end loop;
  select coalesce(md5(string_agg(x::text, ',' order by x::text)), '-') into r from app.alert_refusal x where x.tenant_id = p_tenant;
  return md5(out || 'alert_refusal=' || r);
end
$$;
-- The fewest rows any listed table holds for the tenant (sale_settings and reservation_settings are one row per tenant by design (primary key tenant_id),
-- and is checked on its own; the tenant table holds the one tenant row), and the total.
create function pg_temp.minmax(p_tenant uuid) returns text language sql as $$
  select min(value::int) filter (where key not in ('sale_settings', 'reservation_settings', 'tenant')) || '/' || sum(value::int) from jsonb_each_text(app.demo_tenant_counts(p_tenant))
$$;

create function pg_temp.id(p_tag text, p_k text) returns uuid language sql as $$
  select md5(p_tag || ':' || p_k)::uuid
$$;

create function pg_temp.mkall(p_tenant uuid, p_tag text, v_owner uuid) returns void language plpgsql as $$
declare
  i int;
  k text;
  v_hex text;
begin
  for i in 1..2 loop
    k := i::text;
    -- staff, devices, sessions, attempts, codes
    insert into auth.users (id, email) values (pg_temp.id(p_tag, 'au' || k), 'staff-' || p_tag || k || '@staff.invalid');
    insert into public.app_user (id, tenant_id, auth_id, role, display_name, login_method, created_by)
      values (pg_temp.id(p_tag, 'usr' || k), p_tenant, pg_temp.id(p_tag, 'au' || k), case i when 1 then 'chef' else 'waiter' end::public.app_role,
              'Personale ' || k || ' (demo)', 'pin', v_owner);
    insert into public.device_enrolment (id, tenant_id, label, code_hash, expires_at, created_by)
      values (pg_temp.id(p_tag, 'enr' || k), p_tenant, 'Codice ' || k || ' (demo)', repeat(md5(p_tag || 'enr' || k), 2), '1998-10-24T10:00:00Z', v_owner);
    insert into public.venue_device (id, tenant_id, label, token_hash, enrolment_id, created_by)
      values (pg_temp.id(p_tag, 'dev' || k), p_tenant, 'Dispositivo ' || k || ' (demo)', repeat(md5(p_tag || 'dev' || k), 2), pg_temp.id(p_tag, 'enr' || k), v_owner);
    update public.device_enrolment set used_at = '1998-10-24T09:00:00Z', device_id = pg_temp.id(p_tag, 'dev' || k) where id = pg_temp.id(p_tag, 'enr' || k);
    insert into public.staff_session (id, tenant_id, app_user_id, device_id, auth_session_id, started_at, ends_at)
      values (pg_temp.id(p_tag, 'ses' || k), p_tenant, pg_temp.id(p_tag, 'usr' || k), pg_temp.id(p_tag, 'dev' || k), pg_temp.id(p_tag, 'as' || k), now(), now() + interval '1 day');
    insert into public.auth_attempt (id, tenant_id, device_id, app_user_id, outcome, started_at, finished_at)
      values (pg_temp.id(p_tag, 'att' || k), p_tenant, pg_temp.id(p_tag, 'dev' || k), pg_temp.id(p_tag, 'usr' || k), 'success', now(), now() + interval '1 second');

    -- master data
    insert into public.location (id, tenant_id, name) values (pg_temp.id(p_tag, 'loc' || k), p_tenant, 'Luogo ' || k || ' (demo)');
    insert into public.ingredient (id, tenant_id, name, base_unit) values (pg_temp.id(p_tag, 'ing' || k), p_tenant, 'Ingrediente ' || k || ' (demo)', 'kg');
    insert into public.supplier (id, tenant_id, name, vat_number)
      values (pg_temp.id(p_tag, 'sup' || k), p_tenant, 'Fornitore ' || k || ' (demo)', case i when 1 then 'IT12345678903' else 'IT00000000000' end);
    insert into public.supplier_item (id, tenant_id, supplier_id, ingredient_id, supplier_code, pack_qty, pack_unit)
      values (pg_temp.id(p_tag, 'item' || k), p_tenant, pg_temp.id(p_tag, 'sup' || k), pg_temp.id(p_tag, 'ing' || k), 'COD-' || k, 1, 'kg');
    insert into public.cost_centre (id, tenant_id, name) values (pg_temp.id(p_tag, 'cc' || k), p_tenant, 'Centro ' || k || ' (demo)');

    -- invoices, payables, prices, stock
    insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, original_filename, created_by)
      values (pg_temp.id(p_tag, 'inv' || k), p_tenant, p_tenant || '/2026/' || pg_temp.id(p_tag, 'inv' || k) || '.pdf', 'application/pdf', 2048, 'fattura.pdf', v_owner);
    insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price, line_amount, field_confidence, extracted)
      values (pg_temp.id(p_tag, 'line' || k), p_tenant, pg_temp.id(p_tag, 'inv' || k), 1, 'Riga ' || k || ' (demo)', 2, 5, 10, '{}', '{}');
    -- P2-7 S3: the per-rate VAT summary row of an XML invoice (one per invoice, so two per tenant like every other listed table)
    insert into public.invoice_vat_summary (id, tenant_id, invoice_id, position, vat_rate, taxable, tax)
      values (pg_temp.id(p_tag, 'vs' || k), p_tenant, pg_temp.id(p_tag, 'inv' || k), 1, 22, 10, 2.20);
    insert into public.payable (id, tenant_id, invoice_id, supplier_id, gross_amount, credited_amount, amount, due_date, due_date_source, created_by)
      values (pg_temp.id(p_tag, 'pay' || k), p_tenant, pg_temp.id(p_tag, 'inv' || k), pg_temp.id(p_tag, 'sup' || k), 10, 0, 10, '1998-11-20', 'invoice', v_owner);
    insert into public.price_history (id, tenant_id, ingredient_id, supplier_id, supplier_item_id, invoice_line_id, unit_price, base_unit, effective_on, created_by)
      values (pg_temp.id(p_tag, 'ph' || k), p_tenant, pg_temp.id(p_tag, 'ing' || k), pg_temp.id(p_tag, 'sup' || k), pg_temp.id(p_tag, 'item' || k), pg_temp.id(p_tag, 'line' || k), 5, 'kg', '1998-10-01', v_owner);
    insert into public.raw_lot (id, tenant_id, ingredient_id, location_id, supplier_id, invoice_line_id, received_on, qty_received, base_unit, source_qty, source_unit, base_factor, created_by)
      values (pg_temp.id(p_tag, 'lot' || k), p_tenant, pg_temp.id(p_tag, 'ing' || k), pg_temp.id(p_tag, 'loc' || k), pg_temp.id(p_tag, 'sup' || k), pg_temp.id(p_tag, 'line' || k), '1998-10-01', 2, 'kg', 2, 'kg', 1, v_owner);
    insert into public.stock_movement (id, tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, ref_type, ref_id, effective_on, created_by)
      values (pg_temp.id(p_tag, 'mov' || k), p_tenant, pg_temp.id(p_tag, 'ing' || k), pg_temp.id(p_tag, 'lot' || k), pg_temp.id(p_tag, 'loc' || k), 'receipt', 2, 5, 'invoice_line', pg_temp.id(p_tag, 'line' || k), '1998-10-01', v_owner);
    insert into public.stock_movement (id, tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, ref_type, ref_id, effective_on, created_by)
      values (pg_temp.id(p_tag, 'use' || k), p_tenant, pg_temp.id(p_tag, 'ing' || k), pg_temp.id(p_tag, 'lot' || k), pg_temp.id(p_tag, 'loc' || k), 'consumption', -1, 5, 'batch', pg_temp.id(p_tag, 'bat' || k), '1998-10-02', v_owner);
    -- opening stock (step 5 of docs/plans/2026-11-18-opening-stock.md): one operation and one draft line per location, so both tables have two rows per tenant
    insert into public.stock_opening (id, tenant_id, location_id, effective_on, request_id, line_count, created_by)
      values (pg_temp.id(p_tag, 'opn' || k), p_tenant, pg_temp.id(p_tag, 'loc' || k), '1998-09-30', pg_temp.id(p_tag, 'oreq' || k), 1, v_owner);
    insert into public.opening_draft_line (id, tenant_id, location_id, ingredient_id, qty, unit_cost, created_by, updated_by)
      values (pg_temp.id(p_tag, 'odl' || k), p_tenant, pg_temp.id(p_tag, 'loc' || k), pg_temp.id(p_tag, 'ing' || k), 1, 0.8, v_owner, v_owner);

    -- counts
    insert into public.count_session (id, tenant_id, location_id, type, started_by) values (pg_temp.id(p_tag, 'cs' || k), p_tenant, pg_temp.id(p_tag, 'loc' || k), 'daily', v_owner);
    insert into public.count_line (id, tenant_id, session_id, ingredient_id, position, created_by)
      values (pg_temp.id(p_tag, 'cl' || k), p_tenant, pg_temp.id(p_tag, 'cs' || k), pg_temp.id(p_tag, 'ing' || k), 1, v_owner);

    -- recipes: a batch recipe and a plate that uses it, per i
    insert into public.recipe_key (id, tenant_id, type, current_version, name_norm, created_by)
      values (pg_temp.id(p_tag, 'rkb' || k), p_tenant, 'batch', 1, 'ragu ' || k, v_owner),
             (pg_temp.id(p_tag, 'rkp' || k), p_tenant, 'plate', 1, 'tagliatelle ' || k, v_owner);
    insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, output_qty, output_unit, portions_per_batch, shelf_life_hours, created_by)
      values (pg_temp.id(p_tag, 'rb' || k), p_tenant, pg_temp.id(p_tag, 'rkb' || k), 1, '1998-10-01', 'Ragù ' || k || ' (demo)', 8, 'kg', 40, 72, v_owner);
    insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, created_by)
      values (pg_temp.id(p_tag, 'rp' || k), p_tenant, pg_temp.id(p_tag, 'rkp' || k), 1, '1998-10-01', 'Tagliatelle ' || k || ' (demo)', v_owner);
    insert into public.recipe_line (id, tenant_id, recipe_id, position, ingredient_id, qty, unit, created_by)
      values (pg_temp.id(p_tag, 'rlb' || k), p_tenant, pg_temp.id(p_tag, 'rb' || k), 1, pg_temp.id(p_tag, 'ing' || k), 1, 'kg', v_owner);
    insert into public.recipe_line (id, tenant_id, recipe_id, position, sub_recipe_key, qty, unit, created_by)
      values (pg_temp.id(p_tag, 'rlp' || k), p_tenant, pg_temp.id(p_tag, 'rp' || k), 1, pg_temp.id(p_tag, 'rkb' || k), 1, 'porz', v_owner);
    insert into public.recipe_price (recipe_id, tenant_id, sale_price, target_gp_pct, created_by)
      values (pg_temp.id(p_tag, 'rp' || k), p_tenant, 14, 70, v_owner);

    -- M17: menu items (one per plate key), their prices, two tables, a closed session per table; settings once per tenant
    insert into public.menu_item (id, tenant_id, name, category, course_default, recipe_key, created_by, updated_by)
      values (pg_temp.id(p_tag, 'mi' || k), p_tenant, 'Piatto ' || k || ' (demo)', 'Primi', 'primi', pg_temp.id(p_tag, 'rkp' || k), v_owner, v_owner);
    insert into public.menu_item_price (id, tenant_id, menu_item_id, price, vat_rate, created_by)
      values (pg_temp.id(p_tag, 'mip' || k), p_tenant, pg_temp.id(p_tag, 'mi' || k), 14, 10, v_owner);
    -- M23: a push of that item (it references the item and the user, so it goes before both; its delete guard is app.append_only, which
    -- honours the reset).
    insert into public.menu_push (id, tenant_id, menu_item_id, action, push_until, push_price, batch_keys, created_by)
      values (pg_temp.id(p_tag, 'mp' || k), p_tenant, pg_temp.id(p_tag, 'mi' || k), 'start', '1998-10-25T00:00:00Z', 12 + i, array[pg_temp.id(p_tag, 'rkb' || k)], v_owner);
    insert into public.dining_table (id, tenant_id, name, created_by, updated_by)
      values (pg_temp.id(p_tag, 'dt' || k), p_tenant, 'Tavolo ' || k || ' (demo)', v_owner, v_owner);
    insert into public.table_session (id, tenant_id, dining_table_id, table_name, covers, business_date, coperto_amount, coperto_vat_rate,
                                      opened_by, closed_at, closed_by, created_by, updated_by)
      values (pg_temp.id(p_tag, 'ts' || k), p_tenant, pg_temp.id(p_tag, 'dt' || k), 'Tavolo ' || k || ' (demo)', 2, '1998-10-24', 2, 10,
              v_owner, '1998-10-24T20:00:00Z', v_owner, v_owner, v_owner);
    -- M18: an order line on the session, priced and frozen at entry. It references the session, the menu item and the users, so
    -- it must go before all of them; its delete guard is app.append_only, which honours the reset.
    insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, unit_price, vat_rate, price_source,
                                   client_updated_at, created_by, updated_by)
      values (pg_temp.id(p_tag, 'ol' || k), p_tenant, pg_temp.id(p_tag, 'ts' || k), pg_temp.id(p_tag, 'mi' || k), 'primi', 1.5, 14, 10, 'menu',
              now(), v_owner, v_owner);
    -- M19: the frozen cost of that line (it references the line, the plate version and the user, so it goes before them; its
    -- delete guard is app.append_only too). The line is a fixture draft: the cost row is a bare row, as the shape check allows.
    insert into public.order_line_cost (order_line_id, tenant_id, recipe_id, total_cost, unit_cost_at_sale, incomplete, cost_at, created_by)
      values (pg_temp.id(p_tag, 'ol' || k), p_tenant, pg_temp.id(p_tag, 'rp' || k), 2.98, 1.9867, false, now(), v_owner);
    -- M20: the record of an offline operation (it references the user only, so it goes before the users; its delete guard is
    -- app.append_only, which honours the reset).
    insert into public.applied_op (tenant_id, op_id, user_id, kind, seq, client_ts, received_at, outcome, payload_hash, result, created_by)
      values (p_tenant, pg_temp.id(p_tag, 'op' || k), v_owner, 'add_line', i, now(), now(), 'applied', repeat('a', 64), '{}', v_owner);
    -- M21: a register entry of the end-of-day (it references the user only, so it goes before the users; its delete guard is
    -- app.append_only, which honours the reset).
    insert into public.day_close (tenant_id, business_date, register_total, created_by)
      values (p_tenant, '1998-10-24', 100 + i, v_owner);
    -- M22: a frozen daily KPI row (tenant only; its delete guard is app.append_only, which honours the reset) and a weekly dashboard-open
    -- count (it references the user, so it goes before the users; no guard, a counter).
    insert into public.daily_kpi (tenant_id, business_date, tables, covers, revenue_gross, items_net, coperto_net, plates, costed_net, food_cost, uncosted_net,
                                  unmapped_plates, incomplete_plates, covers_by_hour)
      values (p_tenant, date '1998-10-23' + i, 1, 2, 30.00, 27.2727, 0, 2, 27.2727, 8.40, 0, 0, 0, array_fill(0, array[24]));
    insert into public.dashboard_open (tenant_id, app_user_id, iso_week, opens)
      values (p_tenant, v_owner, case i when 1 then date '1998-10-19' else date '1998-10-26' end, i);
    -- M19b: two kitchen events (a line event on the fixture line and a ticket event on the session; they reference the line, the session and
    -- the user, so they go before all of them; their delete guard is app.append_only, which honours the reset).
    insert into public.kitchen_event (tenant_id, subject, action, cause, order_line_id, created_by)
      values (p_tenant, 'line', 'done', 'tap', pg_temp.id(p_tag, 'ol' || k), v_owner);
    insert into public.kitchen_event (tenant_id, subject, action, cause, table_session_id, fired_at, course, segue, created_by)
      values (p_tenant, 'ticket', 'closed', 'auto', pg_temp.id(p_tag, 'ts' || k), '1998-10-24T19:00:00Z', 'primi', false, v_owner);
    -- Comanda per uscita (step 3, on purpose): a call row of the fixture session (it references the session and the user, so it goes
    -- before both; its delete guard is app.append_only, which honours the reset). uscita 1 + i keeps the two rows apart.
    insert into public.uscita_call (tenant_id, table_session_id, uscita, called_at, called_by, cause)
      values (p_tenant, pg_temp.id(p_tag, 'ts' || k), 1 + i, '1998-10-24T19:30:00Z', v_owner, 'call');
    -- MCP connector PR 1 (on purpose; review finding 1): a switch event and a consent grant of the demo owner (they point at the users only, so the list
    -- deletes them before app_user); the second grant is revoked, so revoked_by is covered too. Their delete guards are app.append_only, which honours the reset.
    insert into public.tenant_connector_event (tenant_id, enabled, created_by, created_at) values (p_tenant, i = 1, v_owner, '1998-10-20T10:00:00Z');
    insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, granted_at, expires_at)
      select pg_temp.id(p_tag, 'cgr' || k), p_tenant, u.auth_id, v_owner, 'client-demo', 'Claude', '1998-10-20T10:00:00Z', '1998-11-19T10:00:00Z'
        from public.app_user u where u.id = v_owner;
    -- MCP connector PR 2 (on purpose): a logged call of the grant; the reset clears it by the cascade from connector_grant (its guard honours the reset).
    insert into app.connector_call (tenant_id, auth_id, grant_id, tool, outcome, created_at)
      select p_tenant, g.auth_id, g.id, 'oggi_riepilogo', 'ok', '1998-10-20T11:00:00Z' from public.connector_grant g where g.id = pg_temp.id(p_tag, 'cgr' || k);
    if i = 2 then
      update public.connector_grant set revoked_at = '1998-10-21T10:00:00Z', revoked_by = v_owner where id = pg_temp.id(p_tag, 'cgr' || k);
    end if;
    -- M25c: a saved service schedule (it references the users only) and an override of the fixture session (it references the session and the users, so it goes
    -- before both); their delete guard is app.append_only, which honours the reset.
    insert into public.service_schedule (tenant_id, periods, created_by)
      values (p_tenant, app.default_service_periods(), v_owner);
    insert into public.service_override (tenant_id, table_session_id, service_key, created_by)
      values (p_tenant, pg_temp.id(p_tag, 'ts' || k), case i when 1 then 'cena' end, v_owner);
    -- Reservations (A1 of the reservations feature): a booking with its contact, event, outbox row and assignment on the fixture table, a group with that
    -- table as its member, and the table's bookable flag. They point at the users, the table, the group and the booking, so the list deletes them before those;
    -- their delete guards are app.append_only (app.reservation_contact_guard for the contact), which honour the reset. The settings are one row per tenant.
    insert into public.reservation (id, tenant_id, business_date, service_key, starts_at, ends_at, party, privacy_notice_version, privacy_ack_at)
      values (pg_temp.id(p_tag, 'rv' || k), p_tenant, '1998-10-24', 'cena', '1998-10-24T19:00:00Z', '1998-10-24T21:00:00Z', 2, 'v1', '1998-10-20T10:00:00Z');
    insert into public.reservation_contact (tenant_id, reservation_id, name, phone, email, locale)
      values (p_tenant, pg_temp.id(p_tag, 'rv' || k), 'Cliente ' || k || ' Demo', '39000000000' || k, 'cliente' || k || '@example.com', 'it');
    insert into public.reservation_event (tenant_id, reservation_id, kind, data) values (p_tenant, pg_temp.id(p_tag, 'rv' || k), 'requested', '{}');
    insert into public.reservation_email (tenant_id, reservation_id, kind) values (p_tenant, pg_temp.id(p_tag, 'rv' || k), 'received');
    -- Web push (ADR-051, on purpose): a browser of the demo owner (not in the list: a device setting; the foreign key to the user cascades), an outbox row and its
    -- delivery (in the list, before the reservations; they point at the tenant and the subscription only).
    insert into public.push_subscription (tenant_id, id, app_user_id, endpoint, p256dh, auth)
      values (p_tenant, pg_temp.id(p_tag, 'ps' || k), v_owner, 'https://fcm.googleapis.com/fcm/send/demo-' || lower(p_tag) || '-' || k, 'B' || repeat('A', 86), repeat('A', 22));
    insert into public.push_outbox (tenant_id, id, kind, business_date, created_at)
      values (p_tenant, pg_temp.id(p_tag, 'po' || k), 'reservation.request', '1998-10-24', '1998-10-20T10:00:00Z');
    insert into public.push_delivery (tenant_id, id, outbox_id, subscription_id, next_attempt_at)
      values (p_tenant, pg_temp.id(p_tag, 'pd' || k), pg_temp.id(p_tag, 'po' || k), pg_temp.id(p_tag, 'ps' || k), '1998-10-20T10:00:00Z');
    insert into public.table_group (tenant_id, id, name, seats, created_by) values (p_tenant, pg_temp.id(p_tag, 'tg' || k), 'Gruppo ' || k || ' (demo)', 4, v_owner);
    insert into public.table_group_member (tenant_id, table_group_id, dining_table_id) values (p_tenant, pg_temp.id(p_tag, 'tg' || k), pg_temp.id(p_tag, 'dt' || k));
    insert into public.reservation_table (tenant_id, reservation_id, dining_table_id, table_group_id, assigned_at, assigned_by)
      values (p_tenant, pg_temp.id(p_tag, 'rv' || k), pg_temp.id(p_tag, 'dt' || k), pg_temp.id(p_tag, 'tg' || k), '1998-10-20T10:00:00Z', v_owner);
    insert into public.dining_table_booking (tenant_id, dining_table_id, bookable, seats) values (p_tenant, pg_temp.id(p_tag, 'dt' || k), true, 4);
    if i = 1 then
      insert into public.reservation_settings (tenant_id, public_slug, created_by, updated_by)
        values (p_tenant, 'osteria-demo-' || lower(p_tag), v_owner, v_owner);
    end if;
    if i = 1 then
      insert into public.sale_settings (id, tenant_id, coperto_amount, coperto_vat_rate, created_by, updated_by)
        values (pg_temp.id(p_tag, 'ss'), p_tenant, 2, 10, v_owner, v_owner);
    end if;

    -- batches
    insert into public.batch (id, tenant_id, recipe_key, recipe_id, recipe_version, lot_code, lot_date, lot_recipe_code, lot_seq, produced_at, produced_by,
                              output_qty, output_unit, portions_computed, portions_initial, shelf_life_hours, use_by, location_id, created_by)
      values (pg_temp.id(p_tag, 'bat' || k), p_tenant, pg_temp.id(p_tag, 'rkb' || k), pg_temp.id(p_tag, 'rb' || k), 1, '981024-RAG-' || k, '1998-10-24', 'RAG', i,
              '1998-10-24T09:00:00Z', v_owner, 8, 'kg', 40, 40, 72, '1998-10-24T09:00:00Z'::timestamptz + interval '72 hours', pg_temp.id(p_tag, 'loc' || k), v_owner);
    insert into public.batch_movement (id, tenant_id, batch_id, type, portions, ref_type, ref_id, effective_on, created_by)
      values (pg_temp.id(p_tag, 'bm' || k), p_tenant, pg_temp.id(p_tag, 'bat' || k), 'produce', 40, 'batch', pg_temp.id(p_tag, 'bat' || k), '1998-10-24', v_owner);
    insert into public.batch_cost (batch_id, tenant_id, total_cost, unit_cost_frozen, incomplete, missing_ingredient_ids, cost_at, created_by)
      values (pg_temp.id(p_tag, 'bat' || k), p_tenant, 20, 0.5, false, '{}', '1998-10-24T09:00:00Z', v_owner);
    insert into public.batch_input (id, tenant_id, batch_id, ingredient_id, location_id, raw_lot_id, qty, stock_movement_id, created_by)
      values (pg_temp.id(p_tag, 'bi' || k), p_tenant, pg_temp.id(p_tag, 'bat' || k), pg_temp.id(p_tag, 'ing' || k), pg_temp.id(p_tag, 'loc' || k), pg_temp.id(p_tag, 'lot' || k), 1, pg_temp.id(p_tag, 'use' || k), v_owner);
    insert into public.staff_meal_rule (id, tenant_id, recipe_key, default_count, created_by, updated_by)
      values (pg_temp.id(p_tag, 'smr' || k), p_tenant, pg_temp.id(p_tag, 'rkb' || k), 4, v_owner, v_owner);
    insert into public.staff_meal_confirmation (id, tenant_id, rule_id, business_date, count, created_by)
      values (pg_temp.id(p_tag, 'smc' || k), p_tenant, pg_temp.id(p_tag, 'smr' || k), '1998-10-24', 4, v_owner);

    -- costs, duplicates, alerts, audit, refusals
    insert into public.fixed_cost_period (id, tenant_id, month, rent, labour, utilities, created_by)
      values (pg_temp.id(p_tag, 'fc' || k), p_tenant, case i when 1 then date '1998-09-01' else date '1998-10-01' end, 100, 200, 50, v_owner);
    -- invoice fixed costs (December 2026, on purpose): a link of the invoice; the reset clears it before the invoice
    insert into public.invoice_fixed_cost_link (id, tenant_id, invoice_id, category, created_by)
      values (pg_temp.id(p_tag, 'ifc' || k), p_tenant, pg_temp.id(p_tag, 'inv' || k), 'utilities', v_owner);
    insert into public.ingredient_cost_basis (id, tenant_id, ingredient_id, basis, valid_from, created_by)
      values (pg_temp.id(p_tag, 'icb' || k), p_tenant, pg_temp.id(p_tag, 'ing' || k), 'moving_average', '1998-10-01', v_owner);
    insert into public.alert (id, tenant_id, kind, entity_type, entity_id, business_date, severity, audience_roles, cost_bearing, payload)
      values (pg_temp.id(p_tag, 'alr' || k), p_tenant, 'test_alert', 'ingredient', pg_temp.id(p_tag, 'ing' || k), '1998-10-24', 'info', '{owner}', false, '{}');
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, created_by)
      values (p_tenant, 'invoice', pg_temp.id(p_tag, 'inv' || k), 'invoice.approved', v_owner);
    insert into app.alert_refusal (tenant_id, kind, caller, code, sqlstate) values (p_tenant, 'test_alert', 'alert_rules', 'unknown_alert_kind', 'P0001');
  end loop;
  -- A third invoice, so there are two distinct duplicate pairs.
  insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, original_filename, created_by)
    values (pg_temp.id(p_tag, 'inv3'), p_tenant, p_tenant || '/2026/' || pg_temp.id(p_tag, 'inv3') || '.pdf', 'application/pdf', 2048, 'fattura.pdf', v_owner);
  insert into public.invoice_duplicate_decision (id, tenant_id, invoice_id, other_id, decided_by)
    values (pg_temp.id(p_tag, 'idd1'), p_tenant, pg_temp.id(p_tag, 'inv1'), pg_temp.id(p_tag, 'inv2'), v_owner),
           (pg_temp.id(p_tag, 'idd2'), p_tenant, pg_temp.id(p_tag, 'inv1'), pg_temp.id(p_tag, 'inv3'), v_owner);
end
$$;

insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-0000000000a1', 'owner-r1@example.test'),
  ('a0000000-0000-4000-8000-0000000000a2', 'owner-r2@example.test'),
  ('f0000000-0000-4000-8000-0000000000f1', 'owner-d@example.test'),
  ('f0000000-0000-4000-8000-0000000000f2', 'staff-real@staff.invalid'),
  ('f0000000-0000-4000-8000-0000000000f3', 'staff-real-later@staff.invalid'),
  ('d0000000-0000-4000-8000-0000000000d1', 'owner.demo@example.test'),
  ('d0000000-0000-4000-8000-0000000000d2', 'admin.demo@example.test'),
  ('d0000000-0000-4000-8000-0000000000d3', 'owner.demo2@example.test'),
  ('d0000000-0000-4000-8000-0000000000d4', 'admin.demo2@example.test'),
  ('d0000000-0000-4000-8000-0000000000d5', 'owner.demo3@example.test'),
  ('d0000000-0000-4000-8000-0000000000d6', 'admin.demo3@example.test');
select public.create_tenant_with_owner('Locale Uno (demo)', 'IT00000000001', 'a0000000-0000-4000-8000-0000000000a1', 'Titolare Uno (demo)');
select public.create_tenant_with_owner('Locale Due (demo)', 'IT00000000002', 'a0000000-0000-4000-8000-0000000000a2', 'Titolare Due (demo)');
select public.create_tenant_with_owner('Locale Target (demo)', 'IT00000000099', 'f0000000-0000-4000-8000-0000000000f1', 'Titolare Target (demo)');

create temp table ctx as
  select (select id from public.tenant where vat_number = 'IT00000000099') as d,
         (select id from public.tenant where vat_number = 'IT00000000001') as r1,
         (select id from public.tenant where vat_number = 'IT00000000002') as r2,
         (select u.id from public.app_user u where u.auth_id = 'f0000000-0000-4000-8000-0000000000f1') as founder;
create temp table res (label text, j jsonb);
create temp table snaps (label text, snap text);
grant all on ctx, res, snaps to public;

-- D before the marker: the founder from long ago, a real staff user, a device, a used code, a session and an audit row of the
-- venue itself. None of it is operational data, so begin_demo_data accepts the tenant.
update public.tenant set settings = settings || '{"kept": "yes"}'::jsonb where id = (select d from ctx);
update public.app_user set created_at = '1998-01-01T09:00:00Z' where id = (select founder from ctx);
insert into public.app_user (id, tenant_id, auth_id, role, display_name, login_method, created_by, created_at)
  select pg_temp.id('REAL', 'usr'), d, 'f0000000-0000-4000-8000-0000000000f2', 'waiter', 'Cameriere reale (demo)', 'pin', founder, '1998-01-02T09:00:00Z' from ctx;
insert into public.device_enrolment (id, tenant_id, label, code_hash, expires_at, created_by, created_at)
  select pg_temp.id('REAL', 'enr'), d, 'Codice reale (demo)', repeat(md5('REALenr'), 2), '1998-01-02T10:00:00Z', founder, '1998-01-02T09:00:00Z' from ctx;
insert into public.venue_device (id, tenant_id, label, token_hash, enrolment_id, created_by, created_at)
  select pg_temp.id('REAL', 'dev'), d, 'Telefono reale (demo)', repeat(md5('REALdev'), 2), pg_temp.id('REAL', 'enr'), founder, '1998-01-02T09:00:00Z' from ctx;
update public.device_enrolment set used_at = '1998-01-02T09:30:00Z', device_id = pg_temp.id('REAL', 'dev') where id = pg_temp.id('REAL', 'enr');
insert into public.staff_session (id, tenant_id, app_user_id, device_id, auth_session_id, started_at, ends_at)
  select pg_temp.id('REAL', 'ses'), d, pg_temp.id('REAL', 'usr'), pg_temp.id('REAL', 'dev'), pg_temp.id('REAL', 'as'), '1998-01-03T09:00:00Z', '1998-01-04T00:00:00Z' from ctx;
insert into public.audit_event (tenant_id, entity_type, entity_id, action, created_by, created_at)
  select d, 'tenant', d, 'tenant.settings_changed', founder, '1998-01-05T09:00:00Z' from ctx;
create temp table real_before as
  select md5(string_agg(x::text, ',' order by x::text)) as users from public.app_user x where x.tenant_id = (select d from ctx);
create temp table settings_before as select settings from public.tenant where id = (select d from ctx);
grant select on real_before, settings_before to public;

select public.begin_demo_data((select d from ctx), 'd0000000-0000-4000-8000-0000000000d1', 'Titolare (demo)', 'd0000000-0000-4000-8000-0000000000d2', 'Supporto DigiAlto (demo)');
create temp table demo_owner as select u.id from public.app_user u where u.auth_id = 'd0000000-0000-4000-8000-0000000000d1';
grant select on demo_owner to public;
-- The demo changes the tenant's settings (the cost rules do), and the reset must put them back.
update public.tenant set settings = settings || '{"demo_cost_rule": 7}'::jsonb where id = (select d from ctx);
-- SP1: the demo owner edits the sale VAT list (as set_tenant_settings will, from step 7), so a kept configuration row names a demo user.
update public.tenant_vat_rate set is_active = false, updated_by = (select id from demo_owner), updated_at = '1998-02-02T09:00:00Z'
 where tenant_id = (select d from ctx) and rate = 4;
-- SP1 step 5: the same for a receipt code (the demo owner switches fattura off), so a kept close-code row names a demo user too.
update public.tenant_close_code set is_active = false, updated_by = (select id from demo_owner), updated_at = '1998-02-02T09:00:00Z'
 where tenant_id = (select d from ctx) and kind = 'receipt' and code = 'fattura';

select pg_temp.mkall(d, 'D', (select id from demo_owner)) from ctx;
-- A real user the REAL owner adds AFTER the marker, with a login session on the real (old) device: not a demo user, so it and its
-- session must survive the reset byte for byte (demo users are the ones begin_demo_data made and those they created, never "newer
-- than the marker").
insert into public.app_user (id, tenant_id, auth_id, role, display_name, login_method, created_by)
  select pg_temp.id('LATER', 'usr'), d, 'f0000000-0000-4000-8000-0000000000f3', 'chef', 'Cuoco reale dopo (demo)', 'pin', founder from ctx;
insert into public.staff_session (id, tenant_id, app_user_id, device_id, auth_session_id, started_at, ends_at)
  select pg_temp.id('LATER', 'ses'), d, pg_temp.id('LATER', 'usr'), pg_temp.id('REAL', 'dev'), pg_temp.id('LATER', 'as'), now(), now() + interval '1 day' from ctx;
-- A code from BEFORE the marker (the founder's) that was redeemed for a device the demo made: the reset deletes the code with the
-- device, or the foreign key from the code to the device would fail it.
insert into public.device_enrolment (id, tenant_id, label, code_hash, expires_at, created_by, created_at)
  select pg_temp.id('OLDCODE', 'enr'), d, 'Codice vecchio (demo)', repeat(md5('OLDCODE'), 2), '1998-01-02T10:00:00Z', founder, '1998-01-02T09:00:00Z' from ctx;
insert into public.venue_device (id, tenant_id, label, token_hash, enrolment_id, created_by)
  select pg_temp.id('OLDCODE', 'dev'), d, 'Dispositivo del codice vecchio (demo)', repeat(md5('OLDCODEdev'), 2), pg_temp.id('OLDCODE', 'enr'), (select id from demo_owner) from ctx;
update public.device_enrolment set used_at = '1998-01-02T09:30:00Z', device_id = pg_temp.id('OLDCODE', 'dev') where id = pg_temp.id('OLDCODE', 'enr');
create temp table later_before as
  select (select md5(x::text) from public.app_user x where x.id = pg_temp.id('LATER', 'usr')) as usr,
         (select md5(x::text) from public.staff_session x where x.id = pg_temp.id('LATER', 'ses')) as ses,
         (select array_agg(i.file_path order by i.file_path) from public.invoice i where i.tenant_id = (select d from ctx)) as paths;
grant select on later_before to public;
select pg_temp.mkall(r1, 'R1', (select id from public.app_user where tenant_id = r1)) from ctx;
select pg_temp.mkall(r2, 'R2', (select id from public.app_user where tenant_id = r2)) from ctx;
insert into snaps select 'd', pg_temp.snap(d) from ctx;
insert into snaps select 'r1', pg_temp.snap(r1) from ctx;
insert into snaps select 'r2', pg_temp.snap(r2) from ctx;

-- The fixture ----------------------------------------------------------------------------------------------------------------------------
select is((select count(*)::int from jsonb_object_keys(app.demo_tenant_counts((select d from ctx)))), (select cardinality(app.demo_purge_tables()) + 1 from ctx limit 1), 'the counts cover every listed table and alert_refusal');
select ok((select split_part(pg_temp.minmax(d), '/', 1)::int >= 2 from ctx), 'D has at least two rows in every table of the list (and in alert_refusal)');
select is((select count(*)::int from public.sale_settings where tenant_id in (select d from ctx union select r1 from ctx union select r2 from ctx)), 3, 'each tenant has its one sale_settings row');
select ok((select split_part(pg_temp.minmax(r1), '/', 1)::int >= 2 and split_part(pg_temp.minmax(r2), '/', 1)::int >= 2 from ctx), 'so do R1 and R2');
select is((select count(*)::int from public.tenant where demo_data_since is not null), 1, 'only D is marked');

-- Grants ------------------------------------------------------------------------------------------------------------------------------------
select is((select array_agg(r.role order by r.role) from unnest(array['anon', 'authenticated', 'service_role']) r(role)
            where has_function_privilege(r.role, 'public.purge_demo_data(text)', 'execute')), array['authenticated'], 'purge_demo_data: authenticated only');
select is((select array_agg(r.role order by r.role) from unnest(array['anon', 'authenticated', 'service_role']) r(role)
            where has_function_privilege(r.role, 'public.purge_demo_data_by_id(uuid, text)', 'execute')), array['service_role'], 'purge_demo_data_by_id: service_role only');
select is((select array_agg(r.role order by r.role) from unnest(array['anon', 'authenticated', 'service_role']) r(role)
            where has_function_privilege(r.role, 'public.demo_purge_pending()', 'execute')), array['service_role'], 'demo_purge_pending: service_role only');
select is((select array_agg(r.role order by r.role) from unnest(array['anon', 'authenticated', 'service_role']) r(role)
            where has_function_privilege(r.role, 'public.demo_purge_cleanup_done(bigint, integer, integer)', 'execute')), array['service_role'], 'demo_purge_cleanup_done: service_role only');
select is((select count(*)::int from unnest(array['anon', 'authenticated', 'service_role']) r(role), unnest(array['app.purge_demo_data_core(uuid, text, uuid)', 'app.demo_purge_tables()', 'app.demo_tenant_counts(uuid)']) f(fn)
            where has_function_privilege(r.role, f.fn, 'execute')), 0, 'the core, the table list and the counts are closed to every API role');
select is((select count(*)::int from unnest(array['anon', 'authenticated', 'service_role']) r(role)
            where has_table_privilege(r.role, 'app.demo_purge_log', 'select, insert, update, delete, truncate')
               or has_any_column_privilege(r.role, 'app.demo_purge_log', 'select, insert, update')
               or has_table_privilege(r.role, 'app.demo_state', 'select, insert, update, delete, truncate')), 0, 'no API role has a privilege on app.demo_purge_log or app.demo_state');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'app.demo_purge_log'::regclass) and (select c.relrowsecurity from pg_class c where c.oid = 'app.demo_state'::regclass), 'and both have RLS on');

-- Refused callers: nothing is deleted ---------------------------------------------------------------------------------------------------------------
set local role authenticated;
select pg_temp.act_as('f0000000-0000-4000-8000-0000000000f1', (select d from ctx), 'owner');
select is(pg_temp.err($$ select public.purge_demo_data('locale target (demo)') $$), 'P0001:confirm_name_mismatch', 'owner of D, wrong name (lower case): confirm_name_mismatch');
select is(pg_temp.err($$ select public.purge_demo_data('Locale Target (demo) ') $$), 'P0001:confirm_name_mismatch', 'a name with a trailing space: mismatch');
select is(pg_temp.err($$ select public.purge_demo_data(null) $$), 'P0001:confirm_name_mismatch', 'a null name: mismatch');
select pg_temp.act_as('d0000000-0000-4000-8000-0000000000d2', (select d from ctx), 'admin');
select is(left(pg_temp.err($$ select public.purge_demo_data('Locale Target (demo)') $$), 6), '42501:', 'admin of D: refused');
select pg_temp.act_as(pg_temp.id('D', 'au1'), (select d from ctx), 'chef');
select is(left(pg_temp.err($$ select public.purge_demo_data('Locale Target (demo)') $$), 6), '42501:', 'chef of D: refused');
select pg_temp.act_as(pg_temp.id('D', 'au2'), (select d from ctx), 'waiter');
select is(left(pg_temp.err($$ select public.purge_demo_data('Locale Target (demo)') $$), 6), '42501:', 'waiter of D: refused');
select pg_temp.act_as('a0000000-0000-4000-8000-0000000000a1', (select r1 from ctx), 'owner');
select is(pg_temp.err($$ select public.purge_demo_data('Locale Uno (demo)') $$), '42501:not_demo_tenant', 'owner of an unmarked tenant, with its exact name: not_demo_tenant');
select pg_temp.act_as('a0000000-0000-4000-8000-0000000000a2', (select r2 from ctx), 'owner');
select is(pg_temp.err($$ select public.purge_demo_data('Locale Target (demo)') $$), '42501:not_demo_tenant', 'owner of the other unmarked tenant, with D''s name: not_demo_tenant');
-- An owner of D whose token names another tenant is not an owner of anything there.
select pg_temp.act_as('f0000000-0000-4000-8000-0000000000f1', (select r1 from ctx), 'owner');
select is(left(pg_temp.err($$ select public.purge_demo_data('Locale Target (demo)') $$), 6), '42501:', 'D''s owner with a token that names R1: refused');
select set_config('request.jwt.claims', '', true);
select is(left(pg_temp.err($$ select public.purge_demo_data('Locale Target (demo)') $$), 6), '42501:', 'no session: refused');
reset role;

set local role service_role;
select is(pg_temp.err(format('select public.purge_demo_data_by_id(%L, %L)', (select r1 from ctx), 'Locale Uno (demo)')), '42501:not_demo_tenant', 'by id, R1 (with its exact name): not_demo_tenant');
select is(pg_temp.err(format('select public.purge_demo_data_by_id(%L, %L)', (select r2 from ctx), 'Locale Target (demo)')), '42501:not_demo_tenant', 'by id, R2: not_demo_tenant');
select is(pg_temp.err(format('select public.purge_demo_data_by_id(%L, %L)', gen_random_uuid(), 'x')), '42501:not_demo_tenant', 'by id, an unknown tenant: not_demo_tenant');
select is(pg_temp.err(format('select public.purge_demo_data_by_id(%L, %L)', (select d from ctx), 'Locale Target')), 'P0001:confirm_name_mismatch', 'by id, D with a wrong name: confirm_name_mismatch');
select is(pg_temp.err(format('select public.purge_demo_data_by_id(%L, null)', (select d from ctx))), 'P0001:confirm_name_mismatch', 'by id, D with no name: confirm_name_mismatch');
reset role;

select is((select pg_temp.snap(d) = (select snap from snaps where label = 'd') from ctx), true, 'D is byte for byte what it was after all those refusals');
select is((select pg_temp.snap(r1) = (select snap from snaps where label = 'r1') and pg_temp.snap(r2) = (select snap from snaps where label = 'r2') from ctx), true, 'and so are R1 and R2');
select is((select count(*)::int from app.demo_purge_log), 0, 'no purge was logged');
select is(coalesce(current_setting('app.demo_purge', true), ''), '', 'and the setting is empty');

-- The owner of D resets D from the app ------------------------------------------------------------------------------------------------------
create temp table before_d as select app.demo_tenant_counts((select d from ctx)) as counts, (select d from ctx) as d;
grant all on before_d to public;
set local role authenticated;
select pg_temp.act_as('f0000000-0000-4000-8000-0000000000f1', (select d from ctx), 'owner');
select is(pg_temp.err($$ insert into res select 'app', public.purge_demo_data('Locale Target (demo)') $$), 'ok', 'the owner of D resets D with the exact name');
reset role;
-- SP1 (2026-11-18, ADR-018 note): tenant configuration is not operational data. The reset keeps D's sale VAT list (five rows, seeded with the tenant).
select is((select count(*)::int from public.tenant_vat_rate where tenant_id = (select d from ctx)), 5, 'SP1: the purge leaves the tenant''s five tenant_vat_rate rows (configuration, not operational data)');
select is((select string_agg(rate::text || ':' || is_active::text || ':' || coalesce(updated_by::text, '-'), ',' order by rate) from public.tenant_vat_rate
            where tenant_id = (select d from ctx) and (updated_by is not null or not is_active)), '4.00:false:-',
  'SP1: the rate the demo owner switched off stays off, and loses only its author (on delete set null), so the purge did not abort');
select is((select count(*)::int from public.tenant_vat_rate r where r.tenant_id = (select d from ctx) and r.updated_by is not null
            and not exists (select 1 from public.app_user u where u.tenant_id = r.tenant_id and u.id = r.updated_by)), 0, 'SP1: no kept rate names a deleted user');
-- SP1 step 5 (Q-b): tenant_close_code is configuration too. The reset keeps D's five rows, the code the demo owner switched off stays off and loses only its author.
select is((select count(*)::int from public.tenant_close_code where tenant_id = (select d from ctx)), 5, 'SP1: the purge leaves the tenant''s five tenant_close_code rows (configuration, not operational data)');
select is((select string_agg(kind || ':' || code || ':' || is_active::text || ':' || coalesce(updated_by::text, '-'), ',' order by kind, code) from public.tenant_close_code
            where tenant_id = (select d from ctx) and (updated_by is not null or not is_active)), 'receipt:fattura:false:-',
  'SP1: the receipt code the demo owner switched off stays off, and loses only its author (on delete set null), so the purge did not abort');
select is((select count(*)::int from public.tenant_close_code c where c.tenant_id = (select d from ctx) and c.updated_by is not null
            and not exists (select 1 from public.app_user u where u.tenant_id = c.tenant_id and u.id = c.updated_by)), 0, 'SP1: no kept close code names a deleted user');
select set_config('request.jwt.claims', '', true);

select is((select j ->> 'tenantId' from res where label = 'app'), (select d::text from ctx), 'the result names the tenant');
select is((select j -> 'rowCounts' from res where label = 'app'), (select counts from before_d), 'and carries the row counts from before the reset');
select is((select count(*)::int from public.tenant where id = (select d from ctx)), 1, 'D''s tenant row is still there');
select is((select demo_data_since is null from public.tenant where id = (select d from ctx)), true, 'its marker is cleared');
select is((select t.settings = b.settings from public.tenant t, settings_before b where t.id = (select d from ctx)), true, 'its settings are back to what they were before the demo');
select is((select count(*)::int from app.demo_state where tenant_id = (select d from ctx)), 0, 'and the state row is gone');
select is((select string_agg(key || '=' || value, ',' order by key collate "C") from jsonb_each_text(app.demo_tenant_counts((select d from ctx))) where value::int <> 0),
          'app_user=3,audit_event=2,device_enrolment=1,staff_session=2,tenant=1,venue_device=1', 'D keeps only: the tenant row, the founder and the old real staff user, the old audit row and the reset''s own, the old device, code and session');
select is((select string_agg(display_name, ',' order by display_name) from public.app_user where tenant_id = (select d from ctx)), 'Cameriere reale (demo),Cuoco reale dopo (demo),Titolare Target (demo)', 'the users left are the founder, the old real staff and the real user added after the marker');
select is((select md5(string_agg(x::text, ',' order by x::text)) from public.app_user x where x.tenant_id = (select d from ctx) and x.created_at < '1998-02-01') = (select users from real_before), true, 'the two users from before the demo are byte for byte as they were');
select is((select count(*)::int from public.audit_event e where e.tenant_id = (select d from ctx) and e.action = 'tenant.settings_changed' and e.created_at < '1998-02-01'), 1, 'the old audit row survived');
select is((select count(*)::int from public.audit_event e where e.tenant_id = (select d from ctx) and e.action = 'tenant.demo_data_removed' and e.created_by = (select founder from ctx)), 1, 'and the reset wrote one tenant.demo_data_removed row, by the owner who pressed the button');
select is((select count(*)::int from public.app_user where tenant_id = (select d from ctx) and auth_id in ('d0000000-0000-4000-8000-0000000000d1', 'd0000000-0000-4000-8000-0000000000d2', pg_temp.id('D', 'au1'), pg_temp.id('D', 'au2'))), 0, 'the demo owner, admin and the two demo staff are gone');
select is((select md5(x::text) from public.app_user x where x.id = pg_temp.id('LATER', 'usr')) = (select usr from later_before), true, 'the real user added after the marker survives, byte for byte');
select is((select md5(x::text) from public.staff_session x where x.id = pg_temp.id('LATER', 'ses')) = (select ses from later_before), true, 'and so does its login session');
select is((select l.auth_ids @> array['f0000000-0000-4000-8000-0000000000f3'::uuid] from app.demo_purge_log l), false, 'its Auth id is not in the ids to delete');
select is((select count(*)::int from public.device_enrolment where id = pg_temp.id('OLDCODE', 'enr')) + (select count(*)::int from public.venue_device where id = pg_temp.id('OLDCODE', 'dev')), 0, 'a code from before the marker that was redeemed for a demo device goes with that device (no foreign key failure)');
select is((select l.file_paths from app.demo_purge_log l), (select paths from later_before), 'the log keeps the exact file paths of the invoices it deleted, and nothing else');
select is((select cardinality(l.file_paths) from app.demo_purge_log l), 3, 'three of them');
select is((select count(*)::int from app.demo_purge_log), 1, 'one log row');
select is((select l.via || ',' || (l.tenant_id = (select d from ctx)) || ',' || l.tenant_name || ',' || (l.cleaned_at is null) from app.demo_purge_log l),
          'app,true,Locale Target (demo),true', 'via app, for D, with the name, not cleaned yet');
select is((select l.row_counts from app.demo_purge_log l), (select counts from before_d), 'the log keeps the counts');
select is((select l.actor_auth from app.demo_purge_log l), 'f0000000-0000-4000-8000-0000000000f1'::uuid, 'and the actor');
select is((select cardinality(l.auth_ids) from app.demo_purge_log l), 4, 'four auth ids to delete: demo owner, demo admin and the two demo staff (never the founder or the real staff)');
select ok((select l.auth_ids @> array['d0000000-0000-4000-8000-0000000000d1'::uuid, 'd0000000-0000-4000-8000-0000000000d2'::uuid, pg_temp.id('D', 'au1'), pg_temp.id('D', 'au2')]
                 and not l.auth_ids && array['f0000000-0000-4000-8000-0000000000f1'::uuid, 'f0000000-0000-4000-8000-0000000000f2'::uuid] from app.demo_purge_log l), 'they are exactly those');
select is((select pg_temp.snap(r1) = (select snap from snaps where label = 'r1') and pg_temp.snap(r2) = (select snap from snaps where label = 'r2') from ctx), true, 'R1 and R2 are byte for byte unchanged');
-- MCP connector PR 2 (review): the call log goes with D's grants by the cascade; R1's and R2's stay.
select is((select (select count(*) from app.connector_call c where c.tenant_id = d) || ',' || (select count(*) from app.connector_call c where c.tenant_id = r1)
                  || ',' || (select count(*) from app.connector_call c where c.tenant_id = r2) from ctx), '0,2,2', 'D''s connector calls are gone, R1''s and R2''s kept');
select is(coalesce(current_setting('app.demo_purge', true), '') || coalesce(current_setting('app.demo_marker_write', true), ''), '', 'both settings are empty after the reset');

-- DigiAlto's clean-up: only the paths of the log row, and only the refusals up to the reset --------------------------------------------------
-- A refusal written AFTER the reset (the tenant is live again) is not the demo's: it must survive demo_purge_cleanup_done.
insert into app.alert_refusal (tenant_id, kind, caller, code, sqlstate, at) select d, 'test_alert', 'alert_rules', 'later_refusal', 'P0001', clock_timestamp() + interval '1 second' from ctx;
-- One written by a concurrent run just before the reset commit is the demo's own and goes.
insert into app.alert_refusal (tenant_id, kind, caller, code, sqlstate, at) select d, 'test_alert', 'alert_rules', 'early_refusal', 'P0001', (select purged_at - interval '1 second' from app.demo_purge_log) from ctx;
create temp table log_row as select id from app.demo_purge_log;
grant select on log_row to public;
set local role service_role;
select is((select array_agg(p.file_paths) from public.demo_purge_pending() p), array[(select paths from later_before)], 'demo_purge_pending hands the script the exact paths of the row');
select is(pg_temp.err(format('select public.demo_purge_cleanup_done(%L, 4, 3)', (select id from log_row))), 'ok', 'cleanup_done accepts the row');
reset role;
select is((select array_agg(code order by code collate "C") from app.alert_refusal where tenant_id = (select d from ctx)), array['later_refusal'], 'only the refusal written after the reset survives');
select is((select l.file_paths from app.demo_purge_log l), '{}'::text[], 'the paths are emptied once the files are gone');
select is((select l.auth_ids from app.demo_purge_log l), '{}'::uuid[], 'and so are the Auth ids');
select is((select count(*)::int from public.demo_purge_pending()), 0, 'nothing is pending any more');
delete from app.alert_refusal where tenant_id = (select d from ctx);

-- Unmarked now: D cannot be reset again; others stay append-only -----------------------------------------------------------------------------
set local role authenticated;
select pg_temp.act_as('f0000000-0000-4000-8000-0000000000f1', (select d from ctx), 'owner');
select is(pg_temp.err($$ select public.purge_demo_data('Locale Target (demo)') $$), '42501:not_demo_tenant', 'D without a marker can not be reset any more');
reset role;
-- Once the reset has cleared the marker, D can never be purged again: not through the function (the assertion above, and
-- 'D without a marker'), and not by setting the purge setting by hand either, whatever role does it.
create temp table d_after as select pg_temp.snap(d) as snap from ctx;
grant select on d_after to public;
select set_config('app.demo_purge', (select d::text from ctx), true);
select is(pg_temp.err($$ delete from public.audit_event where tenant_id = (select d from ctx) $$), 'P0001:append_only', 'setting app.demo_purge to D by hand: D''s audit rows still can not be deleted');
select is(pg_temp.err($$ delete from public.venue_device where tenant_id = (select d from ctx) $$), 'P0001:venue_device_immutable', 'nor its device');
select is(pg_temp.err($$ delete from public.staff_session where tenant_id = (select d from ctx) $$), 'P0001:staff_session_immutable', 'nor its sessions');
select is(pg_temp.err($$ delete from public.device_enrolment where tenant_id = (select d from ctx) $$), 'P0001:device_enrolment_immutable', 'nor its codes');
select is((select app.demo_purge_allows(d) from ctx), false, 'demo_purge_allows(D) is false although the setting names D');
select set_config('app.demo_purge', '', true);
select is((select pg_temp.snap(d) = (select snap from d_after) from ctx), true, 'D is byte for byte what it was after the reset');

select is(pg_temp.err($$ delete from public.stock_movement where tenant_id = (select r1 from ctx) $$), 'P0001:append_only', 'R1''s ledger rows still cannot be deleted');
select is(pg_temp.err($$ delete from public.stock_movement where tenant_id = (select d from ctx) $$), 'ok', 'a delete that finds no row is not an error');
select is(pg_temp.err($$ update public.audit_event set reason = 'x' where tenant_id = (select r1 from ctx) $$), 'P0001:append_only', 'nor updated');
select is(pg_temp.err($$ update public.audit_event set reason = 'x' where tenant_id = (select d from ctx) $$), 'P0001:append_only', 'D''s remaining audit rows can not be updated either');
select is(pg_temp.err($$ delete from public.audit_event where tenant_id = (select d from ctx) $$), 'P0001:append_only', 'nor deleted by hand: D is not marked');
select is(pg_temp.err($$ truncate public.audit_event $$), 'P0001:append_only', 'nor truncated');
select is(pg_temp.err($$ delete from public.venue_device where tenant_id = (select r2 from ctx) $$), 'P0001:venue_device_immutable', 'R2''s devices neither');

-- The script path: D again, marked again (it is empty), reset by id -----------------------------------------------------------------------------
select public.begin_demo_data((select d from ctx), 'd0000000-0000-4000-8000-0000000000d3', 'Titolare (demo)', 'd0000000-0000-4000-8000-0000000000d4', 'Supporto DigiAlto (demo)');
select is((select demo_data_since is not null from public.tenant where id = (select d from ctx)), true, 'D can be marked again once it holds no operational data');
select pg_temp.mkall((select d from ctx), 'E', (select u.id from public.app_user u where u.auth_id = 'd0000000-0000-4000-8000-0000000000d3'));
set local role service_role;
select is(pg_temp.err(format('insert into res select %L, public.purge_demo_data_by_id(%L, %L)', 'script', (select d from ctx), 'Locale Target (demo)')), 'ok', 'the script path resets it by id');
reset role;
select is((select j ->> 'tenantId' from res where label = 'script'), (select d::text from ctx), 'the result names the tenant');
select is((select string_agg(key || '=' || value, ',' order by key collate "C") from jsonb_each_text(app.demo_tenant_counts((select d from ctx))) where value::int <> 0),
          'app_user=3,audit_event=1,device_enrolment=1,staff_session=2,tenant=1,venue_device=1', 'D is back to the tenant row, the founder, the real staff, the old device and the old audit row (the script writes no audit row; the first reset''s row has this transaction''s time, which is inside the second marker''s window, so it went too)');
select is((select l.via || ',' || coalesce(l.actor_auth::text, 'none') from app.demo_purge_log l where l.id = (select max(id) from app.demo_purge_log)), 'script,none', 'logged via script, no actor');
select is((select pg_temp.snap(r1) = (select snap from snaps where label = 'r1') and pg_temp.snap(r2) = (select snap from snaps where label = 'r2') from ctx), true, 'R1 and R2 are still byte for byte unchanged');

-- One transaction: a failure part-way leaves everything as it was ------------------------------------------------------------------------
select public.begin_demo_data((select d from ctx), 'd0000000-0000-4000-8000-0000000000d5', 'Titolare (demo)', 'd0000000-0000-4000-8000-0000000000d6', 'Supporto DigiAlto (demo)');
select pg_temp.mkall((select d from ctx), 'F', (select u.id from public.app_user u where u.auth_id = 'd0000000-0000-4000-8000-0000000000d5'));
insert into snaps select 'f', pg_temp.snap(d) from ctx;
-- A table the list does not know, with a row that points at a demo user: the last statement of the reset must fail on its foreign key.
create table public.zz_rogue (id int primary key, tenant_id uuid not null, user_id uuid not null references public.app_user (id));
insert into public.zz_rogue select 1, d, (select u.id from public.app_user u where u.auth_id = 'd0000000-0000-4000-8000-0000000000d5') from ctx;
select is(left(pg_temp.err(format('select public.purge_demo_data_by_id(%L, %L)', (select d from ctx), 'Locale Target (demo)')), 6), '23503:', 'a table outside the list that still references a demo user makes the reset fail (23503)');
select is((select pg_temp.snap(d) = (select snap from snaps where label = 'f') from ctx), true, 'and nothing at all was deleted');
select is((select demo_data_since is not null from public.tenant where id = (select d from ctx)), true, 'the marker is still set');
select is((select count(*)::int from app.demo_purge_log), 2, 'no log row for the failed attempt');
select is(coalesce(current_setting('app.demo_purge', true), '') || coalesce(current_setting('app.demo_marker_write', true), ''), '', 'and both settings are empty');

select * from finish();
rollback;
