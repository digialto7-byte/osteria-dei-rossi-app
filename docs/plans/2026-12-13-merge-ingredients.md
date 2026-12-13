# Merge ingredients («Unisci ingredienti»)

Design sent to the lead 2026-12-13 and approved the same day, with the rulings below. No architect plan.

**Need (founder):** the same real ingredient sometimes exists twice, created from different invoice descriptions. An owner or
admin picks a SOURCE and a TARGET. Afterwards everything uses the target, and the source is retired. Aliasing (several
supplier items pointing at one ingredient) keeps working.

## Design
1. **Schema** (`20261213100100_merge_ingredients.sql`): `ingredient.merged_into` (composite FK) and `merged_at`, with the check
   `merged_into is null or (not is_active and merged_into <> id)`, so a merged ingredient can never be reactivated. No API role
   has a column grant on either. The audit action `ingredient.merged` is added.
2. **Procedures:** `public.merge_ingredients_preview(source, target)` (stable, writes nothing) and
   `public.merge_ingredients(source, target)` (one transaction). Both are security definer with an empty search_path. The
   role check (owner or admin) comes first and the tenant comes from the token. Both are revoked from public and anon and
   granted to authenticated. They read one plan (`app.merge_ingredients_plan`), so the preview and the merge never disagree.
   Ingredients are SP5 `core` (`create_recipe` and `create_recipe_version` have no `require_feature`), so neither procedure has
   that line. `merge_ingredients` is listed as core in the procedure catalogue test (464).
3. **Locks** (reordered after code review): the invoices in review that map the source, then the supplier items of both
   ingredients, then the recipe graph (exclusive), then the stock locks of both ingredients, then both ingredient rows
   (`for no key update`). There are no cost locks: the merge never reads or writes a cost. `approve_invoice` takes invoice →
   items → cost → graph (shared), and fire/produce take graph (shared) → cost → stock. An exclusive graph waiter must therefore
   hold no cost lock, and must not hold the graph while it waits for an item. The race case `merge-vs-approve` in
   `scripts/test-db-races.sh` deadlocks with the old order (graph first) and passes with this one. The plan is read again
   after the locks.
4. **Supplier items:** re-pointed to the target. If the target already has a preferred item, it stays the only preferred
   one.
5. **Invoice lines:** lines of invoices that are not approved or rejected are re-pointed to the target (both `ingredient_id`
   and `suggested_ingredient_id`). Approved and rejected lines are frozen and untouched.
6. **Recipes:** every recipe whose current version uses the source, active or not, gets a new version with the target in its
   place. If that version also has the target, the source lines are folded into the first target line when unit and yield
   match. Otherwise the merge is refused with `merge_recipe_conflict`, naming the recipes. An active recipe's new version must
   pass `app.validate_recipe_lines`; if it would not, the merge is refused with `merge_recipe_invalid`, naming the recipes. Old
   versions and frozen costs are never touched.
7. **Stock (ruling A):** the merge is refused while the source has a non-zero total at any location
   (`merge_source_has_stock`). The preview lists the quantity per location; the fix is a count on the source first. Moving
   lots (option B) is a possible follow-up for the founder to decide.
8. **Cost basis:** the target keeps its own. The source's `ingredient_cost_basis` and `price_history` rows stay with the source
   (both append-only); nothing is copied.
9. **Allergens (ruling):** never dropped. Allergens the source declares and the target does not are added to the target, and
   the target's confirmation is cleared (it shows «da confermare»). The preview shows this as a warning.
10. **Group (lead extra):** if the target has no `stock_group` and the source has one, the target takes it (preview warning).
11. **Staff meal rule:** a rule's ingredient is immutable (`staff_meal_rule_guard`), so the source's active rule is closed and
    copied onto the target. If the target already has a rule, or is not a stock item, the merge is refused with
    `merge_staff_meal_conflict`.
12. **Earlier merges** into the source are re-pointed to the target, so the pointer is always one hop.
13. **Guard:** a trigger on `invoice_line` and `supplier_item` refuses mapping a merged ingredient (`ingredient_merged`, 409
    in the API). It takes FOR SHARE on the ingredient row, so it waits for a merge in flight and then sees its result. This way
    a mapping that races the merge cannot later post stock to the retired source.
14. **Retire:** the source gets `is_active = false`, `merged_into` and `merged_at`, and is never deleted. Pickers, group
    suggestions, counts and recipe validation already leave inactive ingredients out. `public.ingredient_costs` (the costs
    screen and the MCP tool `costi_ingredienti`) now also leaves merged ingredients out.
15. **Refusals:** same ingredient (`merge_same_ingredient`); not found or another tenant (404); source already merged; target
    merged or inactive; different base unit; drink vs non-drink; source has stock; open count containing the source; draft
    opening-stock line for the source; recipe conflict or invalid new version; staff-meal conflict. Each has an Italian
    message in the API. Warnings only: allergens added, group copied, `is_stock` differs.
16. **Audit:** one `audit_event` `ingredient.merged` per merge, entity = the source, `after` = {targetId, supplierItems,
    recipes, invoiceLines, staffMealRule, allergensAdded, groupCopied}.
17. **API and UI:** `GET /api/ingredients/[id]/merge?target=…` returns the preview; `POST /api/ingredients/[id]/merge
    {targetId}` runs the merge. On the ingredient screen, «Unisci con…» (owner and admin) opens: pick the target, read the
    preview, then «Conferma unione». Help text sits behind `InfoTip`. No MCP tool.
