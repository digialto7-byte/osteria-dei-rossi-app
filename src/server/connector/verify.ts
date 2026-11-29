import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { readConnectorClientId, readPublicEnv } from "@/lib/env";
import { reportError } from "@/lib/observability/report";

/** What the MCP route keeps of a verified connector token (MCP plan §3): the token itself (for the Bearer client), the OAuth client and the login. */
export interface ConnectorAuthInfo {
  token: string;
  clientId: string;
  scopes: string[];
  expiresAt: number;
  extra: { authId: string };
}

/** The verified signature result, as auth-js getClaims answers it (header and claims only). */
export interface VerifiedJwt {
  header: { alg?: string };
  claims: Record<string, unknown>;
}

export interface VerifyDeps {
  /** Verifies the signature against the project's JWKS and answers the header and claims, or null. */
  verifySignature: (token: string) => Promise<VerifiedJwt | null>;
  env: Record<string, string | undefined>;
  now: () => number;
}

/** The project's JWT key is ECC P-256 (plan §10 C1), so ES256 is the only algorithm a connector token may carry. */
const ALGORITHM = "ES256";

const connectorClaims = z.object({
  sub: z.uuid(),
  iss: z.string(),
  aud: z.union([z.string(), z.array(z.string())]),
  exp: z.number().int(),
  role: z.literal("authenticated"),
  client_id: z.string().min(1),
  connector: z.literal(true),
});

let verifierClient: SupabaseClient | null = null;

/**
 * The default signature check: auth-js getClaims verifies an asymmetric token against the project's JWKS (fetched and cached by the library, so the
 * verifier client is kept across requests; it holds no session and no token). Any failure is null; the error is reported by name only.
 */
async function verifyWithJwks(token: string): Promise<VerifiedJwt | null> {
  if (verifierClient === null) {
    const env = readPublicEnv();
    verifierClient = createClient(env.supabaseUrl, env.supabasePublishableKey, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    });
  }
  try {
    const { data, error } = await verifierClient.auth.getClaims(token);
    if (error || !data) return null;
    return { header: data.header, claims: data.claims as Record<string, unknown> };
  } catch (thrown) {
    reportError(
      new Error(`connector: token check failed (${(thrown as Error)?.name ?? "unknown"})`),
    );
    return null;
  }
}

const DEFAULT_DEPS: VerifyDeps = {
  verifySignature: verifyWithJwks,
  env: process.env,
  now: () => Date.now(),
};

/**
 * verifyToken of /api/mcp (MCP plan §2.2 "audience binding", §3): only a token our own authorisation server issued to OUR pre-registered client, as the
 * hook marks it. The signature (JWKS, ES256), then `iss` = <project>/auth/v1, `aud` contains `authenticated`, `exp` in the future, `client_id` =
 * CONNECTOR_OAUTH_CLIENT_ID and `connector` = true. Anything else, an unset client id included, is undefined (the wrapper answers 401 with
 * WWW-Authenticate). The token is never logged, and neither is any claim. It carries no tenant and no role (ADR-050 addendum 1): Postgres decides those
 * at every call.
 */
export async function verifyConnectorToken(
  token: string | undefined,
  deps: VerifyDeps = DEFAULT_DEPS,
): Promise<ConnectorAuthInfo | undefined> {
  if (token === undefined || token.length === 0 || token.length > 8192) return undefined;
  let expectedClient: string | undefined;
  let issuer: string;
  try {
    expectedClient = readConnectorClientId(deps.env);
    issuer = `${readPublicEnv(deps.env).supabaseUrl.replace(/\/+$/, "")}/auth/v1`;
  } catch (error) {
    reportError(error);
    return undefined;
  }
  if (expectedClient === undefined) return undefined;

  const verified = await deps.verifySignature(token);
  if (verified === null || verified.header.alg !== ALGORITHM) return undefined;
  const parsed = connectorClaims.safeParse(verified.claims);
  if (!parsed.success) return undefined;
  const claims = parsed.data;
  const audiences = typeof claims.aud === "string" ? [claims.aud] : claims.aud;
  if (claims.iss !== issuer) return undefined;
  if (!audiences.includes("authenticated")) return undefined;
  if (claims.exp * 1000 <= deps.now()) return undefined;
  if (claims.client_id !== expectedClient) return undefined;
  return {
    token,
    clientId: claims.client_id,
    scopes: [],
    expiresAt: claims.exp,
    extra: { authId: claims.sub },
  };
}
