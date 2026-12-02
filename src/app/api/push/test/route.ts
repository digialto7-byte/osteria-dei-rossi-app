import { withApi } from "@/lib/api/with-api";
import { sendTest } from "@/server/web-push/subscriptions";

/** «Invia una prova»: a test push to the caller's own browsers (ADR-051), at most 3 in 10 minutes. Owner and admin. */
export const POST = withApi({ roles: ["owner", "admin"] }, async ({ supabase, session }) =>
  Response.json(await sendTest(supabase, session.authId)),
);
