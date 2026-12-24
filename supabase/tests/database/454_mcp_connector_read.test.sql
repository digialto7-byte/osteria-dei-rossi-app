-- MCP connector PR 3a (docs/plans/2026-11-29-mcp-connector.md §4; ADR-050 addendum 3, lead V5 2026-11-29, option B and its six conditions): connector_read.
--   1. the call context cannot be forged: a setting without the row, a row of another transaction, a row with another token, all give no tenant, for a
--      connector token and for a browser token; only connector_read writes the row;
--   2. a fixed list of tools, each with its argument keys;
--   3. no guest field (name, phone, e-mail, contact, note) in the output of any tool;
--   4. the role is the grantor's current role, re-checked at each call;
--   5. the context is cleared before return, the transaction is read-only, one call-log row per call;
--   6. parity: a tool that wraps a read returns exactly what the read returns to the same owner in the browser.
-- Plus disponibilita on the staff basis (lead V5 point 1): online limits never hide what staff can book. Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(67);

insert into auth.users (id, email) values
  ('bb000000-0000-4000-8000-000000000001', 'owner-a@example.test'),
  ('bb000000-0000-4000-8000-000000000002', 'chef-a@example.test'),
  ('bb000000-0000-4000-8000-000000000003', 'owner-b@example.test');
insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000'),
  ('22222222-2222-4222-8222-222222222222', 'Osteria Demo B', 'IT00000000001');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('bd000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'bb000000-0000-4000-8000-000000000001', 'owner', 'Titolare A'),
  ('bd000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'bb000000-0000-4000-8000-000000000002', 'chef', 'Cuoco A'),
  ('bd000000-0000-4000-8000-000000000003', '22222222-2222-4222-8222-222222222222', 'bb000000-0000-4000-8000-000000000003', 'owner', 'Titolare B');
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values ('be000000-0000-4000-8000-000000000001', 'bb000000-0000-4000-8000-000000000001', 'totp', 'totp', 'verified', now(), now());
insert into public.tenant_connector_event (tenant_id, enabled, created_by) values
  ('11111111-1111-4111-8111-111111111111', true, 'bd000000-0000-4000-8000-000000000001');
insert into public.connector_grant (id, tenant_id, auth_id, app_user_id, client_id, client_name, expires_at) values
  ('bf000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'bb000000-0000-4000-8000-000000000001',
   'bd000000-0000-4000-8000-000000000001', 'client-claude', 'Claude', clock_timestamp() + interval '30 days');

-- A connector token of a login (as the hook makes it: client_id and connector, no tenant), or a browser token with a tenant.
create function pg_temp.conn(p_user uuid, p_extra jsonb default '{}') returns void language sql as $$
  select set_config('request.jwt.claims', (jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'client_id', 'client-claude',
    'connector', true, 'session_id', 'cf000000-0000-4000-8000-000000000001') || p_extra)::text, true)
$$;
create function pg_temp.browser(p_user uuid, p_tenant uuid, p_aal text default 'aal2') returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal, 'tenant_id', p_tenant,
    'session_id', 'cf000000-0000-4000-8000-000000000002')::text, true)
$$;
create function pg_temp.out(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.conn(uuid, jsonb), pg_temp.browser(uuid, uuid, text), pg_temp.out(text) to authenticated, anon;
-- One tool call as PostgREST makes it (its own transaction): run in a subtransaction that is rolled back, so read-only and the context end with it.
create function pg_temp.read(p_tool text, p_args jsonb default '{}') returns jsonb language plpgsql as $$
begin
  begin
    raise exception using message = public.connector_read(p_tool, p_args)::text, errcode = 'P0099';
  exception when sqlstate 'P0099' then
    return sqlerrm::jsonb;
  end;
end $$;
grant execute on function pg_temp.read(text, jsonb) to authenticated;

-- A booking of a guest (the values must never leave), a supplier, and online booking off for the whole venue (the default settings: enabled false).
select app.create_staff_reservation_at('11111111-1111-4111-8111-111111111111', 'bd000000-0000-4000-8000-000000000001', 'owner',
  jsonb_build_object('date', app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) + 1, 'time', '20:00', 'serviceKey', 'cena', 'party', 4,
                     'name', 'Ospite Segreto', 'phone', '+39 333 1234567', 'email', 'ospite.segreto@example.test'), clock_timestamp());
