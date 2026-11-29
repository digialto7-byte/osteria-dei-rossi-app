import { withApi } from "@/lib/api/with-api";
import { parseQuery } from "@/server/counts/schemas";
import { consentQuery, readConsent } from "@/server/connector/consent";

/**
 * The consent page's read (MCP plan §2.2): any signed-in login, with or without a tenant claim (a login with several venues). The authorisation
 * details are read server-side; the venue list comes from connector_eligible_tenants, which asks aal2 and lists only the caller's own memberships.
 */
export const GET = withApi({ authenticated: true }, async ({ request, supabase }) => {
  const { authorization_id } = parseQuery(consentQuery, new URL(request.url));
  return Response.json(await readConsent(supabase, authorization_id));
});
