import { withApi } from "@/lib/api/with-api";
import { setPlanRequestSchema, setPlanResponseSchema } from "@/lib/platform/api";
import { dbSetPlan, platformIdParams } from "@/server/platform/output";
import { callPlatform } from "@/server/platform/rpc";

// SP5 PR 3 (plan §5): the venue's plan. One plan_changed event and one tenant.plan_changed audit row; the current plan again is changed: false.
export const POST = withApi(
  { platform: true, params: platformIdParams, body: setPlanRequestSchema },
  async ({ supabase, params, body }) =>
    Response.json(
      setPlanResponseSchema.parse(
        await callPlatform(
          supabase,
          "platform_set_plan",
          { p_tenant: params.id, p_plan: body.planKey },
          dbSetPlan,
        ),
      ),
    ),
);
