import { withApi } from "@/lib/api/with-api";
import { emptyBody, grantParams, MAX_CONNECTOR_BODY_BYTES } from "@/server/connector/schemas";
import { revokeConnectorGrant } from "@/server/connector/service";

/** Revokes one Claude connection of the venue (MCP plan §2.2, revocation (a) and (b)). Another venue's grant is a 404. */
export const POST = withApi(
  {
    roles: ["owner", "admin"],
    feature: "connector",
    params: grantParams,
    body: emptyBody,
    maxBodyBytes: MAX_CONNECTOR_BODY_BYTES,
  },
  async ({ supabase, params }) => Response.json(await revokeConnectorGrant(supabase, params.id)),
);
