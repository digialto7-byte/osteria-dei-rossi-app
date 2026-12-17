-- Label and comanda printing, PR 1 (docs/plans/2026-12-13-label-and-comanda-printing.md, ADR-052; founder 2026-12-13, lead OK the same day).
-- The venue prints from the phone through the OS print sheet onto one Brother QL-820NWBc (62 mm continuous roll). Three venue settings
-- and two reads, no cost anywhere:
--
--   tenant.label_length_mm   25-120, default 40: the page length of a food label (the roll is continuous, the width is always 62 mm).
--   tenant.print_scale_pct   50-200, default 100: multiplies every printed size (page and content), to correct a phone that prints off
--                            scale (the test print page has a 50 mm ruler to measure it).
--   tenant.comanda_print     default false: open the print sheet with the kitchen ticket after a send (PR 2 uses it; no toggle until then).
--   public.print_settings()  {labelLengthMm, printScalePct, comandaPrint} for any role of a tenant (the waiter needs comandaPrint in PR 2).
--                            Not in tenant_settings(): that one feeds /api/me, which phones cache under a strict schema.
--   public.set_tenant_settings(jsonb)  re-created from 20261206200400 with three more keys (labelLengthMm, printScalePct, comandaPrint): same
--                            role check first, same tenant-row lock, one audit row tenant.settings_changed with the changed keys only. Its
--                            answer adds `printing`. A number outside its range or not whole: P0001 print_setting_invalid; a wrong type: 22023.
--   public.raw_lot_label(uuid)  the decant label of a received lot: ingredient, received date, the supplier's expiry, the supplier's lot code
--                            and supplier name. Owner, admin and chef (app.require_stock_reader, first). raw_lot has no cost column;
--                            another tenant's or an unknown id: P0002 lot_not_found.

alter table public.tenant
  add column label_length_mm smallint not null default 40
    constraint tenant_label_length_mm_check check (label_length_mm between 25 and 120),
  add column print_scale_pct smallint not null default 100
    constraint tenant_print_scale_pct_check check (print_scale_pct between 50 and 200),
  add column comanda_print boolean not null default false;

create function public.print_settings() returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  t public.tenant;
begin
  v_tenant := app.tenant_id();
  if v_tenant is null then
    raise exception 'permission denied: the print settings need a signed-in user of a tenant' using errcode = '42501';
  end if;
  select x.* into t from public.tenant x where x.id = v_tenant;
  return jsonb_build_object(
    'labelLengthMm', t.label_length_mm,
    'printScalePct', t.print_scale_pct,
    'comandaPrint', t.comanda_print);
end
$$;
revoke all on function public.print_settings() from public, anon, authenticated, service_role;
grant execute on function public.print_settings() to authenticated;

-- set_tenant_settings, from 20261206200400_tenant_locale_settings.sql, with the three printing keys. Grants are kept by create or replace.
-- Errors as before, plus P0001 print_setting_invalid.
create or replace function public.set_tenant_settings(p_patch jsonb) returns jsonb
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_user uuid;
  v_key text;
  v_kind text;
  v_cat text[];
  v_err text;
  v_list text[];
  v_locale text;
  v_vat numeric[];
  v_receipt text[];
  v_payment text[];
  v_old_locale text;
  v_old_vat numeric[];
  v_old_receipt text[];
  v_old_payment text[];
  v_before jsonb := '{}'::jsonb;
  v_after jsonb := '{}'::jsonb;
  v_changed boolean := false;
  v_label_len smallint;
  v_scale smallint;
  v_comanda boolean;
  v_old_label_len smallint;
  v_old_scale smallint;
  v_old_comanda boolean;
