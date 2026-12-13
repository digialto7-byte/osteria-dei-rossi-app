import { withApi } from "@/lib/api/with-api";
import { applyBulkGroup } from "@/server/master/ingredient-groups";
import { bulkGroupBody } from "@/server/master/ingredients";

/** «Sposta in gruppo» and the drink toggle for several items at once. */
export const PATCH = withApi(
  { roles: ["owner", "admin"], body: bulkGroupBody },
  async ({ supabase, body }) => Response.json({ updated: await applyBulkGroup(supabase, body) }),
);
