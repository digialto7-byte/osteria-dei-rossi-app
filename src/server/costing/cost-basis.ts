import type { SupabaseClient } from "@supabase/supabase-js";
import { unwrapCost } from "./errors";
import type { CostBasis } from "./types";

export interface CostBasisChange {
  ingredientId: string;
  basis: CostBasis;
  validFrom: string | null;
  /** The manual price in force (EUR per base unit, net of VAT) when the basis is manual, else null. */
  unitPriceEur: number | null;
}

interface CostBasisRow {
  ingredientId: string;
  basis: CostBasis;
  validFrom?: string | null;
  unitPriceEur?: number | string | null;
}

const toChange = (data: CostBasisRow): CostBasisChange => ({
  ingredientId: data.ingredientId,
  basis: data.basis,
  validFrom: data.validFrom ?? null,
  unitPriceEur:
    data.unitPriceEur === null || data.unitPriceEur === undefined
      ? null
      : Number(data.unitPriceEur),
});

/** Appends a basis row for the ingredient (the same basis again returns the row in force; 'manual' reuses the last typed price). */
export async function setIngredientCostBasis(
  supabase: SupabaseClient,
  ingredientId: string,
  basis: CostBasis,
): Promise<CostBasisChange> {
  return toChange(
    unwrapCost<CostBasisRow>(
      await supabase.rpc("set_ingredient_cost_basis", {
        p_ingredient: ingredientId,
        p_basis: basis,
      }),
    ),
  );
}

/** Sets the owner's price (EUR per base unit, net of VAT) and makes 'manual' the basis, in one database transaction. */
export async function setIngredientManualPrice(
  supabase: SupabaseClient,
  ingredientId: string,
  unitPriceEur: number,
): Promise<CostBasisChange> {
  return toChange(
    unwrapCost<CostBasisRow>(
      await supabase.rpc("set_ingredient_manual_price", {
        p_ingredient: ingredientId,
        p_unit_price: unitPriceEur,
      }),
    ),
  );
}
