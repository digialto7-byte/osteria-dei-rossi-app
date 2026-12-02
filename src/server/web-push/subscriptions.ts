import "server-only";
import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { ApiError } from "@/lib/api/errors";
import { readPushEnv } from "@/lib/env";
import { t } from "@/lib/i18n";
import type { DbError } from "@/server/master/db-errors";
import { loadVapid, sendPush, type SendDeps } from "@/server/web-push/webpush";

// The settings card's server side (ADR-051): subscribe, unsubscribe and a test push to the caller's own browsers. Postgres checks the role, the endpoint
// allowlist and the keys again (push_subscribe); the user's own client is used throughout (RLS: own rows only). Nothing here logs.

export const MAX_PUSH_BODY_BYTES = 4096;

const endpoint = z.string().min(20).max(1024).startsWith("https://");
export const subscribeBody = z
  .object({
    endpoint,
    keys: z
      .object({
        p256dh: z.string().regex(/^B[A-Za-z0-9_-]{86}$/),
        auth: z.string().regex(/^[A-Za-z0-9_-]{22}$/),
      })
      .strict(),
  })
  .strict();
export const unsubscribeBody = z.object({ endpoint }).strict();
export type SubscribeBody = z.infer<typeof subscribeBody>;

/** The test push: the type and the link only. */
export const TEST_PAYLOAD = { v: 1, type: "test", url: "/impostazioni/notifiche" } as const;
/** Test pushes per person, within the window (per server instance; the push services rate-limit too). */
export const TEST_LIMIT = 3;
export const TEST_WINDOW_MS = 10 * 60 * 1000;
const tests = new Map<string, number[]>();

function mapPushDbError(error: DbError): ApiError | Error {
  if (error.code === "42501") return new ApiError(403, "forbidden", t("webPush.error.forbidden"));
  if (error.code === "22023")
    return new ApiError(400, "invalid_request", t("webPush.error.invalid"));
  if (error.code === "P0001" && error.message === "too_many_subscriptions") {
    return new ApiError(409, "conflict", t("webPush.error.tooMany"));
  }
  return new Error(`Unexpected database error ${error.code ?? "(no code)"}`);
}

/** Saves this browser for the caller; the user agent comes from the request (shortened by Postgres). */
export async function subscribe(
  supabase: SupabaseClient,
  body: SubscribeBody,
  userAgent: string | null,
) {
  const { data, error } = await supabase.rpc("push_subscribe", {
    p_body: {
      endpoint: body.endpoint,
      keys: body.keys,
      userAgent: userAgent ? userAgent.slice(0, 400) : null,
    },
  });
  if (error) throw mapPushDbError(error);
  return z.object({ id: z.string(), created: z.boolean() }).parse(data);
}

export async function unsubscribe(supabase: SupabaseClient, endpointUrl: string) {
  const { data, error } = await supabase.rpc("push_unsubscribe", { p_endpoint: endpointUrl });
  if (error) throw mapPushDbError(error);
  return z.object({ removed: z.boolean() }).parse(data);
}

/** Sends the test push to each of the caller's own browsers (RLS); a browser the push service no longer knows is removed. */
export async function sendTest(
  supabase: SupabaseClient,
  authId: string,
  deps: { fetch?: SendDeps["fetch"]; now?: () => number } = {},
) {
  // The keys first: a misconfigured server must not use up the person's tests.
  const env = readPushEnv();
  const vapid = loadVapid(env.privateKey, env.publicKey, env.subject);
  const now = (deps.now ?? Date.now)();
  const recent = (tests.get(authId) ?? []).filter((at) => now - at < TEST_WINDOW_MS);
  if (recent.length >= TEST_LIMIT)
    throw new ApiError(429, "rate_limited", t("webPush.error.rateLimited"));
  tests.set(authId, [...recent, now]);
  const { data, error } = await supabase.from("push_subscription").select("endpoint, p256dh, auth");
  if (error) throw mapPushDbError(error);
  const rows = z
    .array(z.object({ endpoint: z.string(), p256dh: z.string(), auth: z.string() }))
    .parse(data);
  const result = { sent: 0, gone: 0, failed: 0 };
  // At most 10 browsers per person, all at once: a slow push service costs one timeout, not ten.
  await Promise.all(
    rows.map(async (row) => {
      const outcome = await sendPush(
        { ...row, payload: TEST_PAYLOAD },
        { vapid, fetch: deps.fetch },
      );
      if (outcome.outcome === "sent") result.sent += 1;
      else if (outcome.outcome === "gone") {
        result.gone += 1;
        await unsubscribe(supabase, row.endpoint);
      } else result.failed += 1;
    }),
  );
  return result;
}

/** Tests only. */
export function resetTestLimits() {
  tests.clear();
}
