import { withApi } from "@/lib/api/with-api";
import { setModeRequestSchema, setModeResponseSchema } from "@/lib/platform/api";
import { dbSetMode, platformIdParams } from "@/server/platform/output";
import { callPlatform } from "@/server/platform/rpc";

// SP5 PR 3 (plan §5): observe or enforce. Enforce needs `confirm: true` in the body (the screen asks first); one mode event and one
// tenant.entitlement_mode_changed audit row; the current mode again is changed: false.
export const POST = withApi(
  { platform: true, params: platformIdParams, body: setModeRequestSchema },
  async ({ supabase, params, body }) =>
    Response.json(
      setModeResponseSchema.parse(
        await callPlatform(
          supabase,
          "platform_set_entitlement_mode",
          { p_tenant: params.id, p_mode: body.mode },
          dbSetMode,
        ),
      ),
    ),
);
