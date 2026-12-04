-- SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §2, §3 point 1, lead note L1): app.gate_feature(), the BEFORE INSERT OR UPDATE trigger (argument = the
-- feature key) on the three tables the API writes directly with the caller's own token: cost_centre (costing), location (stock) and invoice (invoices, the
-- upload). The master tables ingredient, supplier and supplier_item stay core.
--
--   It gates only a tenant JWT: auth.jwt() role 'authenticated' and not a connector token. A service-role, cron or script write passes (extraction,
--   the demo seed, scripts). A write made inside a procedure that already checked the key passes too (app.feature_checked(key), the transaction mark
--   app.require_feature_for sets), so approve_invoice, the review procedures and the invoice link flows never check twice.
--   Otherwise it calls app.require_feature: enforce refuses with P0001 feature_disabled, observe logs one observation row and lets the write through.
create function app.gate_feature() returns trigger
  language plpgsql
  volatile
  security definer
  set search_path = ''
as $$
begin
  if coalesce(auth.jwt() ->> 'role', '') = 'authenticated' and not app.is_connector() and not app.feature_checked(tg_argv[0]) then
    perform app.require_feature(tg_argv[0], 'table:' || tg_table_name);
  end if;
  return new;
end
$$;
revoke all on function app.gate_feature() from public, anon, authenticated, service_role;

create trigger cost_centre_gate_feature before insert or update on public.cost_centre
  for each row execute function app.gate_feature('costing');
create trigger location_gate_feature before insert or update on public.location
  for each row execute function app.gate_feature('stock');
create trigger invoice_gate_feature before insert or update on public.invoice
  for each row execute function app.gate_feature('invoices');
