-- MCP connector PR 3a (docs/plans/2026-11-29-mcp-connector.md §4; ADR-050 addendum 2 "tool reads under a call context", lead V5 2026-11-29, option B and its six
-- conditions): the tools read through one wrapper that runs the existing read procedures under a per-call context.
--   app.connector_context          one row per tool call: the transaction's id (xid8, primary key), a random token, the grant's tenant, the grantor's member
--                                  row and its CURRENT role (re-checked at the call, never a claim). Only connector_read writes it; no API role may touch it.
--   app.connector_ctx()            the context of the current call: a row exists only when the token is a connector token, the transaction is the one that
--                                  wrote the row (pg_current_xact_id_if_assigned) AND the transaction-local setting app.connector_ctx holds the row's token.
--                                  A setting alone (set_config by anyone) matches no row; a row alone (another transaction) has another xid (condition 1).
--   app.tenant_id(), app.role(), app.app_user_id()
--                                  20261208101600's text, plus one alternative: for a connector token, the context of the current call, if any. Outside
--                                  connector_read a connector token still gets null (ADR-050 addendum 1).
--   public.connector_read(tool, args)
--                                  the one tool entry: connector_call_begin (grant, switch, role, factor, limits, log row), then the context row, then the
--                                  transaction is set read-only, then the fixed read of the tool (condition 2) with its arguments checked here, then the
--                                  output filter (condition 3), then the setting is cleared (condition 5). Refusals and failures are {"ok": false, "code"}.
--   app.connector_write_paths()    gains POST /rpc/connector_read (it writes the log and the context row before it turns the transaction read-only).
--   app.purge_auth_data            unchanged; the context rows are purged after one day by app.purge_connector_context, called by connector_read itself
--                                  (bounded: at most 100 old rows per call), so no job changes.

create table app.connector_context (
  xid xid8 primary key,
  token uuid not null,
  tenant_id uuid not null references public.tenant (id),
  app_user_id uuid not null references public.app_user (id),
  role public.app_role not null,
  created_at timestamptz not null default clock_timestamp()
);
alter table app.connector_context enable row level security;
revoke all on app.connector_context from public, anon, authenticated, service_role;

create function app.connector_ctx() returns table (tenant_id uuid, app_user_id uuid, role public.app_role)
  language sql
  stable
  security definer
  set search_path = ''
as $$
  select c.tenant_id, c.app_user_id, c.role
    from app.connector_context c
   where app.is_connector()
     and c.xid = pg_current_xact_id_if_assigned()
     and c.token::text = coalesce(current_setting('app.connector_ctx', true), '')
$$;
revoke all on function app.connector_ctx() from public, anon, authenticated, service_role;

create or replace function app.tenant_id() returns uuid
  language sql stable security definer
  set search_path = ''
as $$
  select x.tenant_id from (
    select u.tenant_id
      from public.app_user u
     where u.auth_id = auth.uid()
       and u.is_active
       and u.tenant_id = nullif(auth.jwt() ->> 'tenant_id', '')::uuid
       and (not app.mfa_needs_aal2(u.role, u.tenant_id, u.auth_id) or app.jwt_aal() = 'aal2')
       and not app.is_connector()
    union all
    select c.tenant_id from app.connector_ctx() c
  ) x limit 1
$$;

create or replace function app.role() returns public.app_role
  language sql stable security definer
  set search_path = ''
as $$
  select x.role from (
    select u.role
      from public.app_user u
     where u.auth_id = auth.uid()
       and u.is_active
       and u.tenant_id = nullif(auth.jwt() ->> 'tenant_id', '')::uuid
       and (not app.mfa_needs_aal2(u.role, u.tenant_id, u.auth_id) or app.jwt_aal() = 'aal2')
       and not app.is_connector()
    union all
    select c.role from app.connector_ctx() c
  ) x limit 1
$$;

create or replace function app.app_user_id() returns uuid
  language sql stable security definer
  set search_path = ''
as $$
  select x.id from (
    select u.id
      from public.app_user u
     where u.auth_id = auth.uid()
       and u.is_active
       and u.tenant_id = nullif(auth.jwt() ->> 'tenant_id', '')::uuid
       and (not app.mfa_needs_aal2(u.role, u.tenant_id, u.auth_id) or app.jwt_aal() = 'aal2')
       and not app.is_connector()
    union all
    select c.app_user_id from app.connector_ctx() c
  ) x limit 1
$$;

