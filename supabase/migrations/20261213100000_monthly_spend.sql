-- «Spesa del mese» (founder, December 2026): one owner/admin report per month answering "how much did we spend, and on what".
--   total = purchases + fixed costs.
--   purchases   = the live stock lines (not split, not superseded) of the month's APPROVED invoices, net of the credited quantity, VAT out,
--                 plus their pro rata share of the invoice-level charges, by ingredient.stock_group (the eight keys of
--                 20261212100100_ingredient_groups_drinks.sql) plus «unassigned» for a line with no ingredient or an ingredient with no group.
--                 Stock lines carry no cost centre (invoice_line_stock_no_cost_centre_ck), so purchases have no per-centre split.
--   fixed costs = exactly public.fixed_cost_months for that month (the Costi fissi card): called, not re-derived.
--   notCountedEur = the non-stock lines in centres with counts_as_fixed = false (not in the total, as on the card; shown apart).
-- Month rule: coalesce(invoice.competence_month, invoice.invoice_date), as app.fixed_cost_centres (20261212100000).
--
-- 1. One shared helper, app.invoice_line_allocations: each live line of the month's approved invoices with its net (net of credits) and its pro
--    rata share of net_total − Σ live line_amount, exactly the expression of app.fixed_cost_centres in 20261212100000 (multiply before dividing;
--    no allocation when net_total is null or Σ live line_amount is 0). So for an approved invoice without credits the shares sum to net_total.
-- 2. app.fixed_cost_centres reads the helper: same signature, settings, grants and results (467 and 468 pass unchanged).
-- 3. public.monthly_spend(p_month): owner and admin of the JWT's tenant.

create function app.invoice_line_allocations(p_tenant uuid, p_month date)
  returns table (invoice_id uuid, line_id uuid, is_stock boolean, cost_centre_id uuid, ingredient_id uuid, net_eur numeric)
  language sql stable
  set search_path = ''
as $$
  with inv as (
    -- No allocation without a net_total or with Σ lines 0: the line counts as it is.
    select i.id, i.tenant_id,
           case when i.net_total is not null and t.lines <> 0 then i.net_total end as net_total,
           case when i.net_total is not null and t.lines <> 0 then t.lines end as lines
      from public.invoice i
      cross join lateral (
        select coalesce(sum(a.line_amount), 0) as lines
          from public.invoice_line a
         where a.tenant_id = i.tenant_id and a.invoice_id = i.id
           and a.split_at is null and a.superseded_at is null) t
     where i.tenant_id = p_tenant
       and i.status = 'approved'
       and coalesce(i.competence_month, i.invoice_date) >= p_month
       and coalesce(i.competence_month, i.invoice_date) < (p_month + interval '1 month')::date
  )
  select l.invoice_id, l.id, l.is_stock, l.cost_centre_id, l.ingredient_id,
         -- Multiply before dividing, so 769.23 × 800 / 769.23 is exactly 800. No rounding here.
         coalesce(n.net * inv.net_total / inv.lines, n.net)
    from inv
    join public.invoice_line l on l.tenant_id = inv.tenant_id and l.invoice_id = inv.id
    -- The line net of the credited quantity, as in 20261209101900.
    cross join lateral (select l.line_amount - case when l.qty > 0 then l.credit_qty * l.line_amount / l.qty else 0 end as net) n
   where l.split_at is null and l.superseded_at is null
$$;

revoke all on function app.invoice_line_allocations(uuid, date) from public, anon, authenticated, service_role;

-- Same signature, settings and grants as 20261212100000; the body reads the shared helper.
create or replace function app.fixed_cost_centres(p_tenant uuid, p_month date)
  returns table (cost_centre_id uuid, name text, net_eur numeric)
  language sql stable
  set search_path = ''
as $$
  select c.id, c.name, sum(a.net_eur)
    from app.invoice_line_allocations(p_tenant, p_month) a
    join public.cost_centre c on c.tenant_id = p_tenant and c.id = a.cost_centre_id
   where not a.is_stock
     and c.counts_as_fixed
   group by c.id, c.name
$$;

revoke all on function app.fixed_cost_centres(uuid, date) from public, anon, authenticated, service_role;

-- 3. { month, totalEur, notCountedEur,
--      purchases: { eur, groups: [{ key, eur }] }   (the eight stock_group keys in their fixed order, then 'unassigned'; always all nine),
--      fixed: <public.fixed_cost_months(p_month, p_month) -> 0, unchanged> }.
-- Rounded per group and per centre to cents; purchases.eur is the sum of the rounded groups, totalEur = purchases.eur + fixed.totalEur.
-- Read-only (stable): like the other cost reads it has no require_feature line (that logs in observe mode); /api gates the feature.
create function public.monthly_spend(p_month date) returns jsonb
  language plpgsql stable
  security definer
  set search_path = ''
as $$
declare
  v_tenant uuid;
  v_fixed jsonb;
  v_groups jsonb;
  v_purchases numeric;
  v_not_counted numeric;
begin
  -- Owner or admin first (42501), then the tenant from the JWT, never from a parameter.
  perform app.require_fixed_cost_reader();
  v_tenant := app.tenant_id();
  if v_tenant is null then
    raise exception 'permission denied: no tenant' using errcode = '42501';
  end if;
  if p_month is null or p_month <> date_trunc('month', p_month)::date then
    raise exception 'monthly_spend_month_invalid' using errcode = 'P0001';
  end if;

  -- The Costi fissi card's own month, so the two screens agree to the cent.
  v_fixed := public.fixed_cost_months(p_month, p_month) -> 0;

  with lines as (
    select coalesce(case when a.ingredient_id is not null then g.stock_group end, 'unassigned') as key, a.net_eur
      from app.invoice_line_allocations(v_tenant, p_month) a
      left join public.ingredient g on g.tenant_id = v_tenant and g.id = a.ingredient_id
     where a.is_stock
  ), per_group as (
    select k.key, k.ord, round(coalesce(sum(l.net_eur), 0), 2) as eur
      from unnest(array['carne_pesce', 'latticini', 'ortofrutta', 'dispensa', 'dolci', 'bevande', 'vino_alcolici', 'altro', 'unassigned'])
           with ordinality k (key, ord)
      left join lines l on l.key = k.key
     group by k.key, k.ord
  )
  select jsonb_agg(jsonb_build_object('key', p.key, 'eur', p.eur) order by p.ord), sum(p.eur)
    into v_groups, v_purchases
    from per_group p;

  select coalesce(sum(x.eur), 0) into v_not_counted
    from (select round(sum(a.net_eur), 2) as eur
            from app.invoice_line_allocations(v_tenant, p_month) a
            join public.cost_centre c on c.tenant_id = v_tenant and c.id = a.cost_centre_id
           where not a.is_stock and not c.counts_as_fixed
           group by c.id) x;

  return jsonb_build_object(
    'month', p_month,
    'totalEur', v_purchases + (v_fixed ->> 'totalEur')::numeric,
    'notCountedEur', v_not_counted,
    'purchases', jsonb_build_object('eur', v_purchases, 'groups', v_groups),
    'fixed', v_fixed);
end
$$;

revoke all on function public.monthly_spend(date) from public, anon;
grant execute on function public.monthly_spend(date) to authenticated;