insert into public.supplier (id, tenant_id, name, vat_number, payment_terms_days, created_by) values
  ('5a000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'Fornitore Demo', null, 30, 'bd000000-0000-4000-8000-000000000001');

-- Every key at any depth of a JSON value.
create function pg_temp.keys(p jsonb) returns text[] language sql as $$
  select coalesce(array_agg(distinct k order by k), '{}') from jsonb_path_query(p, 'strict $.**') v
   cross join lateral jsonb_object_keys(case when jsonb_typeof(v) = 'object' then v else '{}'::jsonb end) k
$$;
-- The guest problems of one output: a forbidden key, or one of the guest's values anywhere in the text.
create function pg_temp.guest(p jsonb) returns text language sql as $$
  select coalesce(string_agg(x, ', '), 'clean') from (
    select 'key ' || k as x from unnest(pg_temp.keys(p)) k where k ~* '(phone|email|e_mail|contact|note|guest|customer|privacy)'
    union all
    select 'value ' || v from unnest(array['Ospite Segreto', '3331234567', '333 1234567', 'ospite.segreto']) v where p::text ilike '%' || v || '%') y
$$;
grant execute on function pg_temp.keys(jsonb), pg_temp.guest(jsonb) to authenticated;
-- Context forgery: the tenant, role and user seen with a given context row and setting.
create function pg_temp.seen() returns text language sql as $$
  select coalesce(app.tenant_id()::text, '-') || ' ' || coalesce(app.role()::text, '-') || ' ' || coalesce(app.app_user_id()::text, '-')
$$;

create temp table tool_case (tool text primary key, args jsonb not null, wrapped text) on commit drop;
insert into tool_case (tool, args, wrapped) values
  ('costi_contesto', '{}', null),
  ('oggi_riepilogo', '{}', 'select public.dashboard_summary()'),
  ('kpi_periodo', '{"period": "week"}', $$select public.kpi_report('week', null, null, null)$$),
  ('vendite_articoli', '{"period": "week"}', $$select public.kpi_items('week', null, null, null)$$),
  ('prenotazioni_coperti', format('{"date": "%s"}', app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) + 1)::jsonb,
     format($$select (select jsonb_build_object('businessDate', r -> 'businessDate', 'services', (select jsonb_agg(jsonb_build_object('key', s -> 'key', 'name', s -> 'name',
              'reservations', s -> 'reservations', 'covers', s -> 'covers')) from jsonb_array_elements(r -> 'services') s)) from (select public.reservations_covers(%L) r) x)$$,
            app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) + 1)),
  ('lista_spinta', '{}', 'select public.push_list()'),
  ('magazzino', '{}', 'select coalesce(jsonb_agg(to_jsonb(t)), ''[]'') from public.stock_on_hand(null) t'),
  ('costi_piatti', '{}', 'select coalesce(jsonb_agg(to_jsonb(t)), ''[]'') from public.plate_costs(null) t'),
  ('costi_ingredienti', '{}', 'select coalesce(jsonb_agg(to_jsonb(t)), ''[]'') from public.ingredient_costs(null) t'),
  ('fornitori', '{}', $$select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'vatNumber', s.vat_number, 'paymentTermsDays', s.payment_terms_days,
                       'isActive', s.is_active) order by s.name, s.id), '[]') from public.supplier s$$),
  ('estratto_fornitore', '{"supplierId": "5a000000-0000-4000-8000-000000000001"}', $$select public.supplier_statement('5a000000-0000-4000-8000-000000000001')$$),
  ('fatture', '{}', null),
  ('scadenze', '{}', $$select public.payable_list('unpaid', null, null, null, 50, null, null)$$),
  ('disponibilita', format('{"date": "%s", "party": 2}', app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) + 1)::jsonb, null),
  ('ricette', '{}', null) /* re-pinned on purpose by the MCP catalogue write tools */;
grant select on tool_case to authenticated;

set local role authenticated;

