-- Comanda printing, PR 2 (docs/plans/2026-12-13-label-and-comanda-printing.md §6, ADR-052; lead go 2026-12-17): the read of the kitchen tickets that
-- hold given order lines, for the printed comanda (after a send on the phone that sent it, and «Ristampa»).
--
--   public.comanda_tickets(uuid[])  {tickets: [...]}: the active and closed tickets of app.kitchen_ticket_rows (the kitchen screen's own builder, so the
--                                   printed ticket is exactly what the kitchen sees: same lines, quantities, weights, notes, shared and void marks; no
--                                   second formula) that contain at least one of the given lines, in ticket order. 1 to 50 ids, else 22023.
--                                   A held line (uscita >= 2 not called) is in no ticket yet, so it returns nothing until «Via la n».
--   Roles (checked first, before any read): owner, admin and chef read any ticket; a waiter only the tickets holding a line they sent (order_line.fired_by; a called uscita can hold several waiters' lines) or whose uscita
--   they called (uscita_call.called_by). A waiter who asks only for other people's tickets gets 42501; mixed, only their own come back.
--   No euro value: the ticket shape is the kitchen's (pgTAP 059's chef regex already covers it).

create function public.comanda_tickets(p_line_ids uuid[]) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_role text;
  v_tenant uuid;
  v_user uuid;
  v_board jsonb;
  v_found jsonb;
  v_kept jsonb;
begin
  v_role := app.role()::text;
  if v_role is null or v_role not in ('owner', 'admin', 'chef', 'waiter') then
    raise exception 'permission denied: the comanda needs a member of the venue' using errcode = '42501';
  end if;
  if p_line_ids is null or cardinality(p_line_ids) < 1 or cardinality(p_line_ids) > 50 or array_position(p_line_ids, null) is not null then
    raise exception 'invalid_request' using errcode = '22023';
  end if;
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();

  -- clock_timestamp(), as public.kitchen_tickets: a fire earlier in the same transaction is already a ticket.
  v_board := app.kitchen_ticket_rows(v_tenant, clock_timestamp());
  select coalesce(jsonb_agg(t.tj order by t.ord), '[]'::jsonb) into v_found
    from (select x.tj, x.ord
            from jsonb_array_elements((v_board -> 'tickets') || (v_board -> 'closedTickets')) with ordinality x (tj, ord)
           where exists (select 1 from jsonb_array_elements(x.tj -> 'lines') l where (l ->> 'id')::uuid = any (p_line_ids))) t;

  if v_role <> 'waiter' then
    return jsonb_build_object('tickets', v_found);
  end if;

  select coalesce(jsonb_agg(f.tj order by f.ord), '[]'::jsonb) into v_kept
    from jsonb_array_elements(v_found) with ordinality f (tj, ord)
   where exists (select 1 from jsonb_array_elements(f.tj -> 'lines') l
                   join public.order_line o on o.tenant_id = v_tenant and o.id = (l ->> 'id')::uuid
                  where o.fired_by = v_user)
      or ((f.tj ->> 'uscita')::int >= 2
          and exists (select 1 from public.uscita_call c
                       where c.tenant_id = v_tenant and c.table_session_id = (f.tj ->> 'sessionId')::uuid
                         and c.uscita = (f.tj ->> 'uscita')::smallint and c.called_by = v_user));
  if jsonb_array_length(v_found) > 0 and jsonb_array_length(v_kept) = 0 then
    raise exception 'permission denied: a waiter prints only their own comande' using errcode = '42501';
  end if;
  return jsonb_build_object('tickets', v_kept);
end
$$;
revoke all on function public.comanda_tickets(uuid[]) from public, anon, authenticated, service_role;
grant execute on function public.comanda_tickets(uuid[]) to authenticated;