create or replace function app.connector_write_paths() returns text[] language sql immutable set search_path = '' as $$
  select array['POST /rpc/connector_call_begin', 'POST /rpc/connector_read', 'POST /rpc/connector_booking_commit']
$$;

-- The arguments of a tool: only the listed keys, each a string (dates and ids are checked by their cast); else 22023.
create function app.connector_args(p_args jsonb, p_allowed text[]) returns jsonb
  language plpgsql
  immutable
  set search_path = ''
as $$
declare
  k text;
begin
  if p_args is null or jsonb_typeof(p_args) <> 'object' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  for k in select jsonb_object_keys(p_args) loop
    if not (k = any (p_allowed)) or jsonb_typeof(p_args -> k) not in ('string', 'number', 'boolean') then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
  end loop;
  return p_args;
end
$$;
revoke all on function app.connector_args(jsonb, text[]) from public, anon, authenticated, service_role;

-- The fixed read of each tool (condition 2). Every call runs under the context, read-only, inside connector_read. The keys a guest could be named by never
-- leave: bookings are counts per service only (condition 3); invoices carry no file path, file name, extraction error or user id.
create function app.connector_dispatch(p_tool text, p_args jsonb) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  a jsonb;
  v_tenant uuid := app.tenant_id();
  v_settings jsonb;
begin
  if v_tenant is null then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  case p_tool
    when 'costi_contesto' then
      a := app.connector_args(p_args, '{}');
      v_settings := public.tenant_settings();
      return jsonb_build_object('timeZone', v_settings -> 'timeZone', 'locale', v_settings -> 'locale', 'currency', v_settings -> 'currency',
                                'businessDate', public.business_date_of(clock_timestamp()), 'role', app.role());
    when 'oggi_riepilogo' then
      a := app.connector_args(p_args, '{}');
      return public.dashboard_summary();
    when 'kpi_periodo' then
      a := app.connector_args(p_args, '{period,date,from,to}');
      return public.kpi_report(a ->> 'period', (a ->> 'date')::date, (a ->> 'from')::date, (a ->> 'to')::date);
    when 'vendite_articoli' then
      a := app.connector_args(p_args, '{period,date,from,to}');
      return public.kpi_items(a ->> 'period', (a ->> 'date')::date, (a ->> 'from')::date, (a ->> 'to')::date);
    when 'prenotazioni_coperti' then
      a := app.connector_args(p_args, '{date}');
      -- Numbers only by construction (the covers read gives counts per service); the filter keeps only those keys anyway.
      return (select jsonb_build_object('businessDate', r -> 'businessDate', 'services', coalesce((
                select jsonb_agg(jsonb_build_object('key', s -> 'key', 'name', s -> 'name', 'reservations', s -> 'reservations', 'covers', s -> 'covers'))
                  from jsonb_array_elements(r -> 'services') s), '[]'::jsonb))
                from (select public.reservations_covers((a ->> 'date')::date) as r) x);
    when 'lista_spinta' then
      a := app.connector_args(p_args, '{}');
      return public.push_list();
    when 'magazzino' then
      a := app.connector_args(p_args, '{locationId}');
      return (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.stock_on_hand((a ->> 'locationId')::uuid) t);
    when 'costi_piatti' then
      a := app.connector_args(p_args, '{at}');
      return (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.plate_costs((a ->> 'at')::date) t);
    when 'costi_ingredienti' then
      a := app.connector_args(p_args, '{at}');
      return (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.ingredient_costs((a ->> 'at')::date) t);
    when 'fornitori' then
      a := app.connector_args(p_args, '{active}');
      return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'vatNumber', s.vat_number, 'paymentTermsDays', s.payment_terms_days,
                                                           'isActive', s.is_active) order by s.name, s.id)
                         from public.supplier s
                        where s.tenant_id = v_tenant and (a -> 'active' is null or s.is_active = (a ->> 'active')::boolean)), '[]'::jsonb);
    when 'estratto_fornitore' then
      a := app.connector_args(p_args, '{supplierId}');
      if a ->> 'supplierId' is null then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
      return public.supplier_statement((a ->> 'supplierId')::uuid);
    when 'fatture' then
      a := app.connector_args(p_args, '{id,status,from,to}');
      if a ->> 'id' is not null then
        return (select jsonb_build_object(
                  'id', i.id, 'supplierId', i.supplier_id, 'supplierName', i.supplier_name, 'number', i.number, 'date', i.invoice_date, 'status', i.status,
                  'dueDate', i.due_date, 'netTotal', i.net_total, 'vatTotal', i.vat_total, 'grossTotal', i.gross_total,
                  'lines', coalesce((select jsonb_agg(jsonb_build_object('description', l.raw_description, 'qty', l.qty, 'unit', coalesce(l.unit::text, l.unit_raw),
                                                                         'unitPrice', l.unit_price, 'amount', l.line_amount, 'vatRate', l.vat_rate,
                                                                         'ingredientId', l.ingredient_id) order by l.position, l.sub_position nulls first)
                                       from public.invoice_line l where l.invoice_id = i.id and l.tenant_id = v_tenant and l.superseded_at is null), '[]'::jsonb))
                  from public.invoice i where i.id = (a ->> 'id')::uuid and i.tenant_id = v_tenant);
      end if;
      return coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'supplierId', i.supplier_id, 'supplierName', i.supplier_name, 'number', i.number,
                                                           'date', i.invoice_date, 'status', i.status, 'dueDate', i.due_date, 'netTotal', i.net_total,
                                                           'vatTotal', i.vat_total, 'grossTotal', i.gross_total) order by i.invoice_date desc nulls last, i.id)
                         from (select * from public.invoice i
                                where i.tenant_id = v_tenant
                                  and (a ->> 'status' is null or i.status::text = a ->> 'status')
                                  and (a ->> 'from' is null or i.invoice_date >= (a ->> 'from')::date)
                                  and (a ->> 'to' is null or i.invoice_date <= (a ->> 'to')::date)
                                order by i.invoice_date desc nulls last, i.id limit 100) i), '[]'::jsonb);
    when 'scadenze' then
      a := app.connector_args(p_args, '{filter,supplierId,from,to}');
      return public.payable_list(coalesce(a ->> 'filter', 'unpaid'), (a ->> 'supplierId')::uuid, null, null, 50, (a ->> 'from')::date, (a ->> 'to')::date);
    when 'disponibilita' then
      a := app.connector_args(p_args, '{date,party}');
      if a ->> 'date' is null or a ->> 'party' is null then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
      -- The public booking page's own calculation (20261124100300), with the tenant of the call; numbers only.
      return app.reservation_slots_json(v_tenant, (a ->> 'date')::date, (a ->> 'party')::integer, clock_timestamp());
    else
      raise exception 'invalid_request' using errcode = '22023';
  end case;
