import type { OrderLine } from "@/server/orders/output";
import type { StoredResult } from "@/server/sync/output";
import type { OutcomeRecord, SettledEffect } from "./types";

// Between the server's `applied` and the next read of the order (the comanda reads every 15 s and after each settle). The op has left the
// outbox, and the view on the screen, or the worker's copy of it, is from before: what the server answered is kept with the outcome and
// drawn over the view until a live read that BEGAN after the op settled has succeeded. A read that fails, or is answered from the
// worker's copy, proves nothing and drops nothing.

/** The effect to keep for an applied op, from the server's reply (every applied reply carries its lines, or the opened session). */
export function effectOf(
  reply: Extract<StoredResult, { status: "applied" }>["reply"],
): SettledEffect {
  if ("session" in reply) return { lines: [], session: reply.session };
  return { lines: "lines" in reply ? reply.lines : [reply.line] };
}

/** This session's outcomes whose effect no live read has covered yet; `covered` are op ids the view on the screen already includes. */
export function unreadOutcomes(
  outcomes: readonly OutcomeRecord[],
  sessionId: string,
  covered: readonly string[] = [],
): OutcomeRecord[] {
  return outcomes.filter(
    (o) => o.unread !== undefined && o.scope.sessionId === sessionId && !covered.includes(o.opId),
  );
}

const RANK: Record<OrderLine["state"], number> = { draft: 0, fired: 1, voided: 2 };

/**
 * Whether the server's answer is at least as new as the line on the view, so an old answer never hides a colleague's later change. The
 * state only moves forward (draft, fired, voided) and a fire does not touch `updatedAt`, so the state decides first.
 */
function atLeastAsNew(answer: OrderLine, shown: OrderLine): boolean {
  if (answer.state !== shown.state) return RANK[answer.state] > RANK[shown.state];
  return Date.parse(answer.updatedAt) >= Date.parse(shown.updatedAt);
}

/**
 * The view's lines with the settled effects on top, in `seq` order. The server never shows a line voided before it was sent (removed by
 * me, or by a colleague and then named in my fire's answer), so a voided answer only marks a line that is on the comanda as sent; over a
 * draft it takes the line away, and it never adds one.
 */
export function applySettled(
  lines: readonly OrderLine[],
  settled: readonly OutcomeRecord[],
): OrderLine[] {
  const result = [...lines];
  for (const outcome of [...settled].sort((a, b) => a.seq - b.seq)) {
    for (const answer of outcome.unread?.lines ?? []) {
      const index = result.findIndex((line) => line.id === answer.id);
      const shown = result[index];
      if (shown === undefined) {
        if (answer.state !== "voided") result.push(answer);
      } else if (answer.state === "voided" && shown.state === "draft") result.splice(index, 1);
      else if (atLeastAsNew(answer, shown)) result[index] = answer;
    }
  }
  return result;
}

/**
 * Reads the order and says which settled ops its answer covers: those settled BEFORE the read began, and only when it came back live.
 * Null when it proves nothing (it failed, or it is the worker's copy). An op that settles while the read runs waits for the next one.
 */
export async function readCovering<R extends { ok: boolean; cachedAt?: string }>(
  read: () => Promise<R>,
  unreadNow: () => string[],
): Promise<{ result: R; covered: string[] | null }> {
  const before = unreadNow();
  const result = await read();
  return { result, covered: result.ok && result.cachedAt === undefined ? before : null };
}
