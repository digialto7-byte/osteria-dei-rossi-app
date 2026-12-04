import { z } from "zod";
import { withApi } from "@/lib/api/with-api";
import { acknowledgeAlert } from "@/server/alerts/ack";
import { parseLocaleQuery } from "@/server/alerts/list";
import { idParams } from "@/server/master/schemas";

export const POST = withApi(
  { roles: ["owner", "admin", "chef"], feature: "alerts", params: idParams, body: z.object({}) },
  async ({ request, supabase, session, params, tenantSettings }) =>
    Response.json({
      alert: await acknowledgeAlert(
        supabase,
        params.id,
        session.role,
        parseLocaleQuery(new URL(request.url)),
        (await tenantSettings()).timeZone,
      ),
    }),
);
