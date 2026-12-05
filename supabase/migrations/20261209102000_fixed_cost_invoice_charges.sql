-- Invoice-level charges in the fixed costs (founder decision 2026-12-05). An approved invoice's fixed cost is its full taxable amount
-- (invoice.net_total), including charges that are not lines (e.g. the 4% rivalsa INPS); VAT stays out, as before.
--
--  * residual = net_total − Σ line_amount of the invoice's live lines (split_at and superseded_at null). It is allocated pro rata to
--    the live lines by line_amount; a line's share is its amount × net_total / Σ live line_amount. Only the non-stock lines' share
--    counts, per centre that counts as fixed, exactly where the lines already count; the stock lines' share is not a fixed
--    cost (it is not added to ingredient prices either, as before).
--  * The residual is taken against the invoiced line_amount, not the net-of-credit amount: credit_qty records a short delivery after
--    the fact and is not in net_total, so subtracting it would turn every credit into a charge. A credited line counts its
--    net-of-credit amount scaled by the same factor (its share of the charge is credited in the same proportion).
--  * net_total null or Σ live line_amount = 0: no allocation (factor 1, as before). A negative residual (a discount at the bottom)
--    is allocated the same way. Only TD01/TD24/TD25 exist (20261204100000) and line_amount >= 0: no sign handling, as before.
--  * No rounding here: public.fixed_cost_months rounds per centre to cents at the end.
-- Signature, settings and grants as in 20261209101900; app.fixed_cost_at and public.fixed_cost_months are unchanged.
create or replace function app.fixed_cost_centres(p_tenant uuid, p_month date)
  returns table (cost_centre_id uuid, name text, net_eur numeric)
  language sql stable
  set search_path = ''
as $$
  with inv as (
    -- No allocation without a net_total or with Σ lines 0: the line counts as before.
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
       and i.invoice_date >= p_month and i.invoice_date < (p_month + interval '1 month')::date
  )
  select c.id, c.name,
         -- Multiply before dividing, so 769.23 × 800 / 769.23 is exactly 800.
         sum(coalesce(n.net * inv.net_total / inv.lines, n.net))
    from inv
    join public.invoice_line l on l.tenant_id = inv.tenant_id and l.invoice_id = inv.id
    -- The line net of the credited quantity, as in 20261209101900.
    cross join lateral (select l.line_amount - case when l.qty > 0 then l.credit_qty * l.line_amount / l.qty else 0 end as net) n
    join public.cost_centre c on c.tenant_id = l.tenant_id and c.id = l.cost_centre_id
   where not l.is_stock and l.split_at is null and l.superseded_at is null
     and c.counts_as_fixed
   group by c.id, c.name
$$;

revoke all on function app.fixed_cost_centres(uuid, date) from public, anon, authenticated, service_role;
