import { withApi } from "@/lib/api/with-api";
import { tenantEntitlementsResponseSchema } from "@/lib/platform/api";
import { dbEntitlements, platformIdParams } from "@/server/platform/output";
import { callPlatform } from "@/server/platform/rpc";

// SP5 PR 3 (docs/plans/2026-12-03-sp5-entitlements.md §5): a venue's plan, mode, features and the last 30 days of observations. Keys and codes only.
export const GET = withApi(
  { platform: true, params: platformIdParams },
  async ({ supabase, params }) =>
    Response.json(
      tenantEntitlementsResponseSchema.parse(
        await callPlatform(
          supabase,
          "platform_tenant_entitlements",
          { p_tenant: params.id },
          dbEntitlements,
        ),
      ),
    ),
);
