import { withApi } from "@/lib/api/with-api";
import { assertNoQuery } from "@/server/costing/at-date";
import { listFixedCostMonths } from "@/server/costing/invoice-fixed-costs";

// The last twelve months of fixed costs, split «da fatture» and «inserito a mano»: owner and admin
// (founder 2026-12-02).
export const GET = withApi(
  { roles: ["owner", "admin"], feature: "costing" },
  async ({ request, supabase, tenantSettings }) => {
    assertNoQuery(new URL(request.url));
    return Response.json(await listFixedCostMonths(supabase, (await tenantSettings()).timeZone));
  },
);
