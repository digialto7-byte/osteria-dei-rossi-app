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
- **Price rows:** new append-only table `public.ingredient_manual_price` (id, tenant_id, ingredient_id,
  unit_price numeric(12,4) check > 0 and ≤ 100000, valid_from timestamptz, created_at, created_by);
  composite FKs to ingredient and app_user like `ingredient_cost_basis`; index
  (tenant_id, ingredient_id, valid_from desc). RLS: select for owner/admin of the tenant only;
  no insert/update/delete grant; `app.append_only` + no-truncate triggers; nothing for anon.
  A correction is a new row; the newest row in force wins. Added to the demo-purge table list (ADR-018).
- Why a separate table, not a column on `ingredient_cost_basis`: switching back to «media» and later to
  «manuale» again keeps the last typed price, and the price has its own as-of history.

## 3. Procedures (SECURITY DEFINER, `search_path = ''`, `app.require_cost_reader()` first)
- `public.set_ingredient_manual_price(p_ingredient uuid, p_unit_price numeric) returns jsonb`:
  validates (`price_invalid` P0001 for null, ≤ 0, > 100000 or > 4 decimals; `not_found` P0002),
  takes `app.lock_ingredient_costs`, inserts the price row (same price as the row in force = no-op,
  returns it), and in the same transaction switches the basis to `manual` if it is not already.
  Audit `ingredient.manual_price_set` {unitPrice, previous}.
- `public.set_ingredient_cost_basis` (replaced, same signature): `'manual'` with no price row →
  `manual_price_missing` (P0001). Every real change now writes audit `ingredient.cost_basis_changed`
  {from, to}. valid_from stays strictly increasing per ingredient (price row first, basis row after).
- Audit lists widen: action `ingredient.manual_price_set`, `ingredient.cost_basis_changed`.

## 4. Costing: one place, every path inherits
`app.ingredient_unit_costs` is re-created with the same signature and columns plus one lateral `mp`
(newest manual price with valid_from ≤ p_at). `unit_cost = mp.price` when the basis in force is
`manual` and `mp` exists; otherwise exactly today's rule (purchases, else opening). avg/last/max and
purchases_used still describe purchases only. Inherited without change: recipe costing
(`recipe_costs`/`recipe_cost_lines`), the outflow cost stamp (`post_stock_outflow`), count close
adjustments, fire/weight-fire, the sale freeze (via consumption rows), AVT valuation (`avt_rows`), and
`public.ingredient_costs`. **Frozen costs are never rewritten:** they are stored rows; a manual price
only affects stamps taken after its valid_from, and as-of reads return the price then in force.
`public.ingredient_costs` is re-created (drop + create, same grants) with one more column `manual_eur`
(the manual price in force, even when the basis is not manual) so the screen can prefill it.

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
- pgTAP `supabase/tests/manual_ingredient_price.test.sql`: roles (chef/waiter 42501, anon no execute,
  other tenant not_found), validation codes, manual wins over invoices and opening, switch back restores
  invoice cost, as-of before the price = old cost, frozen consumption/outflow costs unchanged after a
  price change, `manual_price_missing`, append-only refusals, audit rows on set and on basis change.
- Vitest: `costSourceOf` with manual, route schema/role tests for the new route and the extended
  cost-basis route.
- Playwright: owner sets «Prezzo manuale» 2,50 on a new ingredient → row shows 2,50 € and «Prezzo manuale».

## 7. Migrations
`20261208102100_cost_basis_manual_enum.sql`, `20261208102200_ingredient_manual_price.sql`
(table, procedures, audit lists, ingredient_unit_costs, ingredient_costs, demo-purge list).
