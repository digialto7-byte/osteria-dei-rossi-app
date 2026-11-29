import { z } from "zod";

/** POST /api/connector/switch: the venue's switch for the Claude connector (MCP plan §6). Extra keys are an error. */
export const switchBody = z.strictObject({ enabled: z.boolean() });
export type SwitchBody = z.infer<typeof switchBody>;

/** The grant id of POST /api/connector/grants/[id]/revoke. */
export const grantParams = z.object({ id: z.uuid() });

/** Bodies that carry nothing. */
export const emptyBody = z.strictObject({});

/** Every connector body is a few bytes. */
export const MAX_CONNECTOR_BODY_BYTES = 1024;
