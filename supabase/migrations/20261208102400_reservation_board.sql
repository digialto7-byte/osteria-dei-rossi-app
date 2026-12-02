-- Prenotazioni board (founder 2026-12-02): the room's tables and groups for the board view, for every role that can open Prenotazioni (owner, admin, waiter).
-- Names, positions and group membership only: no seats, no booking settings (public.table_booking stays owner and admin).
--
--   public.reservation_board   app.require_table_operator() first (the gate of public.reservations_day: owner, admin, waiter; 42501 otherwise, and for a
--                              session the P2-1 gate holds at aal1), tenant from the session; {tables: [{id, name, position}], groups: [{id, name, tableIds}]}, the
--                              active ones only; executable by `authenticated` only, nothing for anon.

create function public.reservation_board() returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  perform app.require_table_operator();
  v_tenant := app.tenant_id();
  return jsonb_build_object(
    'tables', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'position', t.position)
                                         order by t.position, t.name collate "C", t.id)
                          from public.dining_table t
                         where t.tenant_id = v_tenant and t.is_active), '[]'::jsonb),
    'groups', coalesce((select jsonb_agg(jsonb_build_object(
                                  'id', g.id, 'name', g.name,
                                  'tableIds', coalesce((select jsonb_agg(m.dining_table_id order by m.dining_table_id)
                                                          from public.table_group_member m
                                                          join public.dining_table t on t.tenant_id = m.tenant_id and t.id = m.dining_table_id and t.is_active
                                                         where m.tenant_id = g.tenant_id and m.table_group_id = g.id), '[]'::jsonb))
                                order by g.name collate "C", g.id)
                          from public.table_group g
                         where g.tenant_id = v_tenant and g.is_active), '[]'::jsonb));
end
$$;

revoke all on function public.reservation_board() from public, anon, service_role;
grant execute on function public.reservation_board() to authenticated;
