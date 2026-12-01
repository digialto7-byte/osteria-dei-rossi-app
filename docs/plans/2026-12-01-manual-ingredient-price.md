# Manual ingredient price (founder 2026-12-01)

Status: draft plan, waiting for the lead's OK. Branch `feat/manual-ingredient-price`.

## 1. Problem and decision
An ingredient's unit cost today comes from approved invoice purchases (basis `moving_average` |
`last_price`, `public.ingredient_cost_basis`) or, before the first purchase, from the opening-stock
fallback (ADR-048). A new ingredient with neither shows «Nessun acquisto» and costs nothing.
Founder: a third basis «Prezzo manuale» on Costi › Ingredienti. When an ingredient's basis is manual,
the owner's typed price (EUR per base unit, net of VAT) is its unit cost, also after invoices arrive,
until the owner switches the basis back.

## 2. Data model
- **Enum:** `alter type public.cost_basis add value 'manual'` in its own migration (a new enum value
  cannot be used in the transaction that adds it). The basis stays one append-only history.
- **Price:** a nullable column `ingredient_cost_basis.unit_price numeric(12,4)`, with a check that it is set
  exactly when basis = 'manual' (> 0, ≤ 100000). The one append-only basis history (RLS owner/admin, no write
  grants, append-only + no-truncate triggers, already in the demo-purge list) carries the price: a new price is a
  new row, an as-of read takes the row then in force, switching back to 'manual' later reuses the last typed price.
- *Changed after the lead's OK (implementation):* this replaces the separate `ingredient_manual_price` table first
  planned. Same behaviour, no new table, and `public.ingredient_costs` keeps its columns (the connector's
  `costi_ingredienti` validates them with a strict schema).

## 3. Procedures (SECURITY DEFINER, `search_path = ''`, `app.require_cost_reader()` first)
- `public.set_ingredient_manual_price(p_ingredient uuid, p_unit_price numeric) returns jsonb`:
  validates (`price_invalid` P0001 for null, ≤ 0, > 100000 or > 4 decimals; `not_found` P0002),
  takes `app.lock_ingredient_costs` and appends a basis row (manual, price) at the transaction time `now()`
  (strictly after the newest row); the same price while already manual is a no-op that returns the row.
  Audit `ingredient.manual_price_set`, before/after `{basis, unitPrice}`.
- `public.set_ingredient_cost_basis` (replaced, same signature): `'manual'` with no price row →
  `manual_price_missing` (P0001). Every real change now writes audit `ingredient.cost_basis_changed`
  (before/after `{basis, unitPrice}`). valid_from stays strictly increasing per ingredient (price row first, basis row after).
- Audit lists widen: action `ingredient.manual_price_set`, `ingredient.cost_basis_changed`.

## 4. Costing: one place, every path inherits
`app.ingredient_unit_costs` is re-created with the same signature and columns whose basis lateral now also brings the row's
`unit_price`: `unit_cost = unit_price` when the basis in force is `manual`; otherwise exactly today's rule (purchases, else opening). avg/last/max and
purchases_used still describe purchases only. Inherited without change: recipe costing
(`recipe_costs`/`recipe_cost_lines`), the outflow cost stamp (`post_stock_outflow`), count close
adjustments, fire/weight-fire, the sale freeze (via consumption rows), AVT valuation (`avt_rows`), and
`public.ingredient_costs`. **Frozen costs are never rewritten:** they are stored rows; a manual price
only affects stamps taken after its valid_from, and as-of reads return the price then in force.
`public.ingredient_costs` is unchanged: on a manual basis its unit_cost_eur is the typed price (prefill).

## 5. API and screen
- `costSource` gains `'manual'`: `costSourceOf(unitCost, purchasesUsed, basis)` → `manual` when basis is
  manual and unitCost not null. Recipe cost lines pick it up through the same helper.
- `PUT /api/ingredients/[id]/manual-price` {unitPriceEur} (Zod, owner/admin, `withApi`) → the RPC;
  the existing `PUT .../cost-basis` accepts `manual` (maps `manual_price_missing` to 409).
- `ingredient-cost-row.tsx`: third option «Prezzo manuale» // (da approvare); picking it opens a
  price field «€ per {unità}, IVA esclusa» // (da approvare); a row on manual shows «Prezzo manuale»
  as source instead of «Nessun acquisto»/«Da carico». Amount format `1.234,50 €`. Waiters/chef: no access
  (routes 403, RLS 0 rows, procedures 42501).

## 6. Tests (first)
- pgTAP `supabase/tests/database/457_manual_ingredient_price.test.sql`: roles (chef/waiter 42501, anon no execute,
  other tenant not_found), validation codes, manual wins over invoices and opening, switch back restores
  invoice cost, as-of before the price = old cost, frozen consumption/outflow costs unchanged after a
  price change, `manual_price_missing`, append-only refusals, audit rows on set and on basis change.
- Vitest: `costSourceOf` with manual, route schema/role tests for the new route and the extended
  cost-basis route.
- Playwright: owner sets «Prezzo manuale» 2,50 on a new ingredient → row shows 2,50 € and «Prezzo manuale».

## 7. Migrations
`20261208102100_cost_basis_manual_enum.sql`, `20261208102200_manual_ingredient_price.sql`
(column + check, audit actions, procedures, ingredient_unit_costs). Pins re-pinned on purpose: the audit action
check md5 (12 files), the ingredient_unit_costs md5 (128), the cost-named public function lists (11 files).
