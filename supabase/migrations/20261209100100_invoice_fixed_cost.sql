-- Supplier invoices linked to fixed costs (docs/plans/2026-12-02-invoice-fixed-costs.md).
--
-- Founder decisions 2026-12-02:
--  * categories Affitto, Utenze, Personale, Manutenzione, Consulenze, Altro (enum keys below);
--  * a month's fixed cost per category = the linked invoices' net total (by invoice month) PLUS the
--    typed amount of fixed_cost_period (rent → Affitto, utilities → Utenze, labour → Personale);
--  * OWNER AND ADMIN read fixed costs and link invoices (this widens the owner-only rule of
--    2026-10-23 in 20261023110000); chef and waiter stay refused.
-- fixed_cost_period keeps its rows and columns; enter_fixed_costs is not replaced (it calls the widened
-- helper). One link per invoice: an append-only ledger, the newest row wins, category null = unlinked.
-- Credit notes: the invoice data has no credit-note type (document_type is TD01, TD24 or TD25) and
-- net_total is never negative, so credits are not counted in the MVP.

-- 1. Owner and admin read and write fixed costs (founder 2026-12-02). Same name, so enter_fixed_costs
-- and fixed_cost_status follow without being replaced.
create or replace function app.require_fixed_cost_reader() returns void
  language plpgsql stable
  set search_path = ''
as $$
begin
  if app.role() is null or app.role() not in ('owner', 'admin') then
    raise exception 'permission denied: fixed costs need owner or admin' using errcode = '42501';
  end if;
end
$$;

drop policy fixed_cost_period_select on public.fixed_cost_period;
create policy fixed_cost_period_select on public.fixed_cost_period
  for select to authenticated
  using (tenant_id = (select app.tenant_id()) and (select app.role()) in ('owner', 'admin'));

-- 2. The categories and the link ledger.
create type public.fixed_cost_category as enum
  ('rent', 'utilities', 'labour', 'maintenance', 'consulting', 'other');

create table public.invoice_fixed_cost_link (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenant (id),
  invoice_id uuid not null,
  -- null = the invoice was unlinked
  category public.fixed_cost_category,
  created_at timestamptz not null default clock_timestamp(),
  created_by uuid not null,
  constraint invoice_fixed_cost_link_invoice_fkey foreign key (tenant_id, invoice_id)
    references public.invoice (tenant_id, id),
  constraint invoice_fixed_cost_link_created_by_fkey foreign key (tenant_id, created_by)
    references public.app_user (tenant_id, id)
);
create index invoice_fixed_cost_link_idx
  on public.invoice_fixed_cost_link (tenant_id, invoice_id, created_at desc);
comment on table public.invoice_fixed_cost_link is
  'Append-only: the newest row of an invoice is its fixed-cost category (null = unlinked)';

alter table public.invoice_fixed_cost_link enable row level security;
revoke all on public.invoice_fixed_cost_link from anon, authenticated, service_role;
grant select on public.invoice_fixed_cost_link to authenticated;
create policy invoice_fixed_cost_link_select on public.invoice_fixed_cost_link
  for select to authenticated
  using (tenant_id = (select app.tenant_id()) and (select app.role()) in ('owner', 'admin'));

create trigger invoice_fixed_cost_link_append_only
  before update or delete on public.invoice_fixed_cost_link
  for each row execute function app.append_only();
create trigger invoice_fixed_cost_link_no_truncate
  before truncate on public.invoice_fixed_cost_link
  for each statement execute function app.append_only_truncate();

-- 3. The demo reset (ADR-018) clears the links: re-created from 20261209100000 (web push) with
-- 'invoice_fixed_cost_link' right before 'price_history' (it points at the invoices and the users).
create or replace function app.demo_purge_tables() returns text[]
  language sql immutable
  set search_path = ''