end
$$;
revoke all on function app.connector_dispatch(text, jsonb) from public, anon, authenticated, service_role;

create function public.connector_read(p_tool text, p_args jsonb default '{}'::jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_begin jsonb;
  g record;
  v_token uuid := gen_random_uuid();
  v_data jsonb;
  v_state text;
begin
  -- Not a read: the booking tool has its own prepare and commit (plan §13).
  if p_tool = 'crea_prenotazione' then
    return jsonb_build_object('ok', false, 'code', 'invalid_request');
  end if;
  v_begin := public.connector_call_begin(p_tool);
  if not coalesce((v_begin ->> 'ok')::boolean, false) then
    return v_begin;
  end if;
  select * into g from app.connector_grant_live();
  if not found then
    return jsonb_build_object('ok', false, 'code', 'connector_not_granted');
  end if;
  delete from app.connector_context c where c.xid in (select c2.xid from app.connector_context c2 where c2.created_at < clock_timestamp() - interval '1 day' limit 100);
  insert into app.connector_context (xid, token, tenant_id, app_user_id, role) values (pg_current_xact_id(), v_token, g.tenant_id, g.app_user_id, g.role);
  perform set_config('app.connector_ctx', v_token::text, true);
  perform set_config('transaction_read_only', 'on', true);
  begin
    v_data := app.connector_dispatch(p_tool, p_args);
  exception when others then
    v_state := sqlstate;
  end;
  perform set_config('app.connector_ctx', '', true);
  if v_state is not null then
    return jsonb_build_object('ok', false, 'code', case
      when v_state = '42501' then 'forbidden'
      when v_state = 'P0002' then 'not_found'
      when v_state in ('22023', '22007', '22008', '22P02', '22003', 'P0001') then 'invalid_request'
      else 'internal' end);
  end if;
  return jsonb_build_object('ok', true, 'data', coalesce(v_data, 'null'::jsonb));
end
$$;
revoke all on function public.connector_read(text, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.connector_read(text, jsonb) to authenticated;
