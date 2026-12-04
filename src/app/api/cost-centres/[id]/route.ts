import { withApi } from "@/lib/api/with-api";
import {
  costCentrePatch,
  costCentreSpec,
  updateCostCentreBody,
} from "@/server/master/cost-centres";
import { updateRow } from "@/server/master/resource";
import { idParams } from "@/server/master/schemas";

/** Rename, deactivate or reactivate a cost centre. No DELETE: centres are only deactivated. */
export const PATCH = withApi(
  { roles: ["owner", "admin"], feature: "costing", params: idParams, body: updateCostCentreBody },
  async ({ supabase, params, body }) =>
    Response.json({
      costCentre: await updateRow(supabase, costCentreSpec, params.id, costCentrePatch(body)),
    }),
);
