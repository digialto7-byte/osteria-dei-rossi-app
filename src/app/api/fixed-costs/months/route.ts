import { withApi } from "@/lib/api/with-api";
import { assertNoQuery } from "@/server/costing/at-date";
import { listFixedCostMonths } from "@/server/costing/fixed-cost-months";

// The last twelve months of fixed costs, one row per cost centre «da fatture» plus the typed figures «inserito a mano»:
// owner and admin (founder 2026-12-02, cost centres 2026-12-03).
export const GET = withApi(
  { roles: ["owner", "admin"], feature: "costing" },
  async ({ request, supabase, tenantSettings }) => {
    assertNoQuery(new URL(request.url));
    return Response.json(await listFixedCostMonths(supabase, (await tenantSettings()).timeZone));
  },
);
