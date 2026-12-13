import { withApi } from "@/lib/api/with-api";
import { getMonthlySpend, parseMonthlySpendQuery } from "@/server/costing/monthly-spend";

// «Spesa del mese»: purchases by group plus the fixed costs of one month. Owner and admin only, the same gate as the Costi fissi card
// (/api/fixed-costs/months), whose figures it repeats; the chef and the waiter are refused here, before any RPC.
export const GET = withApi(
  { roles: ["owner", "admin"], feature: "reports" },
  async ({ request, supabase, tenantSettings }) => {
    const { month } = parseMonthlySpendQuery(new URL(request.url));
    return Response.json(await getMonthlySpend(supabase, (await tenantSettings()).timeZone, month));
  },
);
