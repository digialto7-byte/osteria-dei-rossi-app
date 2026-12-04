import { withApi } from "@/lib/api/with-api";
import { assertNoQuery } from "@/server/costing/at-date";
import { enterFixedCosts, listFixedCosts } from "@/server/costing/fixed-costs";
import { fixedCostBody } from "@/server/costing/schemas";

// Fixed costs: owner and admin, read and write (founder 2026-12-02; was owner only since 2026-10-23).
export const GET = withApi(
  { roles: ["owner", "admin"], feature: "costing" },
  async ({ request, supabase }) => {
    assertNoQuery(new URL(request.url));
    return Response.json(await listFixedCosts(supabase));
  },
);

export const POST = withApi(
  { roles: ["owner", "admin"], feature: "costing", body: fixedCostBody },
  async ({ supabase, body }) => {
    const { created, period } = await enterFixedCosts(supabase, body);
    return Response.json({ period }, { status: created ? 201 : 200 });
  },
);
