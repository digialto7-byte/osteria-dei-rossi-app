-- MCP connector PR 2, step 8 (docs/plans/2026-11-29-mcp-connector.md §5.2 and §5.3; founder F3 and F5; lead L5 and L6): the call log and the rate limits.
--   app.connector_tools()             the tool names a call may name (plan §4.2 and §13.1); PR 3 maps each to its read.
--   app.connector_call                one row per call, refusals included: tenant, login, grant, tool, outcome (ok | refused:<code>), time. No tool input is
--                                     ever stored (it can hold free text). Append-only; RLS on and closed to every API role; read through connector_calls.
--   public.connector_call_begin(tool) the first statement of every tool call (and the only connector POST besides the booking commit that may write,
--                                     plan §13.2). For a connector token, in one transaction: the tool, the grant, the switch, the role and the second
--                                     factor (app.connector_grant_live, ADR-050 addendum), then the limits under a lock per tenant: 20 calls a minute per
--                                     grant (refusals counted), 300 an hour and 2,000 a day per tenant (ok calls only). Refusals are returned as
--                                     {"ok": false, "code": …}, never raised, so their log row commits. ok: {"ok": true, tenantId, role, grantId, expiresAt}.
--   public.connector_calls(limit)     owner or admin: the tenant's last calls (newest first, at most 200) for Impostazioni.
--                                     A demo reset deletes the tenant's grants, and their calls go with them (on delete cascade; the guard lets only a
--                                     sanctioned purge through, as app.append_only does).
--   app.purge_auth_data               20261208101200's body plus one delete: calls older than 13 months (F5), inside the existing auth-purge job. No new cron
--                                     job; name, signature, grants and job name unchanged. The log's guard lets only that delete through (app.auth_purge).

create function app.connector_tools() returns text[] language sql immutable set search_path = '' as $$
  select array['costi_contesto', 'oggi_riepilogo', 'kpi_periodo', 'prenotazioni_coperti', 'vendite_articoli', 'lista_spinta', 'magazzino',
               'costi_piatti', 'costi_ingredienti', 'fornitori', 'estratto_fornitore', 'fatture', 'scadenze', 'disponibilita', 'crea_prenotazione']
$$;
create function app.connector_limits() returns jsonb language sql immutable set search_path = '' as $$
  select '{"grantPerMinute": 20, "tenantPerHour": 300, "tenantPerDay": 2000}'::jsonb
$$;
revoke all on function app.connector_tools(), app.connector_limits() from public, anon, authenticated, service_role;

create table app.connector_call (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenant (id),
  auth_id uuid not null,
  grant_id uuid not null references public.connector_grant (id) on delete cascade,
  tool text not null constraint connector_call_tool_check check (length(tool) between 1 and 64),
  outcome text not null constraint connector_call_outcome_check check (outcome = 'ok' or outcome like 'refused:%'),
  created_at timestamptz not null default clock_timestamp()
);
create index connector_call_grant_idx on app.connector_call (grant_id, created_at desc);
create index connector_call_tenant_idx on app.connector_call (tenant_id, created_at desc);

create function app.connector_call_guard() returns trigger
  language plpgsql
  set search_path = ''
as $$
begin
  if tg_op = 'DELETE' and coalesce(current_setting('app.auth_purge', true), '') = 'on'
     and old.created_at < clock_timestamp() - interval '13 months' then
    return old;
  end if;
  -- The demo reset (ADR-018) deletes the tenant's grants; their calls go with them by the cascade, as app.append_only allows it for the listed tables.
  if tg_op = 'DELETE' and coalesce(current_setting('app.demo_purge', true), '') <> '' and app.demo_purge_allows(old.tenant_id) then
    return old;
  end if;
  raise exception 'append_only' using errcode = 'P0001';
end
$$;
revoke all on function app.connector_call_guard() from public, anon, authenticated, service_role;
create trigger connector_call_append_only
  before update or delete on app.connector_call
  for each row execute function app.connector_call_guard();
create trigger connector_call_no_truncate
  before truncate on app.connector_call
  for each statement execute function app.append_only_truncate();
alter table app.connector_call enable row level security;
revoke all on app.connector_call from public, anon, authenticated, service_role;

create function public.connector_call_begin(p_tool text) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  g record;
  latest record;
  v_code text;
  v_limits jsonb := app.connector_limits();
