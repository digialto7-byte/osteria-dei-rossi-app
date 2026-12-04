import { withApi } from "@/lib/api/with-api";
import { MAX_CONNECTOR_BODY_BYTES, switchBody } from "@/server/connector/schemas";
import { setConnectorEnabled } from "@/server/connector/service";

/** Turns the venue's Claude connector on or off (MCP plan §6). Postgres checks the role (aal2 for a gated admin) and writes the audit row. */
export const POST = withApi(
  {
    roles: ["owner", "admin"],
    feature: "connector",
    body: switchBody,
    maxBodyBytes: MAX_CONNECTOR_BODY_BYTES,
  },
  async ({ supabase, body }) => Response.json(await setConnectorEnabled(supabase, body)),
);
