import { z } from "zod";

/** One consent grant as public.connector_grants() lists it (MCP plan §6): who, the client, mine, the dates and the status. No ids of people. */
export const connectorGrant = z.strictObject({
  id: z.uuid(),
  userName: z.string(),
  clientName: z.string(),
  mine: z.boolean(),
  grantedAt: z.string(),
  expiresAt: z.string(),
  revokedAt: z.string().nullable(),
  status: z.enum(["active", "expired", "revoked"]),
});
export type ConnectorGrant = z.infer<typeof connectorGrant>;

/** What public.connector_state answers: the switch and the grants. */
export const connectorStateReply = z.strictObject({
  enabled: z.boolean(),
  grants: z.array(connectorGrant),
});

/** GET /api/connector: the switch, the grants, and what the help block needs (the MCP URL and the client id; neither is a secret). */
export const connectorState = z.strictObject({
  enabled: z.boolean(),
  grants: z.array(connectorGrant),
  mcpUrl: z.string().nullable(),
  clientId: z.string().nullable(),
});
export type ConnectorState = z.infer<typeof connectorState>;

/** What public.set_connector_enabled answers. */
export const switchReply = z.strictObject({ changed: z.boolean(), enabled: z.boolean() });

/** What public.connector_revoke answers: on a real revocation, whether the grant was the caller's own and its client id. */
export const revokeReply = z.union([
  z.strictObject({ changed: z.literal(false) }),
  z.strictObject({ changed: z.literal(true), self: z.boolean(), clientId: z.string() }),
]);

/** POST /api/connector/grants/[id]/revoke answers only whether something changed. */
export const revokeOutput = z.strictObject({ changed: z.boolean() });

/** Parses a database reply; on a mismatch the error names the paths and issue codes only, never the values. */
export function parseReply<S extends z.ZodType>(schema: S, data: unknown): z.infer<S> {
  const parsed = schema.safeParse(data);
  if (parsed.success) return parsed.data;
  const where = parsed.error.issues
    .slice(0, 5)
    .map((issue) => `${issue.code}@${issue.path.join(".") || "(root)"}`)
    .join(", ");
  throw new Error(`Unexpected connector reply: ${where}`);
}
