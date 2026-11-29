-- MCP connector PR 2, step 6 (docs/plans/2026-11-29-mcp-connector.md §2.4; ADR-050 addendum "L2 revised"; lead decision L7): the hook's connector branch.
-- Same signature, owner, grants, stable and search_path = '' (create or replace keeps them). Order: the strip (M11's text, unchanged), then the NEW connector
-- block, then the PIN branch, the console block and SP2's e-mail branches E1 to E4, each byte for byte as in 20261208101000_hook_console_mode.sql
-- (tests/config/sp3-hook-branches.test.ts and sp2-hook-pin-branch.test.ts compare the source text). An event without client_id gets exactly the claims it
-- got before (pgTAP 003, 085, 340, 431, 441 §4 and 445 unchanged). The connector block reads no table, so supabase_auth_admin needs no new grant.

create or replace function app.custom_access_token_hook(event jsonb) returns jsonb
  language plpgsql stable
  set search_path = ''
as $$
declare
  -- Incoming tenant, role, login and session_state claims are never trusted.
  claims jsonb := coalesce(event -> 'claims', '{}'::jsonb)
                  - 'tenant_id' - 'app_role' - 'login' - 'session_state';
  member record;
  pin_user record;
  selected uuid;
  active_count integer;
begin
  -- MCP connector (PR 2, step 6; ADR-050 addendum "L2 revised", lead V5 2026-11-29): a token issued to an OAuth client (Claude) carries client_id, inside
  -- claims on issue and on refresh (local run of the PR 0 spike), or at the top level of the event. It is a connector token: the incoming claims, stripped
  -- as above, plus connector = true, and never a tenant, role or login claim, so app.tenant_id(), app.role() and every policy deny it. Its venue comes only
  -- from the grant, inside the connector RPCs. This block reads no table and comes before the PIN branch, so a PIN account never gets PIN claims here.
  if (event -> 'claims') ? 'client_id' or nullif(event ->> 'client_id', '') is not null then
    claims := claims || jsonb_build_object('connector', true);
    if claims ->> 'role' = 'platform_staff' then
      claims := jsonb_set(claims, '{role}', to_jsonb('authenticated'::text));
    end if;
    return jsonb_set(event, '{claims}', claims);
  end if;

  select u.id, u.tenant_id, u.role
    into pin_user
    from public.app_user u
   where u.auth_id = (event ->> 'user_id')::uuid
     and u.login_method = 'pin';

  if found then
    begin
      if (event ->> 'authentication_method' = 'password'
          and app.pin_sign_in_allowed(pin_user.id, clock_timestamp()))
         or (event ->> 'authentication_method' = 'token_refresh'
             and app.staff_session_open(nullif(event -> 'claims' ->> 'session_id', '')::uuid, pin_user.id,
                                        clock_timestamp())) then
        claims := claims || jsonb_build_object('tenant_id', pin_user.tenant_id, 'app_role', pin_user.role,
                                               'login', 'pin');
      else
        claims := claims || jsonb_build_object('session_state', 'ended');
      end if;
    exception when others then
      claims := (coalesce(event -> 'claims', '{}'::jsonb)
                 - 'tenant_id' - 'app_role' - 'login' - 'session_state')
                || jsonb_build_object('session_state', 'ended');
    end;
    return jsonb_set(event, '{claims}', claims);
  end if;

  -- SP3 step 14: console mode. A console row of this session for this user, who is the active platform admin, gives role = platform_staff and no tenant claim.
  -- Only select_console writes such a row, after a verified factor at aal2. Any error (a malformed session id, an unreadable table) falls through.
  begin
    if exists (select 1
                 from platform.console_session c
                 join platform.staff s on s.auth_id = c.auth_id
                where c.session_id = (event -> 'claims' ->> 'session_id')::uuid
                  and c.auth_id = (event ->> 'user_id')::uuid
                  and s.role = 'platform_admin'
                  and s.is_active) then
      return jsonb_set(event, '{claims}', jsonb_set(claims, '{role}', to_jsonb('platform_staff'::text)));
    end if;
  exception when others then
    null;
  end;
  -- A stale incoming platform_staff role is never trusted outside console mode.
  if claims ->> 'role' = 'platform_staff' then
    claims := jsonb_set(claims, '{role}', to_jsonb('authenticated'::text));
  end if;

  -- Email accounts (SP2). E1: this session's selection, if any; any error (a malformed session id, an unreadable table) counts as none.
  begin
    select s.tenant_id
      into selected
      from app.session_tenant s
     where s.session_id = (event -> 'claims' ->> 'session_id')::uuid
       and s.auth_id = (event ->> 'user_id')::uuid;
  exception when others then
    selected := null;
  end;

  -- E2: a selection of an active membership wins.
  if selected is not null then
    select u.tenant_id, u.role
      into member
      from public.app_user u
     where u.auth_id = (event ->> 'user_id')::uuid
       and u.tenant_id = selected
       and u.is_active;
    if found then
      return jsonb_set(event, '{claims}', claims || jsonb_build_object('tenant_id', member.tenant_id, 'app_role', member.role));
    end if;
  end if;

  -- E3: otherwise exactly one active membership gives that tenant (today's behaviour). E4: none, or several: no tenant claim.
  select count(*), min(u.tenant_id::text)::uuid
    into active_count, selected
    from public.app_user u
   where u.auth_id = (event ->> 'user_id')::uuid
     and u.is_active;
  if active_count = 1 then
    select u.tenant_id, u.role
      into member
      from public.app_user u
     where u.auth_id = (event ->> 'user_id')::uuid
       and u.tenant_id = selected
       and u.is_active;
    claims := claims || jsonb_build_object('tenant_id', member.tenant_id, 'app_role', member.role);
  end if;

  return jsonb_set(event, '{claims}', claims);
end
$$;
