-- Costi fissi = Centri di costo (founder decision 2026-12-03; replaces the six categories of 2026-12-02,
-- 20261209100100_invoice_fixed_cost.sql).
--
--  * cost_centre gets counts_as_fixed (default true): owner and admin toggle it with the existing PATCH.
--  * A month's fixed cost per centre = Σ net of the live non-stock lines (not split, not superseded, net of the
--    credited quantity) of the APPROVED invoices whose invoice_date falls in that month, for the centres that
--    count as fixed. Mixed invoices count their non-stock lines too; their stock lines stay food cost. There is
--    no manual linking step any more.
--  * The typed figures of fixed_cost_period (rent, utilities, labour, the newest in force) still add to the
--    total, as their own rows.
--  * app.fixed_cost_at and public.fixed_cost_months read the new source; with no approved non-stock line their
--    results equal the typed-only results.
--  * The manual link is retired: public.invoice_fixed_cost and public.set_invoice_fixed_cost and the app
--    helpers only they (and the old sources) used are dropped. The table invoice_fixed_cost_link and the enum
--    fixed_cost_category stay (append-only history) and stay in the demo purge list.

-- 1. The switch on the centre.
alter table public.cost_centre add column counts_as_fixed boolean not null default true;
comment on column public.cost_centre.counts_as_fixed is
  'True: the non-stock lines booked here are fixed costs of their invoice month (founder 2026-12-03)';
grant update (counts_as_fixed) on public.cost_centre to authenticated;

-- 2. Retire the manual link.
drop function public.set_invoice_fixed_cost(uuid, public.fixed_cost_category);
drop function public.invoice_fixed_cost(uuid);
drop function app.invoice_fixed_cost_block(public.invoice);
comment on table public.invoice_fixed_cost_link is
  'Retired 2026-12-03 (fixed costs now come from the cost centres): append-only history, no longer written or read';
comment on type public.fixed_cost_category is
  'Retired 2026-12-03 with invoice_fixed_cost_link: kept for the history rows only';

-- 3. The new source: Σ net of the live non-stock lines of the approved invoices of a month, per centre that
-- counts as fixed. Net of credits: the credited share of the line (credit_qty of qty) is taken off.
create function app.fixed_cost_centres(p_tenant uuid, p_month date)
  returns table (cost_centre_id uuid, name text, net_eur numeric)
  language sql stable
  set search_path = ''
as $$
  select c.id, c.name,
         sum(l.line_amount - case when l.qty > 0 then l.credit_qty * l.line_amount / l.qty else 0 end)
    from public.invoice i
    join public.invoice_line l on l.tenant_id = i.tenant_id and l.invoice_id = i.id
    join public.cost_centre c on c.tenant_id = l.tenant_id and c.id = l.cost_centre_id
   where i.tenant_id = p_tenant
     and i.status = 'approved'
     and i.invoice_date >= p_month and i.invoice_date < (p_month + interval '1 month')::date
     and not l.is_stock and l.split_at is null and l.superseded_at is null
     and c.counts_as_fixed
   group by c.id, c.name
$$;

-- fixed_cost_invoices read the link ledger; nothing calls it once the two functions below are replaced.
drop function app.fixed_cost_invoices(uuid, date);
drop function app.invoice_fixed_cost_current(uuid);

revoke all on function app.fixed_cost_centres(uuid, date) from public, anon, authenticated, service_role;

-- 4. The plate allocation: the typed figures in force plus the centres of the date's month. Same output as
-- 20261209100100; with no approved non-stock line, the same as the typed-only body of 20261023110300.
create or replace function app.fixed_cost_at(p_tenant uuid, p_date date)
  returns table (period_month date, monthly_total numeric, plates_sold numeric, per_plate numeric,
                 reason text)
  language plpgsql stable
  security definer
  set search_path = ''
as $$
declare
  v_month date;
  v_typed numeric;
  v_invoices numeric;
  v_total numeric;
  v_sold numeric;
begin
  select f.month, f.rent + f.labour + f.utilities into v_month, v_typed
    from public.fixed_cost_period f
   where f.tenant_id = p_tenant and f.month <= date_trunc('month', p_date)::date
   order by f.month desc, f.created_at desc, f.id desc
   limit 1;
  select sum(x.net_eur) into v_invoices
    from app.fixed_cost_centres(p_tenant, date_trunc('month', p_date)::date) x;
  if v_month is null and v_invoices is null then
    return query select null::date, null::numeric, null::numeric, null::numeric, 'no_fixed_costs'::text;
    return;
  end if;
  v_month := coalesce(v_month, date_trunc('month', p_date)::date);
  v_total := coalesce(v_typed, 0) + coalesce(v_invoices, 0);
  v_sold := app.plates_sold(p_tenant, p_date - 30, p_date - 1);
  return query select v_month, v_total, v_sold,
    case when v_sold > 0 then v_total / v_sold end,
    case when coalesce(v_sold, 0) > 0 then null else 'no_sales' end;
