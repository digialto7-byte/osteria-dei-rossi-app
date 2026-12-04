-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1, §3 point 1, ADR-039): reservations, weight_sales and push_forecast.
-- Re-creates the staff reservation, weight-sale and push procedures (erase_reservation_contact stays ungated: a guest can always have their contact erased) with ONE added line each,
-- `perform app.require_feature('<key>', '<procedure>');` right after the existing role check. Every body is copied unchanged from the newest
-- migration that defines it (named in the comment above each); grants are kept by create or replace.

-- accept_reservation (reservations), from 20261124100500_reservation_staff.sql.
create or replace function public.accept_reservation(p_id uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_day_closer();
  perform app.require_feature('reservations', 'accept_reservation');
  return app.accept_reservation_at(app.tenant_id(), app.app_user_id(), app.role()::text, p_id, p_body, clock_timestamp());
end
$$;

-- assign_reservation_tables (reservations), from 20261124100500_reservation_staff.sql.
create or replace function public.assign_reservation_tables(p_id uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_day_closer();
  perform app.require_feature('reservations', 'assign_reservation_tables');
  return app.assign_reservation_tables_at(app.tenant_id(), app.app_user_id(), app.role()::text, p_id, p_body, clock_timestamp());
end
$$;

-- create_staff_reservation (reservations), from 20261124100550_reservation_staff_create.sql.
create or replace function public.create_staff_reservation(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_table_operator();
  perform app.require_feature('reservations', 'create_staff_reservation');
  return app.create_staff_reservation_at(app.tenant_id(), app.app_user_id(), app.role()::text, p_body, clock_timestamp());
end
$$;

-- decline_reservation (reservations), from 20261124100500_reservation_staff.sql.
create or replace function public.decline_reservation(p_id uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_day_closer();
  perform app.require_feature('reservations', 'decline_reservation');
  return app.decline_reservation_at(app.tenant_id(), app.app_user_id(), app.role()::text, p_id, p_body, clock_timestamp());
end
$$;

-- mark_reservation (reservations), from 20261124100500_reservation_staff.sql.
create or replace function public.mark_reservation(p_id uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_table_operator();
  perform app.require_feature('reservations', 'mark_reservation');
  return app.mark_reservation_at(app.tenant_id(), app.app_user_id(), app.role()::text, p_id, p_body, clock_timestamp());
end
$$;

-- move_reservation (reservations), from 20261124100500_reservation_staff.sql.
create or replace function public.move_reservation(p_id uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_day_closer();
  perform app.require_feature('reservations', 'move_reservation');
  return app.move_reservation_at(app.tenant_id(), app.app_user_id(), app.role()::text, p_id, p_body, clock_timestamp());
end
$$;

-- seat_reservation (reservations), from 20261124100500_reservation_staff.sql.
create or replace function public.seat_reservation(p_id uuid, p_session uuid) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_table_operator();
  perform app.require_feature('reservations', 'seat_reservation');
  return app.seat_reservation_at(app.tenant_id(), app.app_user_id(), app.role()::text, p_id, p_session, clock_timestamp());
end
$$;

-- set_reservation_settings (reservations), from 20261124100200_reservation_settings.sql.
create or replace function public.set_reservation_settings(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_day_closer();
  perform app.require_feature('reservations', 'set_reservation_settings');
  return app.set_reservation_settings_at(app.tenant_id(), app.app_user_id(), p_body, null);
end
$$;

-- set_table_booking (reservations), from 20261124100200_reservation_settings.sql.
create or replace function public.set_table_booking(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_day_closer();
  perform app.require_feature('reservations', 'set_table_booking');
  return app.set_table_booking_at(app.tenant_id(), app.app_user_id(), p_body);
end
$$;

-- split_reservation_tables (reservations), from 20261124100650_reservation_joined_tables.sql.
create or replace function public.split_reservation_tables(p_reservation uuid, p_tables uuid[] default null) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_table_operator();
  perform app.require_feature('reservations', 'split_reservation_tables');
  return app.split_reservation_tables_at(app.tenant_id(), app.app_user_id(), app.role()::text, p_reservation, p_tables, clock_timestamp());
end
$$;

-- set_weight_settings (weight_sales), from 20261130100100_weight_menu.sql.
create or replace function public.set_weight_settings(p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_raw numeric;
  v_new integer;
  v_min integer;
  v_max integer;
  s public.sale_settings;
  v_found boolean;
  v_id uuid;
begin
  perform app.require_menu_writer();
  perform app.require_feature('weight_sales', 'set_weight_settings');
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.menu_keys_ok(p_body, array['weightMaxG'], array['weightMaxG']);
  select b.min_g, b.max_g into v_min, v_max from app.weight_max_setting_bounds() b;

  if jsonb_typeof(p_body -> 'weightMaxG') = 'number' then
    v_raw := (p_body ->> 'weightMaxG')::numeric;
    if v_raw <> trunc(v_raw) or v_raw < v_min or v_raw > v_max or v_raw % 10 <> 0 then
      raise exception 'weight_max_invalid' using errcode = 'P0001';
    end if;
    v_new := v_raw::integer;
  elsif jsonb_typeof(p_body -> 'weightMaxG') <> 'null' then
    raise exception 'invalid_request' using errcode = '22023';
  end if;

  -- One writer per tenant at a time: the settings row may not exist yet, so the tenant row is the lock (as set_sale_settings).
  perform 1 from public.tenant t where t.id = v_tenant for no key update;
  select x.* into s from public.sale_settings x where x.tenant_id = v_tenant;
  v_found := found;
  if (not v_found and v_new is null) or (v_found and s.weight_max_g is not distinct from v_new) then
    return jsonb_build_object('changed', false, 'weightMaxG', app.weight_max_g(v_tenant));
  end if;

  if v_found then
    update public.sale_settings
       set weight_max_g = v_new, updated_at = now(), updated_by = v_user
     where tenant_id = v_tenant
     returning id into v_id;
  else
    insert into public.sale_settings (tenant_id, weight_max_g, created_by, updated_by)
      values (v_tenant, v_new, v_user, v_user)
      returning id into v_id;
  end if;
  insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
    values (v_tenant, 'sale_settings', v_id, 'sale_settings.changed',
      jsonb_build_object('weight_max_g', s.weight_max_g), jsonb_build_object('weight_max_g', v_new), v_user);
  return jsonb_build_object('changed', true, 'weightMaxG', app.weight_max_g(v_tenant));
end
$$;

-- push_menu_item (push_forecast), from 20261114100200_push_menu_item.sql.
create or replace function public.push_menu_item(p_item uuid, p_body jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  perform app.require_menu_writer();
  perform app.require_feature('push_forecast', 'push_menu_item');
  return app.push_menu_item_at(app.tenant_id(), app.app_user_id(), p_item, p_body, clock_timestamp());
end
$$;