-- 1. The context cannot be forged ----------------------------------------------------------------------------------------------------------------------------------
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is(pg_temp.seen(), '- - -', 'a connector token outside connector_read: no tenant, role or user');
select set_config('app.connector_ctx', 'c7000000-0000-4000-8000-000000000001', true);
select is(pg_temp.seen(), '- - -', 'a forged setting without the row: still none');
select is(pg_temp.out($$insert into app.connector_context (xid, token, tenant_id, app_user_id, role) values (pg_current_xact_id(), 'c7000000-0000-4000-8000-000000000001',
            '11111111-1111-4111-8111-111111111111', 'bd000000-0000-4000-8000-000000000001', 'owner')$$), '42501 permission denied for table connector_context',
  'an API role cannot write a context row');
select is(pg_temp.out('select app.connector_ctx()'), '42501 permission denied for function connector_ctx', 'nor read the context');
reset role;
insert into app.connector_context (xid, token, tenant_id, app_user_id, role) values
  ('1'::xid8, 'c7000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'bd000000-0000-4000-8000-000000000001', 'owner');
set local role authenticated;
select is(pg_temp.seen(), '- - -', 'a row of another transaction with the same token and the setting: still none');
reset role;
insert into app.connector_context (xid, token, tenant_id, app_user_id, role) values
  (pg_current_xact_id(), 'c7000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'bd000000-0000-4000-8000-000000000001', 'owner');
set local role authenticated;
select is(pg_temp.seen(), '- - -', 'a row of this transaction with another token: still none');
select set_config('app.connector_ctx', 'c7000000-0000-4000-8000-000000000002', true);
select is(pg_temp.seen(), '11111111-1111-4111-8111-111111111111 owner bd000000-0000-4000-8000-000000000001',
  'the row of this transaction with its token: the context (the mechanism connector_read uses)');
select pg_temp.browser('bb000000-0000-4000-8000-000000000003', '22222222-2222-4222-8222-222222222222');
select is(pg_temp.seen(), '22222222-2222-4222-8222-222222222222 owner bd000000-0000-4000-8000-000000000003',
  'a browser token with the same row and setting keeps its own tenant, never the context''s');
select set_config('request.jwt.claims', jsonb_build_object('sub', 'bb000000-0000-4000-8000-000000000003', 'role', 'authenticated', 'aal', 'aal2')::text, true);
select is(pg_temp.seen(), '- - -', 'a browser token without a tenant claim gets nothing from the context');
select set_config('app.connector_ctx', '', true);
reset role;
delete from app.connector_context;
set local role authenticated;

-- 2. Every tool answers, with its argument keys only -----------------------------------------------------------------------------------------------------------------
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is((select string_agg(t.tool || '=' || coalesce(pg_temp.read(t.tool, t.args) ->> 'ok', 'null'), ' ' order by t.tool) from tool_case t),
  (select string_agg(t.tool || '=true', ' ' order by t.tool) from tool_case t), 'each of the 15 read tools answers ok for the owner (ricette added on purpose by the MCP catalogue write tools)');
select is(pg_temp.read('crea_prenotazione', '{}') ->> 'code', 'invalid_request', 'the booking tool is not a read');
select is(pg_temp.read('fornitori', '{"active": true, "extra": "x"}') ->> 'code', 'invalid_request', 'an unknown argument key is refused');
select is(pg_temp.read('fornitori', '{"active": {"x": 1}}') ->> 'code', 'invalid_request', 'an argument that is not a scalar is refused');
select is(pg_temp.read('fornitori', '[]') ->> 'code', 'invalid_request', 'arguments that are not an object are refused');
select is(pg_temp.read('kpi_periodo', '{"period": "week", "date": "not-a-date"}') ->> 'code', 'invalid_request', 'a bad date is invalid_request');
select is(pg_temp.read('fatture', '{"id": "5a000000-0000-4000-8000-0000000000ff"}'), '{"ok": true, "data": null}', 'an unknown invoice is data null');
select is(pg_temp.read('estratto_fornitore', '{"supplierId": "5a000000-0000-4000-8000-0000000000ff"}') ->> 'code', 'not_found', 'an unknown supplier is not_found');
select is(pg_temp.read('estratto_fornitore', '{}') ->> 'code', 'invalid_request', 'estratto_fornitore needs supplierId');
select is(pg_temp.read('disponibilita', '{"party": 2}') ->> 'code', 'invalid_request', 'disponibilita needs a date');
select is(pg_temp.read('disponibilita', format('{"date": "%s", "party": 100}', current_date + 1)::jsonb) ->> 'code', 'invalid_request', 'and a party of 1 to 99');

-- 3. No guest field in any output (condition 3), one assertion per tool ----------------------------------------------------------------------------------------------
select is(pg_temp.guest(pg_temp.read('costi_contesto', (select args from tool_case where tool = 'costi_contesto'))), 'clean', 'costi_contesto: no guest field');
select is(pg_temp.guest(pg_temp.read('oggi_riepilogo', (select args from tool_case where tool = 'oggi_riepilogo'))), 'clean', 'oggi_riepilogo: no guest field');
select is(pg_temp.guest(pg_temp.read('kpi_periodo', (select args from tool_case where tool = 'kpi_periodo'))), 'clean', 'kpi_periodo: no guest field');
select is(pg_temp.guest(pg_temp.read('vendite_articoli', (select args from tool_case where tool = 'vendite_articoli'))), 'clean', 'vendite_articoli: no guest field');
select is(pg_temp.guest(pg_temp.read('prenotazioni_coperti', (select args from tool_case where tool = 'prenotazioni_coperti'))), 'clean', 'prenotazioni_coperti: no guest field');
select is(pg_temp.guest(pg_temp.read('lista_spinta', (select args from tool_case where tool = 'lista_spinta'))), 'clean', 'lista_spinta: no guest field');
select is(pg_temp.guest(pg_temp.read('magazzino', (select args from tool_case where tool = 'magazzino'))), 'clean', 'magazzino: no guest field');
select is(pg_temp.guest(pg_temp.read('costi_piatti', (select args from tool_case where tool = 'costi_piatti'))), 'clean', 'costi_piatti: no guest field');
select is(pg_temp.guest(pg_temp.read('costi_ingredienti', (select args from tool_case where tool = 'costi_ingredienti'))), 'clean', 'costi_ingredienti: no guest field');
select is(pg_temp.guest(pg_temp.read('fornitori', (select args from tool_case where tool = 'fornitori'))), 'clean', 'fornitori: no guest field');
select is(pg_temp.guest(pg_temp.read('estratto_fornitore', (select args from tool_case where tool = 'estratto_fornitore'))), 'clean', 'estratto_fornitore: no guest field');
select is(pg_temp.guest(pg_temp.read('fatture', (select args from tool_case where tool = 'fatture'))), 'clean', 'fatture: no guest field');
select is(pg_temp.guest(pg_temp.read('scadenze', (select args from tool_case where tool = 'scadenze'))), 'clean', 'scadenze: no guest field');
select is(pg_temp.guest(pg_temp.read('disponibilita', (select args from tool_case where tool = 'disponibilita'))), 'clean', 'disponibilita: no guest field');
select is(pg_temp.guest('{"a": [{"phone": 1}], "b": "Ospite Segreto"}'), 'key phone, value Ospite Segreto', 'self-test: the check sees a nested key and a value');
select is(pg_temp.read('prenotazioni_coperti', (select args from tool_case where tool = 'prenotazioni_coperti')) #> '{data,services}' -> 1 ->> 'covers', '4',
  'the guest''s booking is there, as a number only');

-- 4. disponibilita is the staff availability (lead V5 point 1) -------------------------------------------------------------------------------------------------------
select is((select jsonb_build_object('basis', d -> 'basis', 'bookable', d -> 'bookable', 'onlineClosed', d -> 'onlineClosed',
                                     'services', (select jsonb_agg(jsonb_build_object('key', s -> 'key', 'from', s -> 'from', 'until', s -> 'until',
                                                  'reservations', s -> 'reservations', 'covers', s -> 'covers', 'online', jsonb_array_length(s -> 'onlineSlots')))
                                                    from jsonb_array_elements(d -> 'services') s))
             from (select pg_temp.read('disponibilita', (select args from tool_case where tool = 'disponibilita')) -> 'data' as d) x),
  '{"basis": "staff", "bookable": true, "onlineClosed": true, "services": [{"key": "pranzo", "from": "11:00", "until": "16:00", "covers": 0, "online": 0, "reservations": 0},
    {"key": "cena", "from": "16:00", "until": "02:00", "covers": 4, "online": 0, "reservations": 1}]}'::jsonb,
  'online booking off: every service is still listed with its staff window and its counts, and no online slot');
