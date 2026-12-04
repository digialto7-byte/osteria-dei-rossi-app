import { withApi } from "@/lib/api/with-api";
import { setIngredientManualPrice } from "@/server/costing/cost-basis";
import { manualPriceBody } from "@/server/costing/schemas";
import { idParams } from "@/server/master/schemas";

// The owner's typed price (EUR per base unit, net of VAT) becomes the ingredient's cost: owner and admin (founder 2026-12-01); the chef and the waiter never see costs (V6).
// The body carries only the price; the time it takes effect is the database's.
export const PUT = withApi(
  { roles: ["owner", "admin"], feature: "costing", params: idParams, body: manualPriceBody },
  async ({ supabase, params, body }) =>
    Response.json(await setIngredientManualPrice(supabase, params.id, body.unitPriceEur)),
);
