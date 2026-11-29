import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { readPublicEnv } from "@/lib/env";

/**
 * A Supabase client that acts as the caller of /api/mcp (MCP plan §3): the publishable key and the caller's own Bearer token, nothing else. No
 * cookies, no session store, no refresh; one per request, never cached. It never sees the secret key (CLAUDE.md rule 2): Postgres applies the
 * connector token's restrictions (the pre-request guard, connector_read, the booking procedures) whichever door the token uses. Only the MCP
 * route's tools may import it (tests/guards/bearer-client-importers.test.ts).
 */
export function createSupabaseBearerClient(
  token: string,
  source: Record<string, string | undefined> = process.env,
): SupabaseClient {
  const env = readPublicEnv(source);
  return createClient(env.supabaseUrl, env.supabasePublishableKey, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });
}
