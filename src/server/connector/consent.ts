import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { ApiError } from "@/lib/api/errors";
import { readAppOrigin, readConnectorClientId } from "@/lib/env";
import { t } from "@/lib/i18n";
import { reportError } from "@/lib/observability/report";
import { createSupabaseConsentClient } from "@/lib/supabase/consent";
import type { DbError } from "@/server/master/db-errors";
import { CONSENT_VERSION } from "./consent-version";
import { parseReply } from "./output";

// The consent page's server side (MCP plan §2.2 "consent screen", ADR-050 addendum 2; step 15 of PR 4, built in PR 3b by the lead's step 7). The browser
// makes no Supabase call (rule 6): these functions read the authorisation details, list the venues, write the grant and approve or deny, all server-side,
// with the signed-in user's own cookie session and an explicit Origin of APP_ORIGIN. An existing Supabase grant answers a redirect at once (C7), so the
// page is skipped and renewal stays in Impostazioni.

/** ?authorization_id= and the bodies: Supabase's authorisation id (a UUID today; letters, digits and dashes, at most 100). */
const authorizationId = z.string().regex(/^[A-Za-z0-9-]{1,100}$/);
export const consentQuery = z.strictObject({ authorization_id: authorizationId });
export const approveBody = z.strictObject({
  authorization_id: authorizationId,
  tenant_id: z.uuid(),
  // The version of the text the person saw; a page that does not say showed the old one.
  consent_version: z.literal([1, CONSENT_VERSION]).default(1),
});
export const denyBody = z.strictObject({ authorization_id: authorizationId });
export const MAX_CONSENT_BODY_BYTES = 512;

const venue = z.strictObject({
  tenantId: z.uuid(),
  name: z.string(),
  role: z.string(),
  eligible: z.boolean(),
  reason: z.enum(["pin", "role", "disabled"]).nullable(),
});
const venues = z.array(venue);
export type ConsentVenue = z.infer<typeof venue>;

const details = z.object({
  authorization_id: z.string(),
  client: z.object({ id: z.string(), name: z.string() }),
});
const redirect = z.object({ redirect_url: z.string() });

/** What GET /api/connector/consent answers: either a redirect (consent already given, or nothing to show), or what the page needs. */
export type ConsentView =
  | { redirectUrl: string }
  | {
      authorizationId: string;
      clientName: string;
      /** False when the client is not the pre-registered «Claude» client: the page then shows only «Rifiuta». */
      clientKnown: boolean;
      venues: ConsentVenue[];
    };

/** A Supabase redirect must be an absolute https URL (http on loopback for local runs); anything else is refused, never followed. */
function safeRedirect(url: string): string {
  const parsed = URL.parse(url);
  const loopback = parsed?.hostname === "127.0.0.1" || parsed?.hostname === "localhost";
  if (
    parsed === null ||
    !(parsed.protocol === "https:" || (parsed.protocol === "http:" && loopback))
  ) {
    reportError(new Error("connector consent: redirect refused"));
    throw new ApiError(502, "upstream_error", t("connector.consent.error.upstream"));
  }
  return parsed.toString();
}

function appOrigin(): string {
  const origin = readAppOrigin();
  if (origin === undefined) {
    reportError(new Error("connector consent: APP_ORIGIN missing"));
    throw new ApiError(500, "internal", t("connector.consent.error.upstream"));
  }
  return origin;
}

/** An auth-js error of the consent API: names and HTTP status only, never the message. */
function upstream(step: string, error: { name?: string; status?: number }): ApiError {
  reportError(
    new Error(
      `connector consent: ${step} failed (${error.name ?? "error"} ${error.status ?? ""})`.trim(),
    ),
  );
  if (error.status === 404 || error.status === 400)
    return new ApiError(404, "not_found", t("connector.consent.error.notFound"));
  return new ApiError(502, "upstream_error", t("connector.consent.error.upstream"));
}

function dbError(error: DbError): ApiError | Error {
  if (error.code === "P0001" && error.message === "mfa_required")
    return new ApiError(403, "mfa_required", t("connector.consent.error.mfa"));
  if (error.code === "P0001" && error.message === "connector_disabled")
    return new ApiError(409, "connector_disabled", t("connector.consent.error.disabled"));
  if (error.code === "42501")
    return new ApiError(403, "forbidden", t("connector.consent.error.forbidden"));
  if (error.code === "22023")
    return new ApiError(400, "invalid_request", t("connector.error.invalid"));
  if (error.code === "P0001" && error.message === "rate_limited")
    return new ApiError(429, "rate_limited", t("connector.consent.error.rateLimited"));
  return new Error(`Unexpected database error ${error.code ?? "(no code)"}`);
}

