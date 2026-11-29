import type { SupabaseClient } from "@supabase/supabase-js";
import { readAppOrigin, readConnectorClientId } from "@/lib/env";
import { mapConnectorDbError } from "./errors";
import {
  connectorGrant,
  connectorState,
  parseReply,
  revokeOutput,
  revokeReply,
  switchReply,
  type ConnectorState,
} from "./output";
import type { SwitchBody } from "./schemas";
import { z } from "zod";

/** A config reader that throws on a bad value answers null here: the help block then says the setting is missing, and the section still works. */
function orNull(read: () => string | undefined): string | null {
  try {
    return read() ?? null;
  } catch {
    return null;
  }
}

/** GET /api/connector: the switch (the newest event under RLS, else off) and the tenant's grants (public.connector_grants). */
export async function readConnector(supabase: SupabaseClient): Promise<ConnectorState> {
  const [event, grants] = await Promise.all([
    supabase
      .from("tenant_connector_event")
      .select("enabled")
      .order("id", { ascending: false })
      .limit(1)
      .maybeSingle(),
    supabase.rpc("connector_grants"),
  ]);
  if (event.error) throw mapConnectorDbError(event.error);
  if (grants.error) throw mapConnectorDbError(grants.error);
  const origin = orNull(readAppOrigin);
  return parseReply(connectorState, {
    enabled: (event.data as { enabled?: unknown } | null)?.enabled ?? false,
    grants: parseReply(z.array(connectorGrant), grants.data),
    mcpUrl: origin === null ? null : `${origin}/api/mcp`,
    clientId: orNull(readConnectorClientId),
  });
}

/** POST /api/connector/switch: one transaction in the database (the event and the audit row), a no-op for the same value. */
export async function setConnectorEnabled(supabase: SupabaseClient, body: SwitchBody) {
  const { data, error } = await supabase.rpc("set_connector_enabled", { p_enabled: body.enabled });
  if (error) throw mapConnectorDbError(error);
  return parseReply(switchReply, data);
}

/**
 * POST /api/connector/grants/[id]/revoke: public.connector_revoke ends the grant in Postgres, which every connector request re-checks (MCP plan §2.2).
 * When the grant was the caller's own, Supabase's grant for that client is revoked too, so its refresh tokens die (way (a) of the plan). That second
 * call is best effort: if it fails, Postgres already refuses the grant, so the reply does not change.
 */
export async function revokeConnectorGrant(supabase: SupabaseClient, grantId: string) {
  const { data, error } = await supabase.rpc("connector_revoke", { p_grant: grantId });
  if (error) throw mapConnectorDbError(error);
  const reply = parseReply(revokeReply, data);
  if (reply.changed && reply.self) {
    try {
      await supabase.auth.oauth.revokeGrant({ clientId: reply.clientId });
    } catch {
      // Best effort; see above.
    }
  }
  return revokeOutput.parse({ changed: reply.changed });
}