as $$
  select array[
    -- alerts and audit
    'alert', 'audit_event',
    -- staff meals and batches
    'staff_meal_confirmation', 'staff_meal_rule', 'batch_cost', 'batch_movement', 'batch_input', 'batch',
    -- counts and stock
    'count_line', 'count_session', 'stock_movement', 'raw_lot',
    -- opening stock: the draft and the operations (they point at locations, ingredients and users only)
    'opening_draft_line', 'stock_opening',
    -- prices, payables and invoices (P2-7: the VAT summary rows of an XML invoice point at it, so they go right before it)
    -- invoice fixed costs: the links point at the invoices and the users, so they go before both
    'invoice_fixed_cost_link',
    'price_history', 'payable', 'invoice_duplicate_decision', 'invoice_line', 'invoice_vat_summary', 'invoice',
    -- cost settings
    'ingredient_cost_basis', 'fixed_cost_period',
    -- M17/M18/M19/M20 tables and menu: the record of the offline operations first (it points at the users only), the frozen cost of a
    -- sent line and the order lines before the sessions and menu items they point at (the cost row also points at a recipe),
    -- sessions before tables, prices before items, items before the recipe keys; comanda per uscita: the calls (they point at the
    -- sessions and the users only) right before the kitchen events
    'applied_op', 'uscita_call', 'kitchen_event', 'order_line_cost', 'order_line',
    -- web push (ADR-051): the deliveries and the outbox (they point at the tenant and the subscriptions only)
    'push_delivery', 'push_outbox',
    -- reservations: the e-mail outbox, the ledger, the assignments and the contact before the reservation; all before the sessions, tables and groups they point at
    'reservation_email', 'reservation_event', 'reservation_table', 'reservation_contact', 'reservation',
    'service_override', 'table_session',
    -- reservations: group members, groups and bookable flags before the tables they point at
    'table_group_member', 'table_group', 'dining_table_booking',
    'dining_table', 'sale_settings', 'menu_push', 'menu_item_price', 'menu_item',
    -- recipes
    'recipe_price', 'recipe_line', 'recipe', 'recipe_key',
    -- master data
    'supplier_item', 'supplier', 'ingredient', 'location', 'cost_centre',
    -- staff login; venue_device and device_enrolment reference each other (deleted together)
    'staff_session', 'auth_attempt', 'venue_device', 'device_enrolment',
    -- M21: the register entries of the end of the day (they point at the users only)
    'day_close',
    -- M22: the frozen daily sales facts (tenant only) and the weekly dashboard opens (they point at the users)
    'daily_kpi', 'dashboard_open',
    -- M25c: the saved service periods (they point at the users only); reservations: the settings (the users only)
    'service_schedule', 'reservation_settings',
    -- MCP connector (step 4): the consent grants and the switch events point at the users and the tenant only (review of PR 1: a demo owner's
    -- switch or grant must not block the reset)
    'connector_grant', 'tenant_connector_event',
    -- last: the demo users. 'tenant' is listed because it carries a tenant_id (pgTAP 194), but the reset never deletes it
    'app_user', 'tenant'
  ]::text[]
$$;

-- 4. Helpers (not callable by any API role).

-- The current category of every linked invoice of a tenant (newest link row per invoice, non-null).
create function app.invoice_fixed_cost_current(p_tenant uuid)
  returns table (invoice_id uuid, category public.fixed_cost_category)
  language sql stable
  set search_path = ''
as $$
  select c.invoice_id, c.category
    from (select distinct on (l.invoice_id) l.invoice_id, l.category
            from public.invoice_fixed_cost_link l
           where l.tenant_id = p_tenant
           order by l.invoice_id, l.created_at desc, l.id desc) c
   where c.category is not null
$$;

-- Σ net of the approved, linked invoices of a month, per category (the invoice month).
create function app.fixed_cost_invoices(p_tenant uuid, p_month date)
  returns table (category public.fixed_cost_category, net_eur numeric)
  language sql stable
  set search_path = ''
as $$
  select c.category, sum(i.net_total)
    from app.invoice_fixed_cost_current(p_tenant) c
    join public.invoice i on i.tenant_id = p_tenant and i.id = c.invoice_id
   where i.status = 'approved'
     and i.invoice_date >= p_month and i.invoice_date < (p_month + interval '1 month')::date
   group by c.category
$$;

-- Why an invoice cannot be linked, or null. Mixed invoices are refused: their food lines are already
-- food cost through the receipts (founder 2026-12-02, Q1).
create function app.invoice_fixed_cost_block(p_invoice public.invoice) returns text
  language sql stable
  set search_path = ''
as $$
  select case
    when p_invoice.status <> 'approved' then 'invoice_not_approved'
    when exists (select 1 from public.invoice_line l
                  where l.tenant_id = p_invoice.tenant_id and l.invoice_id = p_invoice.id
                    and l.is_stock and l.split_at is null and l.superseded_at is null)
      then 'invoice_has_stock_lines'
    when p_invoice.net_total is null or p_invoice.invoice_date is null then 'invoice_net_missing'
  end
$$;

