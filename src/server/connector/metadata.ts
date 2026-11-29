import { metadataCorsOptionsRequestHandler, protectedResourceHandler } from "mcp-handler";
import { readAppOrigin, readPublicEnv } from "@/lib/env";

/**
 * RFC 9728 Protected Resource Metadata of /api/mcp (MCP plan §3): the authorisation server is our Supabase project's issuer (<url>/auth/v1), and
 * `resource` is exactly <APP_ORIGIN>/api/mcp (Claude compares it exactly). Without APP_ORIGIN (local runs) the resource is derived from the request.
 * Served at both the root form and the path form; GET and OPTIONS (CORS), no session, no data.
 */
export function protectedResourceMetadata(
  source: Record<string, string | undefined> = process.env,
): (req: Request) => Response {
  const issuer = `${readPublicEnv(source).supabaseUrl.replace(/\/+$/, "")}/auth/v1`;
  const origin = readAppOrigin(source);
  return protectedResourceHandler({
    authServerUrls: [issuer],
    ...(origin === undefined ? {} : { resourceUrl: `${origin}/api/mcp` }),
  });
}

export const metadataOptions = metadataCorsOptionsRequestHandler();