begin
  perform app.require_menu_writer();
  v_tenant := app.tenant_id();
  v_user := app.app_user_id();
  perform app.menu_keys_ok(p_patch, array['locale', 'saleVatRates', 'receiptTypes', 'paymentTypes', 'labelLengthMm', 'printScalePct', 'comandaPrint'], null);

  -- Validate everything before the lock and before any write.
  if p_patch ? 'locale' then
    if jsonb_typeof(p_patch -> 'locale') <> 'string' then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    v_locale := p_patch ->> 'locale';
    if v_locale <> all (array['it', 'en']) then
      raise exception 'locale_invalid' using errcode = 'P0001';
    end if;
  end if;

  if p_patch ? 'saleVatRates' then
    if jsonb_typeof(p_patch -> 'saleVatRates') <> 'array' or jsonb_array_length(p_patch -> 'saleVatRates') > 20
       or exists (select 1 from jsonb_array_elements(p_patch -> 'saleVatRates') e where jsonb_typeof(e) <> 'number') then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    if jsonb_array_length(p_patch -> 'saleVatRates') = 0 then
      raise exception 'settings_list_empty' using errcode = 'P0001';
    end if;
    select array_agg((e #>> '{}')::numeric order by (e #>> '{}')::numeric) into v_vat from jsonb_array_elements(p_patch -> 'saleVatRates') e;
    if exists (select 1 from unnest(v_vat) r where r <> all (app.allowed_vat_rates()))
       or (select count(distinct r) from unnest(v_vat) r) <> cardinality(v_vat) then
      raise exception 'vat_rate_invalid' using errcode = 'P0001';
    end if;
  end if;

  foreach v_key in array array['receiptTypes', 'paymentTypes'] loop
    if p_patch ? v_key then
      v_kind := case v_key when 'receiptTypes' then 'receipt' else 'payment' end;
      v_cat := case v_key when 'receiptTypes' then app.receipt_types() else app.payment_type_codes() end;
      v_err := v_kind || '_type_invalid';
      if jsonb_typeof(p_patch -> v_key) <> 'array' or jsonb_array_length(p_patch -> v_key) > 20
         or exists (select 1 from jsonb_array_elements(p_patch -> v_key) e where jsonb_typeof(e) <> 'string') then
        raise exception 'invalid_request' using errcode = '22023';
      end if;
      if jsonb_array_length(p_patch -> v_key) = 0 then
        raise exception 'settings_list_empty' using errcode = 'P0001';
      end if;
      select array_agg(e #>> '{}' order by o) into v_list from jsonb_array_elements(p_patch -> v_key) with ordinality x (e, o);
      if exists (select 1 from unnest(v_list) c where c <> all (v_cat)) or (select count(distinct c) from unnest(v_list) c) <> cardinality(v_list) then
        raise exception '%', v_err using errcode = 'P0001';
      end if;
      if v_kind = 'receipt' then
        v_receipt := v_list;
      else
        v_payment := v_list;
      end if;
    end if;
  end loop;

  -- Printing (docs/plans/2026-12-13-label-and-comanda-printing.md): two whole numbers in their range and one boolean.
  if p_patch ? 'labelLengthMm' then
    if jsonb_typeof(p_patch -> 'labelLengthMm') <> 'number' then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    if (p_patch ->> 'labelLengthMm')::numeric <> trunc((p_patch ->> 'labelLengthMm')::numeric)
       or (p_patch ->> 'labelLengthMm')::numeric not between 25 and 120 then
      raise exception 'print_setting_invalid' using errcode = 'P0001';
    end if;
    v_label_len := (p_patch ->> 'labelLengthMm')::numeric::smallint;
  end if;
  if p_patch ? 'printScalePct' then
    if jsonb_typeof(p_patch -> 'printScalePct') <> 'number' then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    if (p_patch ->> 'printScalePct')::numeric <> trunc((p_patch ->> 'printScalePct')::numeric)
       or (p_patch ->> 'printScalePct')::numeric not between 50 and 200 then
      raise exception 'print_setting_invalid' using errcode = 'P0001';
    end if;
    v_scale := (p_patch ->> 'printScalePct')::numeric::smallint;
  end if;
  if p_patch ? 'comandaPrint' then
    if jsonb_typeof(p_patch -> 'comandaPrint') <> 'boolean' then
      raise exception 'invalid_request' using errcode = '22023';
    end if;
    v_comanda := (p_patch ->> 'comandaPrint')::boolean;
  end if;

  -- One writer per tenant, and the lock the sale VAT trigger waits on (Q-c). FOR NO KEY UPDATE, so foreign-key checks against the tenant row do not wait, and as its
  -- own statement: what follows reads with a fresh snapshot.
  perform 1 from public.tenant t where t.id = v_tenant for no key update;
  select t.default_locale, t.label_length_mm, t.print_scale_pct, t.comanda_print
    into v_old_locale, v_old_label_len, v_old_scale, v_old_comanda
    from public.tenant t where t.id = v_tenant;
  v_old_vat := app.sale_vat_rates(v_tenant);
  v_old_receipt := app.tenant_receipt_types(v_tenant);
  v_old_payment := app.tenant_payment_types(v_tenant);

  if v_locale is not null and v_locale is distinct from v_old_locale then
    update public.tenant set default_locale = v_locale where id = v_tenant;
    v_before := v_before || jsonb_build_object('default_locale', v_old_locale);
    v_after := v_after || jsonb_build_object('default_locale', v_locale);
    v_changed := true;
  end if;

  if v_vat is not null and v_vat is distinct from v_old_vat then
    insert into public.tenant_vat_rate as r (tenant_id, rate, is_active, updated_by)
      select v_tenant, s.rate, s.rate = any (v_vat), v_user from unnest(app.allowed_vat_rates()) s (rate)
    on conflict (tenant_id, rate) do update
      set is_active = excluded.is_active, updated_at = now(), updated_by = excluded.updated_by
      where r.is_active is distinct from excluded.is_active;
    v_before := v_before || jsonb_build_object('sale_vat_rates', to_jsonb(v_old_vat));
    v_after := v_after || jsonb_build_object('sale_vat_rates', to_jsonb(app.sale_vat_rates(v_tenant)));
    v_changed := true;
  end if;

  if v_receipt is not null and v_receipt is distinct from v_old_receipt then
    insert into public.tenant_close_code as c (tenant_id, kind, code, position, is_active, updated_by)
      select v_tenant, 'receipt', k.code, coalesce(array_position(v_receipt, k.code), k.ord)::smallint, k.code = any (v_receipt), v_user
        from unnest(app.receipt_types()) with ordinality k (code, ord)
    on conflict (tenant_id, kind, code) do update
      set is_active = excluded.is_active, position = case when excluded.is_active then excluded.position else c.position end, updated_at = now(), updated_by = excluded.updated_by
      where c.is_active is distinct from excluded.is_active or (excluded.is_active and c.position <> excluded.position);
    v_before := v_before || jsonb_build_object('receipt_types', to_jsonb(v_old_receipt));
    v_after := v_after || jsonb_build_object('receipt_types', to_jsonb(v_receipt));
    v_changed := true;
  end if;

  if v_payment is not null and v_payment is distinct from v_old_payment then
    insert into public.tenant_close_code as c (tenant_id, kind, code, position, is_active, updated_by)
      select v_tenant, 'payment', k.code, coalesce(array_position(v_payment, k.code), k.ord)::smallint, k.code = any (v_payment), v_user
        from unnest(app.payment_type_codes()) with ordinality k (code, ord)
    on conflict (tenant_id, kind, code) do update
      set is_active = excluded.is_active, position = case when excluded.is_active then excluded.position else c.position end, updated_at = now(), updated_by = excluded.updated_by
      where c.is_active is distinct from excluded.is_active or (excluded.is_active and c.position <> excluded.position);
    v_before := v_before || jsonb_build_object('payment_types', to_jsonb(v_old_payment));
    v_after := v_after || jsonb_build_object('payment_types', to_jsonb(v_payment));
    v_changed := true;
  end if;

  if v_label_len is not null and v_label_len is distinct from v_old_label_len then
    update public.tenant set label_length_mm = v_label_len where id = v_tenant;
    v_before := v_before || jsonb_build_object('label_length_mm', v_old_label_len);
    v_after := v_after || jsonb_build_object('label_length_mm', v_label_len);
    v_changed := true;
  end if;

  if v_scale is not null and v_scale is distinct from v_old_scale then
    update public.tenant set print_scale_pct = v_scale where id = v_tenant;
    v_before := v_before || jsonb_build_object('print_scale_pct', v_old_scale);
    v_after := v_after || jsonb_build_object('print_scale_pct', v_scale);
    v_changed := true;
  end if;

  if v_comanda is not null and v_comanda is distinct from v_old_comanda then
    update public.tenant set comanda_print = v_comanda where id = v_tenant;
    v_before := v_before || jsonb_build_object('comanda_print', v_old_comanda);
    v_after := v_after || jsonb_build_object('comanda_print', v_comanda);
    v_changed := true;
  end if;

  if v_changed then
    insert into public.audit_event (tenant_id, entity_type, entity_id, action, before, after, created_by)
      values (v_tenant, 'tenant', v_tenant, 'tenant.settings_changed', v_before, v_after, v_user);
  end if;
  return jsonb_build_object('changed', v_changed,
    'settings', public.tenant_settings() || jsonb_build_object('saleVatRates', to_jsonb(app.sale_vat_rates(v_tenant)), 'printing', public.print_settings()));
end
$$;

create function public.raw_lot_label(p_lot uuid) returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_label jsonb;
begin
  perform app.require_stock_reader();
  v_tenant := app.tenant_id();
  select jsonb_build_object('rawLotId', l.id, 'ingredientId', l.ingredient_id, 'ingredientName', i.name,
           'receivedOn', l.received_on, 'expiry', l.expiry, 'supplierLotCode', l.lot_code, 'supplierName', s.name)
    into v_label
    from public.raw_lot l
    join public.ingredient i on i.tenant_id = l.tenant_id and i.id = l.ingredient_id
    join public.supplier s on s.tenant_id = l.tenant_id and s.id = l.supplier_id
   where l.tenant_id = v_tenant and l.id = p_lot;
  if v_label is null then
    raise exception 'lot_not_found' using errcode = 'P0002';
  end if;
  return v_label;
end
$$;
revoke all on function public.raw_lot_label(uuid) from public, anon, authenticated, service_role;
grant execute on function public.raw_lot_label(uuid) to authenticated;