type Details =
  | { kind: "redirect"; url: string }
  | { kind: "consent"; id: string; client: { id: string; name: string } };

async function readDetails(oauth: SupabaseClient, id: string): Promise<Details> {
  const { data, error } = await oauth.auth.oauth.getAuthorizationDetails(id);
  if (error) throw upstream("details", error);
  const asRedirect = redirect.safeParse(data);
  if (asRedirect.success && !("authorization_id" in (data as object)))
    return { kind: "redirect", url: safeRedirect(asRedirect.data.redirect_url) };
  const parsed = details.safeParse(data);
  if (!parsed.success) {
    reportError(new Error("connector consent: details rejected"));
    throw new ApiError(502, "upstream_error", t("connector.consent.error.upstream"));
  }
  return { kind: "consent", id: parsed.data.authorization_id, client: parsed.data.client };
}

function clientKnown(clientId: string): boolean {
  let expected: string | undefined;
  try {
    expected = readConnectorClientId();
  } catch (error) {
    reportError(error);
    return false;
  }
  return expected !== undefined && expected === clientId;
}

/** GET /api/connector/consent: the details (server-side), then the caller's venues (connector_eligible_tenants: aal2, own memberships only). */
export async function readConsent(
  supabase: SupabaseClient,
  id: string,
  oauthClient: (origin: string) => Promise<SupabaseClient> = createSupabaseConsentClient,
): Promise<ConsentView> {
  const oauth = await oauthClient(appOrigin());
  const found = await readDetails(oauth, id);
  if (found.kind === "redirect") return { redirectUrl: found.url };
  const { data, error } = await supabase.rpc("connector_eligible_tenants");
  if (error) throw dbError(error);
  return {
    authorizationId: found.id,
    clientName: found.client.name.slice(0, 100),
    clientKnown: clientKnown(found.client.id),
    venues: parseReply(venues, data),
  };
}

/**
 * POST /api/connector/grants: the client comes from Supabase's own details, never from the body. connector_grant (aal2, an active owner or admin
 * membership, the switch on, the hourly cap, the audit row) first, then approveAuthorization; if the approval fails the grant stays unused (no token
 * can name it) and the error is reported.
 */
export async function approveConsent(
  supabase: SupabaseClient,
  body: z.infer<typeof approveBody>,
  oauthClient: (origin: string) => Promise<SupabaseClient> = createSupabaseConsentClient,
): Promise<{ redirectUrl: string }> {
  const oauth = await oauthClient(appOrigin());
  const found = await readDetails(oauth, body.authorization_id);
  if (found.kind === "redirect") return { redirectUrl: found.url };
  if (!clientKnown(found.client.id))
    throw new ApiError(403, "forbidden", t("connector.consent.error.client"));
  const { error } = await supabase.rpc("connector_grant", {
    p_tenant: body.tenant_id,
    p_client_id: found.client.id,
    p_client_name: found.client.name.slice(0, 100),
    p_consent_version: body.consent_version,
  });
  if (error) throw dbError(error);
  const { data, error: approveError } = await oauth.auth.oauth.approveAuthorization(found.id, {
    skipBrowserRedirect: true,
  });
  if (approveError || !data) throw upstream("approve", approveError ?? {});
  return { redirectUrl: safeRedirect(data.redirect_url) };
}

/** POST /api/connector/consent/deny: denyAuthorization, server-side. */
export async function denyConsent(
  body: z.infer<typeof denyBody>,
  oauthClient: (origin: string) => Promise<SupabaseClient> = createSupabaseConsentClient,
): Promise<{ redirectUrl: string }> {
  const oauth = await oauthClient(appOrigin());
  const { data, error } = await oauth.auth.oauth.denyAuthorization(body.authorization_id, {
    skipBrowserRedirect: true,
  });
  if (error || !data) throw upstream("deny", error ?? {});
  return { redirectUrl: safeRedirect(data.redirect_url) };
}