begin
  if not app.is_connector() then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  select * into g from app.connector_grant_live();
  if not found then
    -- Why not, for the error the route maps (no row is logged without a grant: a log row needs its tenant and grant).
    select c.id, c.tenant_id, c.revoked_at, c.expires_at into latest from public.connector_grant c
     where c.auth_id = auth.uid() and c.client_id = auth.jwt() ->> 'client_id' order by c.granted_at desc limit 1;
    v_code := case
      when latest.id is null or latest.revoked_at is not null then 'connector_not_granted'
      when not app.connector_enabled(latest.tenant_id) then 'connector_disabled'
      when latest.expires_at <= clock_timestamp() then 'connector_grant_expired'
      else 'connector_not_granted' end;
    return jsonb_build_object('ok', false, 'code', v_code);
  end if;

  perform pg_advisory_xact_lock(hashtextextended('connector-call:' || g.tenant_id::text, 0));
  if nullif(p_tool, '') is null or not (p_tool = any (app.connector_tools())) then
    v_code := 'invalid_request';
  elsif (select count(*) from app.connector_call c where c.grant_id = g.grant_id and c.created_at > clock_timestamp() - interval '1 minute')
        >= (v_limits ->> 'grantPerMinute')::int
     or (select count(*) from app.connector_call c where c.tenant_id = g.tenant_id and c.outcome = 'ok' and c.created_at > clock_timestamp() - interval '1 hour')
        >= (v_limits ->> 'tenantPerHour')::int
     or (select count(*) from app.connector_call c where c.tenant_id = g.tenant_id and c.outcome = 'ok' and c.created_at > clock_timestamp() - interval '1 day')
        >= (v_limits ->> 'tenantPerDay')::int then
    v_code := 'rate_limited';
  end if;

  insert into app.connector_call (tenant_id, auth_id, grant_id, tool, outcome)
    values (g.tenant_id, auth.uid(), g.grant_id, left(coalesce(nullif(p_tool, ''), '(none)'), 64), coalesce('refused:' || v_code, 'ok'));
  if v_code is not null then
    return jsonb_build_object('ok', false, 'code', v_code);
  end if;
  return jsonb_build_object('ok', true, 'tenantId', g.tenant_id, 'role', g.role, 'grantId', g.grant_id, 'expiresAt', g.expires_at);
end
$$;
revoke all on function public.connector_call_begin(text) from public, anon, authenticated, service_role;
grant execute on function public.connector_call_begin(text) to authenticated;

create function public.connector_calls(p_limit integer default 50) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
begin
  if coalesce((select app.role())::text, '') not in ('owner', 'admin') then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('tool', x.tool, 'outcome', x.outcome, 'at', x.created_at, 'userName', x.display_name) order by x.created_at desc, x.id desc)
      from (select c.id, c.tool, c.outcome, c.created_at, u.display_name
              from app.connector_call c
              join public.connector_grant g on g.id = c.grant_id
              join public.app_user u on u.id = g.app_user_id
             where c.tenant_id = app.tenant_id()
             order by c.created_at desc, c.id desc
             limit least(greatest(coalesce(p_limit, 50), 1), 200)) x), '[]'::jsonb);
end
$$;
revoke all on function public.connector_calls(integer) from public, anon, authenticated, service_role;
grant execute on function public.connector_calls(integer) to authenticated;

-- The auth purge (20261208101200_console_session_purge.sql) with one more delete.
create or replace function app.purge_auth_data(p_at timestamptz default now()) returns integer
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_run bigint := app.job_run_begin('auth-purge');
  v_n integer := 0;
  v_part integer;
begin
  begin
    perform set_config('app.auth_purge', 'on', true);

    -- Every outcome, pending included: an attempt that never finished (a crashed request) is personal data
    -- like the rest and would otherwise be kept for ever (project Q14).
    delete from public.auth_attempt a
     where a.started_at < p_at - interval '30 days';
    get diagnostics v_part = row_count;
    v_n := v_n + v_part;

    delete from public.staff_session s
     where coalesce(s.ended_at, s.ends_at) < p_at - interval '30 days';
    get diagnostics v_part = row_count;
    v_n := v_n + v_part;

    delete from public.device_enrolment e
     where e.used_at is null and e.expires_at < p_at - interval '30 days';
    get diagnostics v_part = row_count;
    v_n := v_n + v_part;

    delete from app.enrol_failure f where f.at < p_at - interval '1 day';
    get diagnostics v_part = row_count;
    v_n := v_n + v_part;

    -- SP2: selections of dead sessions.
    delete from app.session_tenant s where s.selected_at < p_at - interval '31 days';
    get diagnostics v_part = row_count;
    v_n := v_n + v_part;

    -- SP3: console rows of dead sessions (the same 31 days as the selections).
    delete from platform.console_session c where c.selected_at < p_at - interval '31 days';
    get diagnostics v_part = row_count;
    v_n := v_n + v_part;

    -- MCP connector (PR 2, step 8; founder F5, lead L6): the connector call log is kept 13 months.
    delete from app.connector_call c where c.created_at < least(p_at, clock_timestamp()) - interval '13 months';
    get diagnostics v_part = row_count;
    v_n := v_n + v_part;

    perform set_config('app.auth_purge', '', true);
  exception when others then
    -- The block's deletes are rolled back; the run is recorded as failed (a code, never a message).
    perform set_config('app.auth_purge', '', true);
    raise warning 'auth purge failed: %', sqlstate;
    perform app.job_run_end(v_run, false, 'purge_failed', 0);
    return 0;
  end;

  perform app.job_run_end(v_run, true, null, v_n);
  return v_n;
end
$$;
