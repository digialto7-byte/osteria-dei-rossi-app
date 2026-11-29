import type { SupabaseClient } from "@supabase/supabase-js";
import { readAppOrigin, readConnectorClientId } from "@/lib/env";
import { mapConnectorDbError } from "./errors";
import { reportError } from "@/lib/observability/report";
import {
  connectorState,
  connectorStateReply,
  parseReply,
  revokeOutput,
  revokeReply,
  switchReply,
  type ConnectorState,
} from "./output";
import type { SwitchBody } from "./schemas";

/**
 * A config reader that throws on a bad value answers null here, so the help block says the setting is missing and the section still works. The
 * ConfigError (variable names and reason codes only, never the value) is reported, as for the venue pages.
 */
function orNull(read: () => string | undefined): string | null {
  try {
    return read() ?? null;
  } catch (error) {
    reportError(error);
    return null;
  }
}

/** GET /api/connector: the switch (read through app.connector_enabled) and the tenant's grants, in one call (public.connector_state). */
export async function readConnector(supabase: SupabaseClient): Promise<ConnectorState> {
  const { data, error } = await supabase.rpc("connector_state");
  if (error) throw mapConnectorDbError(error);
  const state = parseReply(connectorStateReply, data);
  const origin = orNull(readAppOrigin);
  return parseReply(connectorState, {
    ...state,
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
      const { error: oauthError } = await supabase.auth.oauth.revokeGrant({
        clientId: reply.clientId,
      });
      // auth-js answers { error } rather than throwing; either way the refresh tokens may have survived, so it is reported (names only).
      if (oauthError)
        reportError(new Error(`connector: Supabase grant not revoked (${oauthError.name})`));
    } catch (thrown) {
      reportError(thrown);
    }
  }
  return revokeOutput.parse({ changed: reply.changed });
}