reset role;
-- Online on, but dinner not offered online (an online-only limit): staff still see dinner with its window.
insert into public.reservation_settings
  select (jsonb_populate_record(null::public.reservation_settings, app.reservation_settings_defaults() || jsonb_build_object(
            'tenant_id', '11111111-1111-4111-8111-111111111111', 'enabled', true, 'public_slug', 'osteria-demo-a', 'created_by', 'bd000000-0000-4000-8000-000000000001',
            'updated_by', 'bd000000-0000-4000-8000-000000000001', 'created_at', clock_timestamp(), 'updated_at', clock_timestamp(),
            'services', jsonb_set(app.reservation_settings_defaults() -> 'services', '{cena,online}', 'false')))).*;
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is((select string_agg((s ->> 'key') || ':' || (s ->> 'from') || '-' || (s ->> 'until') || ' online=' || (jsonb_array_length(s -> 'onlineSlots') > 0)::text, ' ')
             from jsonb_array_elements(pg_temp.read('disponibilita', (select args from tool_case where tool = 'disponibilita')) #> '{data,services}') s),
  'pranzo:11:00-16:00 online=true cena:16:00-02:00 online=false',
  'online on with dinner offline: lunch has online slots, dinner none, and dinner is still listed with its staff window');
reset role;
select (app.business_date('11111111-1111-4111-8111-111111111111', clock_timestamp()) - 1)::text as past_date \gset
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is(pg_temp.read('disponibilita', format('{"date": "%s", "party": 2}', :'past_date')::jsonb)
            #>> '{data,bookable}', 'false', 'a past date is not bookable');

-- 5. The role is the CURRENT one (condition 4) -------------------------------------------------------------------------------------------------------------------------
reset role;
update public.app_user set role = 'admin' where id = 'bd000000-0000-4000-8000-000000000001';
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is(pg_temp.read('costi_contesto') #>> '{data,role}', 'admin', 'the member is now admin: the call runs as admin, not as the owner who granted');
reset role;
update public.app_user set role = 'chef' where id = 'bd000000-0000-4000-8000-000000000001';
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select isnt(pg_temp.read('costi_contesto') ->> 'ok', 'true', 'the member is now chef: refused');
reset role;
update public.app_user set role = 'owner' where id = 'bd000000-0000-4000-8000-000000000001';
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000002');
select isnt(pg_temp.read('costi_contesto') ->> 'ok', 'true', 'the chef without a grant is refused');
select pg_temp.browser('bb000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111');
select is(pg_temp.out($$select public.connector_read('costi_contesto')$$), '42501 insufficient_privilege', 'a browser token cannot use connector_read');

-- 6. Parity with the read in the browser (condition 6) ---------------------------------------------------------------------------------------------------------------
-- Each wrapped tool against its read, run for the same owner with a browser session at aal2. asOf and generatedAt are the clock of the call, so they are dropped.
create function pg_temp.strip(p jsonb) returns jsonb language sql as $$
  select case when jsonb_typeof(p) = 'object' then p - 'asOf' - 'generatedAt' else p end
$$;
create function pg_temp.parity(p_tool text) returns text language plpgsql as $$
declare
  v_conn jsonb;
  v_api jsonb;
begin
  perform pg_temp.conn('bb000000-0000-4000-8000-000000000001');
  v_conn := pg_temp.read(p_tool, (select args from tool_case where tool = p_tool)) -> 'data';
  perform pg_temp.browser('bb000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111');
  execute (select wrapped from tool_case where tool = p_tool) into v_api;
  return case when pg_temp.strip(v_conn) = pg_temp.strip(v_api) then 'same' else 'differs: ' || left(v_conn::text, 200) || ' / ' || left(v_api::text, 200) end;
end $$;
grant execute on function pg_temp.strip(jsonb), pg_temp.parity(text) to authenticated;
select is(pg_temp.parity('oggi_riepilogo'), 'same', 'oggi_riepilogo = dashboard_summary in the browser');
select is(pg_temp.parity('kpi_periodo'), 'same', 'kpi_periodo = kpi_report in the browser');
select is(pg_temp.parity('vendite_articoli'), 'same', 'vendite_articoli = kpi_items in the browser');
select is(pg_temp.parity('lista_spinta'), 'same', 'lista_spinta = push_list in the browser');
select is(pg_temp.parity('magazzino'), 'same', 'magazzino = stock_on_hand in the browser');
select is(pg_temp.parity('costi_piatti'), 'same', 'costi_piatti = plate_costs in the browser');
select is(pg_temp.parity('costi_ingredienti'), 'same', 'costi_ingredienti = ingredient_costs in the browser');
select is(pg_temp.parity('estratto_fornitore'), 'same', 'estratto_fornitore = supplier_statement in the browser');
select is(pg_temp.parity('scadenze'), 'same', 'scadenze = payable_list in the browser');
select is(pg_temp.parity('fornitori'), 'same', 'fornitori = the supplier rows the browser reads under RLS, in the same projection');
select is(pg_temp.parity('prenotazioni_coperti'), 'same', 'prenotazioni_coperti = reservations_covers in the browser');

-- 7. Shape and grants ----------------------------------------------------------------------------------------------------------------------------------------------
reset role;
select is((select array_agg(t.tool order by t.tool) from tool_case t), (select array_agg(x order by x) from unnest(app.connector_tools()) x where x <> 'crea_prenotazione' and x <> 'fattura_dettaglio' /* re-pinned on purpose by the MCP invoice tools: it needs an invoice, 474 covers it */ and x <> all (app.connector_write_tools()) /* re-pinned on purpose by the MCP catalogue write tools */),
  'the cases cover every read tool of app.connector_tools()');
select is((select p.prosecdef and p.proconfig = array['search_path=""'] and p.provolatile = 'v' from pg_proc p
            where p.oid = 'public.connector_read(text, jsonb)'::regprocedure), true, 'connector_read: volatile security definer with search_path = ""');
select is((select string_agg(r, ',' order by r) from unnest(array['anon', 'authenticated', 'service_role', 'platform_staff']) r
            where has_function_privilege(r, 'public.connector_read(text, jsonb)', 'execute')), 'authenticated', 'only authenticated may run connector_read');
select is((select count(*)::int from unnest(array['app.connector_ctx()', 'app.connector_dispatch(text, jsonb)', 'app.connector_args(jsonb, text[])']) f
             cross join unnest(array['anon', 'authenticated', 'service_role']) r where has_function_privilege(r, f::regprocedure, 'execute')), 0,
  'no API role may run the context, dispatch or argument helpers');
select is((select count(*)::int from unnest(array['anon', 'authenticated', 'service_role']) r
            where has_table_privilege(r, 'app.connector_context', 'select, insert, update, delete')), 0, 'no API role may touch the context table');
select ok('POST /rpc/connector_read' = any (app.connector_write_paths()), 'connector_read is a writable path of the pre-request');
-- Review of PR 3a: fornitori, fatture and disponibilita read tables directly and the cost reads carry prices, so they rely on the connector roles being owner
-- and admin. Widening the roles (plan §4.3) must add a per-tool role check first: this pin fails until then.
select is(app.connector_roles(), array['owner', 'admin']::public.app_role[], 'the connector roles are owner and admin only (a wider list needs per-tool role checks)');

-- 8. One real call: the log row, read-only, the context cleared (condition 5); last, because the transaction stays read-only ---------------------------------------
create function pg_temp.calls() returns int language sql security definer as $$ select count(*)::int from app.connector_call $$;
grant execute on function pg_temp.calls() to authenticated;
select pg_temp.calls() as before_calls \gset
set local role authenticated;
select pg_temp.conn('bb000000-0000-4000-8000-000000000001');
select is(public.connector_read('costi_contesto', '{}') ->> 'ok', 'true', 'a direct call answers ok');
select is(pg_temp.calls(), :before_calls + 1, 'it wrote exactly one call-log row');
select is(current_setting('app.connector_ctx', true), '', 'the context setting is cleared on return');
select is(pg_temp.seen(), '- - -', 'so the token has no tenant after the call, though the row is still in this transaction');
select is(current_setting('transaction_read_only'), 'on', 'and the rest of the transaction is read-only');
select is(public.connector_read('costi_contesto', '{}') ->> 'code', 'invalid_request', 'a second call in the same transaction is refused, not a duplicate-key error');

select * from finish();
rollback;
