import { withApi } from "@/lib/api/with-api";
import { setOverrideRequestSchema, setOverrideResponseSchema } from "@/lib/platform/api";
import { dbSetOverride, platformIdParams } from "@/server/platform/output";
import { callPlatform } from "@/server/platform/rpc";

// SP5 PR 3 (plan §5): one feature override (on or off, a reason code, an optional expiry). The database refuses core and exports, unknown keys and a
// past expiry (400 invalid_request); one override row and one tenant.feature_override_set audit row.
export const POST = withApi(
  { platform: true, params: platformIdParams, body: setOverrideRequestSchema },
  async ({ supabase, params, body }) =>
    Response.json(
      setOverrideResponseSchema.parse(
        await callPlatform(
          supabase,
          "platform_set_feature_override",
          {
            p_tenant: params.id,
            p_feature: body.featureKey,
            p_enabled: body.enabled,
            p_reason: body.reasonCode,
            p_expires_at: body.expiresAt,
          },
          dbSetOverride,
        ),
      ),
    ),
);