end
$$;

-- 5. Per month (first days, p_from..p_to, at most 24 months), newest first:
--   { month, fromInvoicesEur, typedEur, totalEur,
--     centres: [{ costCentreId, name, netEur }] (by name; only centres with lines that month),
--     typed:   [{ kind: rent|utilities|labour, eur }] (always the three) }.
-- `create or replace` keeps the grants (owner and admin through the role check; nothing for anon).
create or replace function public.fixed_cost_months(p_from date, p_to date) returns jsonb
  language plpgsql stable
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  perform app.require_fixed_cost_reader();
  v_tenant := app.tenant_id();
  if p_from is null or p_to is null or p_from <> date_trunc('month', p_from)::date
     or p_to <> date_trunc('month', p_to)::date or p_from > p_to
     or p_to > (p_from + interval '23 months')::date then
    raise exception 'fixed_cost_range_invalid' using errcode = 'P0001';
  end if;
  return coalesce((
    select jsonb_agg(m.doc order by m.month desc)
      from (
        select mo.month, jsonb_build_object(
                 'month', mo.month,
                 'fromInvoicesEur', ce.total,
                 'typedEur', coalesce(t.rent, 0) + coalesce(t.utilities, 0) + coalesce(t.labour, 0),
                 'totalEur', ce.total + coalesce(t.rent, 0) + coalesce(t.utilities, 0) + coalesce(t.labour, 0),
                 'centres', ce.list,
                 'typed', jsonb_build_array(
                   jsonb_build_object('kind', 'rent', 'eur', coalesce(t.rent, 0)),
                   jsonb_build_object('kind', 'utilities', 'eur', coalesce(t.utilities, 0)),
                   jsonb_build_object('kind', 'labour', 'eur', coalesce(t.labour, 0)))) as doc
          from generate_series(p_from, p_to, interval '1 month') g (d)
          cross join lateral (select g.d::date as month) mo
          left join lateral (
            select f.rent, f.labour, f.utilities
              from public.fixed_cost_period f
             where f.tenant_id = v_tenant and f.month <= mo.month
             order by f.month desc, f.created_at desc, f.id desc
             limit 1) t on true
          cross join lateral (
            select coalesce(sum(round(x.net_eur, 2)), 0) as total,
                   coalesce(jsonb_agg(jsonb_build_object('costCentreId', x.cost_centre_id, 'name', x.name,
                              'netEur', round(x.net_eur, 2)) order by x.name, x.cost_centre_id),
                            '[]'::jsonb) as list
              from app.fixed_cost_centres(v_tenant, mo.month) x) ce) m), '[]'::jsonb);
end
$$;

-- 6. Home «Notifiche» for the admin too (founder 2026-12-03, Home redesign): the admin reads and acknowledges the tenant's alerts
-- like the owner (this widens the owner-is-the-recipient rule of 20261022150100); the chef keeps the kitchen, cost-free ones; the
-- waiter stays without rows. app.alert_kind's audiences are unchanged (the admin reads through the owner's rows).
drop policy alert_select on public.alert;
create policy alert_select on public.alert
  for select to authenticated
  using (
    tenant_id = (select app.tenant_id())
    and (
      (select app.role()) in ('owner', 'admin')
      or ((select app.role()) = 'chef'
          and 'chef'::public.app_role = any (audience_roles)
          and not cost_bearing)
    )
  );

-- Main's newest body (20261209100800_entitlements_gate_alerts.sql, with the require_feature line); changed only where marked 20261209101900. `create or replace` keeps the grants; the role check stays first.
create or replace function public.acknowledge_alert(p_alert uuid) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.alert;
  v_role public.app_role := (select app.role());
begin
  -- 20261209101900: the admin too.
  if coalesce(v_role::text, '') not in ('owner', 'admin', 'chef') then
    raise exception 'insufficient_privilege' using errcode = '42501';
  end if;
  perform app.require_feature('alerts', 'acknowledge_alert');

  -- FOR UPDATE: two taps at once queue; the second then sees the first's acknowledgement.
  select * into v
    from public.alert a
   where a.id = p_alert
     and a.tenant_id = (select app.tenant_id())
     -- 20261209101900: the admin sees what the owner sees.
     and (v_role in ('owner', 'admin')
          or ('chef'::public.app_role = any (a.audience_roles) and not a.cost_bearing))
     for update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;

  if v.acknowledged_at is null then
    v.acknowledged_at := now();
    v.acknowledged_by := (select app.app_user_id());
    update public.alert
       set acknowledged_at = v.acknowledged_at, acknowledged_by = v.acknowledged_by
     where id = v.id;
  end if;
  return jsonb_build_object('acknowledgedAt', v.acknowledged_at, 'acknowledgedBy', v.acknowledged_by);
end
$$;