revoke all on function app.invoice_fixed_cost_current(uuid), app.fixed_cost_invoices(uuid, date),
  app.invoice_fixed_cost_block(public.invoice)
  from public, anon, authenticated, service_role;

-- 5. The plate allocation: the monthly total is the typed figures in force (as before) plus the linked
-- invoices of the date's month. With no link, every output is the same as 20261023110300.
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
    from app.fixed_cost_invoices(p_tenant, date_trunc('month', p_date)::date) x;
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

-- 6. API procedures (owner and admin).

-- The fixed-cost state of one invoice: its category, month, net and whether it can be linked.
create function public.invoice_fixed_cost(p_invoice uuid) returns jsonb
  language plpgsql stable
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  v_category public.fixed_cost_category;
  v_linked_at timestamptz;
begin
  perform app.require_fixed_cost_reader();
  select * into v from public.invoice i where i.id = p_invoice and i.tenant_id = app.tenant_id();
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  select l.category, l.created_at into v_category, v_linked_at
    from public.invoice_fixed_cost_link l
   where l.tenant_id = v.tenant_id and l.invoice_id = v.id
   order by l.created_at desc, l.id desc
   limit 1;
  return jsonb_build_object('invoiceId', v.id, 'category', v_category,
    'month', date_trunc('month', v.invoice_date)::date, 'netEur', round(v.net_total, 2),
    'linkedAt', v_linked_at, 'blockedBy', app.invoice_fixed_cost_block(v));
end
$$;

-- Link an approved invoice to a category, or unlink it (null). The same category again writes nothing.
create function public.set_invoice_fixed_cost(p_invoice uuid, p_category public.fixed_cost_category)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v public.invoice;
  v_block text;
  v_current public.fixed_cost_category;
begin
  perform app.require_fixed_cost_reader();
  select * into v from public.invoice i
   where i.id = p_invoice and i.tenant_id = app.tenant_id()
     for no key update;
  if not found then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  v_block := app.invoice_fixed_cost_block(v);
  -- Unlinking is always allowed; linking needs an approved, food-free invoice with a net total.
  if p_category is not null and v_block is not null then
    raise exception '%', v_block using errcode = 'P0001';
  end if;
  select l.category into v_current
    from public.invoice_fixed_cost_link l
   where l.tenant_id = v.tenant_id and l.invoice_id = v.id
   order by l.created_at desc, l.id desc
   limit 1;
  if v_current is distinct from p_category then
    insert into public.invoice_fixed_cost_link (tenant_id, invoice_id, category, created_by)
      values (v.tenant_id, v.id, p_category, app.app_user_id());
  end if;
  return public.invoice_fixed_cost(p_invoice);
end
$$;

-- Per month (first days, p_from..p_to, at most 24 months) and per category: from invoices, typed, total.
create function public.fixed_cost_months(p_from date, p_to date) returns jsonb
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
                 'fromInvoicesEur', sum(c.from_invoices), 'typedEur', sum(c.typed),
                 'totalEur', sum(c.from_invoices + c.typed),
                 'categories', jsonb_agg(jsonb_build_object(
                   'category', c.category, 'fromInvoicesEur', c.from_invoices, 'typedEur', c.typed,
                   'totalEur', c.from_invoices + c.typed) order by c.category)) as doc
          from generate_series(p_from, p_to, interval '1 month') g (d)
          cross join lateral (select g.d::date as month) mo
          left join lateral (
            select f.rent, f.labour, f.utilities
              from public.fixed_cost_period f
             where f.tenant_id = v_tenant and f.month <= mo.month
             order by f.month desc, f.created_at desc, f.id desc
             limit 1) t on true
          cross join lateral (
            select k.category,
                   coalesce((select round(x.net_eur, 2) from app.fixed_cost_invoices(v_tenant, mo.month) x
                              where x.category = k.category), 0) as from_invoices,
                   coalesce(case k.category when 'rent' then t.rent when 'utilities' then t.utilities
                                            when 'labour' then t.labour end, 0) as typed
              from unnest(enum_range(null::public.fixed_cost_category)) k (category)) c
         group by mo.month) m), '[]'::jsonb);
end
$$;

revoke all on function public.invoice_fixed_cost(uuid),
  public.set_invoice_fixed_cost(uuid, public.fixed_cost_category), public.fixed_cost_months(date, date)
  from public, anon, authenticated, service_role;
grant execute on function public.invoice_fixed_cost(uuid),
  public.set_invoice_fixed_cost(uuid, public.fixed_cost_category), public.fixed_cost_months(date, date)
  to authenticated;
