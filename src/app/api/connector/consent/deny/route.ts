import { withApi } from "@/lib/api/with-api";
import { denyBody, denyConsent, MAX_CONSENT_BODY_BYTES } from "@/server/connector/consent";

/** «Rifiuta» on the consent page (MCP plan §2.2): denyAuthorization server-side; the page follows the returned redirect to the client. */
export const POST = withApi(
  { authenticated: true, body: denyBody, maxBodyBytes: MAX_CONSENT_BODY_BYTES },
  async ({ body }) => Response.json(await denyConsent(body)),
);
