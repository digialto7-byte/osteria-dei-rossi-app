import { withApi } from "@/lib/api/with-api";
import {
  MAX_PUSH_BODY_BYTES,
  subscribe,
  subscribeBody,
  unsubscribe,
  unsubscribeBody,
} from "@/server/web-push/subscriptions";

/** Turns on new-reservation notifications on this browser (ADR-051). Owner and admin; Postgres checks the role, the endpoint and the keys again. */
export const POST = withApi(
  { roles: ["owner", "admin"], body: subscribeBody, maxBodyBytes: MAX_PUSH_BODY_BYTES },
  async ({ supabase, body, request }) =>
    Response.json(await subscribe(supabase, body, request.headers.get("user-agent"))),
);

/** Turns them off on this browser. Any role: a person may always remove their own browser (Postgres touches only the caller's rows). */
export const DELETE = withApi(
  {
    roles: ["owner", "admin", "chef", "waiter"],
    body: unsubscribeBody,
    maxBodyBytes: MAX_PUSH_BODY_BYTES,
  },
  async ({ supabase, body }) => Response.json(await unsubscribe(supabase, body.endpoint)),
);
