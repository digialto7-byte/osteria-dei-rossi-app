import "server-only";
import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { reportError } from "@/lib/observability/report";
import { sendPush, type PushOutcome, type SendDeps, type Vapid } from "@/server/web-push/webpush";

// Web push for new reservations and guest cancellations (ADR-051): the one place where the secret-key client meets the push services. `admin` is handed in by withCron, so this module is
// only reachable from the cron route. Per delivery: send -> finish. A delivery that fails never stops the rest, and nothing but ids, outcomes and codes is logged:
// no endpoint, key, payload or venue name.

/** Deliveries per run (app.push_claim_at accepts 1..50). */
export const PUSH_BATCH = 50;
/** Deliveries sent at the same time: with PUSH_TIMEOUT_MS of 10 s, a batch of 50 that all time out takes 50 s, under the route's 60 s. */
export const PUSH_CONCURRENCY = 10;
/** No new round starts after this long, so the claim's bookkeeping always finishes inside the route's 60 s; rows not started come back after their lease. */
export const PUSH_ROUND_BUDGET_MS = 40_000;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/** A claimed delivery, exactly as app.push_claim_at builds it; the payload is the type, the venue and the link, nothing else. */
export const claimedPush = z
  .object({
    id: z.string().regex(UUID),
    endpoint: z.string().min(20).max(1024),
    p256dh: z.string().regex(/^B[A-Za-z0-9_-]{86}$/),
    auth: z.string().regex(/^[A-Za-z0-9_-]{22}$/),
    topic: z.string().regex(/^[0-9a-f]{32}$/),
    payload: z
      .object({
        v: z.literal(1),
        type: z.enum([
          "reservation.request",
          "reservation.new",
          "reservation.cancelled",
          "reservation.request_cancelled",
        ]),
        venue: z.string().min(1).max(200),
        url: z.string().regex(/^\/prenotazioni\?data=\d{4}-\d{2}-\d{2}$/),
      })
      .strict(),
  })
  .strict();

export interface WebPushJobDeps {
  /** The secret-key client; only the claim and the finish are called on it. */
  admin: SupabaseClient;
  vapid: Vapid;
  fetch?: SendDeps["fetch"];
  /** Milliseconds; defaults to Date.now (tests move it). */
  clock?: () => number;
  /** One JSON line per delivery; defaults to console.warn. */
  log?: (entry: Record<string, string>) => void;
}

export interface WebPushJobResult {
  handled: number;
  sent: number;
  gone: number;
  failed: number;
}

const defaultLog = (entry: Record<string, string>) =>
  console.warn(JSON.stringify({ event: "web-push", ...entry }));
const codeOf = (error: unknown) =>
  typeof error === "object" && error !== null && "code" in error ? String(error.code) : "unknown";

export async function runWebPushJob(deps: WebPushJobDeps): Promise<WebPushJobResult> {
  const { admin } = deps;
  const log = deps.log ?? defaultLog;

  const claim = await admin.rpc("push_claim", { p_limit: PUSH_BATCH });
  if (claim.error) throw new Error(`push_claim failed: ${codeOf(claim.error)}`);
  if (!Array.isArray(claim.data)) throw new Error("push_claim returned no list");

  const result: WebPushJobResult = { handled: 0, sent: 0, gone: 0, failed: 0 };

  /** Records the outcome. A failure to record is reported by code; the delivery's lease then runs out and the database retries it. */
  const finish = async (id: string, outcome: PushOutcome) => {
    try {
      const { error } = await admin.rpc("push_finish", {
        p_id: id,
        p_outcome: outcome.outcome,
        p_error: outcome.outcome === "sent" ? null : outcome.code,
      });
      if (error) reportError(new Error(`push_finish failed: ${codeOf(error)}`));
    } catch {
      reportError(new Error("push_finish failed: unknown"));
    }
  };

  const one = async (raw: unknown) => {
    result.handled += 1;
    const parsed = claimedPush.safeParse(raw);
    if (!parsed.success) {
      // Not a delivery this version can send. Without an id there is nothing to finish; with one it is refused for good.
      const id = typeof raw === "object" && raw !== null ? (raw as { id?: unknown }).id : undefined;
      result.failed += 1;
      if (typeof id === "string" && UUID.test(id)) {
        log({ id, outcome: "rejected", code: "row_invalid" });
        await finish(id, { outcome: "rejected", code: "row_invalid" });
      } else {
        log({ outcome: "rejected", code: "row_invalid" });
      }
      return;
    }
    const row = parsed.data;
    const outcome = await sendPush(
      {
        endpoint: row.endpoint,
        p256dh: row.p256dh,
        auth: row.auth,
        topic: row.topic,
        payload: row.payload,
      },
      { vapid: deps.vapid, fetch: deps.fetch },
    );
    if (outcome.outcome === "sent") result.sent += 1;
    else if (outcome.outcome === "gone") result.gone += 1;
    else result.failed += 1;
    log(
      outcome.outcome === "sent"
        ? { id: row.id, outcome: "sent" }
        : { id: row.id, outcome: outcome.outcome, code: outcome.code },
    );
    await finish(row.id, outcome);
  };

  const rows = claim.data as unknown[];
  const started = (deps.clock ?? Date.now)();
  for (let i = 0; i < rows.length; i += PUSH_CONCURRENCY) {
    if ((deps.clock ?? Date.now)() - started > PUSH_ROUND_BUDGET_MS) break;
    await Promise.all(rows.slice(i, i + PUSH_CONCURRENCY).map(one));
  }
  return result;
}
