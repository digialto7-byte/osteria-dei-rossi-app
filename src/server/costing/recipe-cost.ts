import type { SupabaseClient } from "@supabase/supabase-js";
import { unwrapCost } from "./errors";
import { costSourceOf, type IngredientCostRow } from "./ingredients";
import { nameLookup } from "./names";
import { mapPlateRow, type PlateCostRow } from "./plates";
import type { CostLine, PlateCost, RecipeCost } from "./types";

// recipe_cost_at already speaks camelCase (it builds one jsonb document); only the ingredient ids
// become named ingredients here.
type PlateDocument = Omit<PlateCost, "missingIngredients"> & { missingIngredientIds: string[] };
type CostDocument = Omit<RecipeCost, "missingIngredients" | "plate"> & {
  missingIngredientIds: string[];
  plate: PlateDocument | null;
};

function plateRowOf(plate: PlateDocument): PlateCostRow {
  return {
    recipe_key: plate.recipeKey,
    name: plate.name,
    version: plate.version,
    food_cost_eur: plate.foodCostEur,
    fixed_cost_eur: plate.fixedCostEur,
    full_cost_eur: plate.fullCostEur,
    sale_price_eur: plate.salePriceEur,
    vat_pct: plate.vatPct,
    sale_price_ex_vat_eur: plate.salePriceExVatEur,
    gross_margin_eur: plate.grossMarginEur,
    net_margin_eur: plate.netMarginEur,
    food_cost_pct: plate.foodCostPct,
    gp_pct: plate.gpPct,
    target_gp_pct: plate.targetGpPct,
    fixed_cost_allocated: plate.fixedCostAllocated,
    status: plate.status,
    reasons: plate.reasons,
    missing_ingredient_ids: plate.missingIngredientIds,
  };
}

/** The cost of one recipe on `at` (null = now) with its lines; the plate outputs for a plate. */
export async function getRecipeCost(
  supabase: SupabaseClient,
  key: string,
  at: string | null,
): Promise<RecipeCost> {
  const doc = unwrapCost<CostDocument>(
    await supabase.rpc("recipe_cost_at", { p_key: key, p_date: at }),
  );
  // One extra read with the same date: where each ingredient line's unit cost comes from (spec §7.7).
  const sources = new Map(
    (
      unwrapCost<IngredientCostRow[] | null>(
        await supabase.rpc("ingredient_costs", { p_date: at }),
      ) ?? []
    ).map((row) => [
      row.ingredient_id,
      costSourceOf(row.unit_cost_eur, row.purchases_used, row.basis),
    ]),
  );
  const missing = await nameLookup(supabase, [
    doc.missingIngredientIds,
    doc.plate?.missingIngredientIds,
  ]);
  return {
    recipeKey: doc.recipeKey,
    recipeId: doc.recipeId,
    version: doc.version,
    type: doc.type,
    name: doc.name,
    at: doc.at ?? null,
    totalCostEur: doc.totalCostEur,
    unitCostEur: doc.unitCostEur,
    costUnit: doc.costUnit,
    incomplete: doc.incomplete,
    reasons: doc.reasons ?? [],
    missingIngredients: missing(doc.missingIngredientIds),
    lines: ((doc.lines ?? []) as Omit<CostLine, "costSource">[]).map((line) => ({
      ...line,
      costSource: line.target.kind === "ingredient" ? (sources.get(line.target.id) ?? null) : null,
    })),
    plate: doc.plate
      ? mapPlateRow(plateRowOf(doc.plate), missing(doc.plate.missingIngredientIds))
      : null,
  };
}
