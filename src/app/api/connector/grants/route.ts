import { withApi } from "@/lib/api/with-api";
import { approveBody, approveConsent, MAX_CONSENT_BODY_BYTES } from "@/server/connector/consent";

/**
 * «Consenti» on the consent page (MCP plan §2.2): connector_grant for the chosen venue (Postgres checks aal2, the membership, the role and the switch),
 * then approveAuthorization server-side; the page follows the returned redirect to the client.
 */
export const POST = withApi(
  { authenticated: true, body: approveBody, maxBodyBytes: MAX_CONSENT_BODY_BYTES },
  async ({ supabase, body }) => Response.json(await approveConsent(supabase, body)),
);
