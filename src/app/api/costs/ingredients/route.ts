import { withApi } from "@/lib/api/with-api";
import { parseAtDate } from "@/server/costing/at-date";
import { getIngredientCosts } from "@/server/costing/ingredients";

export const GET = withApi(
  { roles: ["owner", "admin"], feature: "costing" },
  async ({ request, supabase, tenantSettings }) =>
    Response.json(
      await getIngredientCosts(
        supabase,
        parseAtDate(new URL(request.url), (await tenantSettings()).timeZone),
      ),
    ),
);
