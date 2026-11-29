import { createServerClient } from "@supabase/ssr";
import type { SupabaseClient } from "@supabase/supabase-js";
import { cookies, headers } from "next/headers";
import { readPublicEnv } from "@/lib/env";
import { sessionCookieOptionsFromHeaders } from "./cookies";

/**
 * The signed-in user's client for the OAuth consent calls (MCP plan §2.2, ADR-050 addendum 2): the publishable key and the session cookies, as
 * createSupabaseServerClient, plus an explicit `Origin` of the app (APP_ORIGIN). Supabase's hosted consent API refuses any origin other than the Site
 * URL or an allowed redirect URL, and a server-side fetch sends none by itself. Only src/server/connector/consent.ts may import it.
 */
export async function createSupabaseConsentClient(origin: string): Promise<SupabaseClient> {
  const env = readPublicEnv();
  const cookieStore = await cookies();
  const requestHeaders = await headers();
  return createServerClient(env.supabaseUrl, env.supabasePublishableKey, {
    cookieOptions: sessionCookieOptionsFromHeaders(requestHeaders),
    global: { headers: { Origin: origin } },
    cookies: {
      getAll: () => cookieStore.getAll(),
      setAll: (cookiesToSet) => {
        for (const { name, value, options } of cookiesToSet) cookieStore.set(name, value, options);
      },
    },
  });
}
