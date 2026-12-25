import { describe, expect, it } from "vitest";
import { unsentLines } from "@/lib/orders/order-view";
import { overlayOrder } from "@/lib/sync/overlay";
import { readCovering, unreadOutcomes } from "@/lib/sync/settled";
import type { OutcomeRecord, SettledEffect } from "@/lib/sync/types";
import type { OrderLine, OrderView } from "@/server/orders/output";
import type { SyncKind } from "@/server/sync/constants";
import { LINE_SOUP, LINE_STEW, OIDS, ORDER_VIEW } from "../../helpers/orders-data";
import { DEMO, editDraft, opId, queued, SYNC_IDS } from "../../helpers/sync-data";

// An op the server has taken leaves the outbox before the page has read the order again. What the server answered for it stays on the
// comanda until a live read that began afterwards has succeeded.
const S1 = SYNC_IDS.s1; // = OIDS.session
const EMPTY: OrderView = { ...ORDER_VIEW, lines: [] };
const later = (line: OrderLine, extra: Partial<OrderLine> = {}): OrderLine => ({
  ...line,
  updatedAt: "2026-11-02T19:35:00.5+00:00",
  ...extra,
});
const settled = (
  seq: number,
  kind: SyncKind,
  unread: SettledEffect | undefined,
  extra: Partial<OutcomeRecord> = {},
): OutcomeRecord => ({
  opId: opId(seq),
  seq,
  kind,
  userId: DEMO.id,
  scope: { sessionId: S1 },
  label: {},
  clientTs: "2026-11-02T19:30:00.000Z",
  status: "applied",
  settledAt: 1,
  seen: false,
  ...(unread ? { unread } : {}),
  ...extra,
});
const overlay = (view: OrderView | null, outcomes: OutcomeRecord[], ops = [] as never[]) =>
  overlayOrder(view, ops, S1, outcomes);

describe("overlayOrder with settled ops the view does not have yet", () => {
  it("an applied add shows as the server's line, with nothing marked in coda", () => {
    const lines = overlay(EMPTY, [settled(1, "add_line", { lines: [LINE_STEW] })])!.lines;
    expect(lines).toEqual([LINE_STEW]);
  });

  it("a line the view already has is not doubled", () => {
    const lines = overlay(ORDER_VIEW, [settled(1, "add_line", { lines: [LINE_STEW] })])!.lines;
    expect(lines).toEqual(ORDER_VIEW.lines);
  });

  it("an applied fire makes the line fired although it keeps its updatedAt: nothing is left to send", () => {
    const fired = { ...LINE_STEW, state: "fired" as const };
    const lines = overlay({ ...ORDER_VIEW, lines: [LINE_STEW] }, [
      settled(1, "fire", { lines: [fired] }),
    ])!.lines;
    expect(lines).toEqual([fired]);
    expect(unsentLines(lines)).toEqual([]);
  });

  it("add, edit and fire settled in turn end as the last answer", () => {
    const edited = later(LINE_STEW, { qty: 3 });
    const lines = overlay(EMPTY, [
      settled(3, "fire", { lines: [{ ...edited, state: "fired" }] }),
      settled(1, "add_line", { lines: [LINE_STEW] }),
      settled(2, "edit_line", { lines: [edited] }),
    ])!.lines;
    expect(lines).toEqual([{ ...edited, state: "fired" }]);
  });

  it("an applied removal takes the line away; an applied void leaves it, voided", () => {
    const gone = later(LINE_STEW, { state: "voided" });
    expect(
      overlay(ORDER_VIEW, [settled(1, "remove_line", { lines: [gone] })])!.lines.map((l) => l.id),
    ).toEqual([LINE_SOUP.id]);
    const fired = { ...ORDER_VIEW, lines: [{ ...LINE_STEW, state: "fired" as const }] };
    expect(overlay(fired, [settled(1, "void_line", { lines: [gone] })])!.lines).toEqual([gone]);
  });

  it("a draft a colleague removed never comes back, as Stornato or otherwise, from a fire or a replayed add", () => {
    const removed = later(LINE_STEW, { state: "voided" });
    const soup = { ...LINE_SOUP, state: "fired" as const };
    const fire = settled(2, "fire", { lines: [soup, removed] });
    expect(overlay({ ...ORDER_VIEW, lines: [LINE_SOUP] }, [fire])!.lines).toEqual([soup]);
    expect(overlay(ORDER_VIEW, [fire])!.lines).toEqual([soup]);
    expect(overlay(EMPTY, [settled(1, "add_line", { lines: [removed] })])!.lines).toEqual([]);
  });

  it("never puts an older answer over a newer view: a colleague's later edit, a line fired meanwhile", () => {
    const colleague = later(LINE_STEW, { qty: 5 });
    const fired = { ...LINE_SOUP, state: "fired" as const };
    const view = { ...ORDER_VIEW, lines: [colleague, fired] };
    const lines = overlay(view, [
      settled(1, "edit_line", { lines: [LINE_STEW] }),
      settled(2, "edit_line", { lines: [later(LINE_SOUP)] }),
    ])!.lines;
    expect(lines).toEqual([colleague, fired]);
  });

  it("an op still in the outbox goes on top of the settled line", () => {
    const edit = queued({ ...editDraft(2, 1), payload: { lineId: LINE_STEW.id, qty: 4 } }, 2);
    const add = settled(1, "add_line", { lines: [LINE_STEW] });
    const lines = overlayOrder(EMPTY, [edit], S1, [add])!.lines;
    expect(lines).toHaveLength(1);
    expect(lines[0]).toMatchObject({ qty: 4, queue: "edit" });
    expect(lines[0]!.queuedAddOpId).toBeUndefined();
  });

  it("another session's outcomes and those with nothing to show change nothing", () => {
    const outcomes = [
      settled(1, "add_line", { lines: [LINE_STEW] }, { scope: { sessionId: SYNC_IDS.s2 } }),
      settled(2, "add_line", undefined, { status: "rejected" }),
    ];
    expect(overlay(EMPTY, outcomes)!.lines).toEqual([]);
  });

  it("a table whose opening was applied before any read shows what the server answered, and no made-up openedToday", () => {
    const session = {
      id: S1,
      tableId: OIDS.table,
      tableName: "Tavolo 1 (demo)",
      covers: 2,
      openedAt: "2026-11-02T19:14:00+00:00",
      businessDate: "2026-11-02",
      waiter: DEMO,
      billRequested: false,
      coperto: null,
    };
    const result = overlay(null, [
      settled(1, "open_table", { lines: [], session }),
      settled(2, "add_line", { lines: [LINE_STEW] }),
    ])!;
    expect(result.session).toEqual({
      source: "settled",
      id: S1,
      tableId: OIDS.table,
      tableName: "Tavolo 1 (demo)",
      covers: 2,
      status: "open",
      billRequested: false,
      closed: false,
      openedAt: session.openedAt,
      openedBy: { displayName: DEMO.displayName },
      coperto: null,
    });
    expect(result.lines).toEqual([LINE_STEW]);
    expect(overlay(null, [settled(2, "add_line", { lines: [LINE_STEW] })])).toBeNull();
  });
});

describe("readCovering", () => {
  it("covers what had settled when the read began, not what settled while it ran", async () => {
    let now = ["a"];
    const read = async () => {
      now = ["a", "b"];
      return { ok: true };
    };
    expect((await readCovering(read, () => now)).covered).toEqual(["a"]);
  });

  it("covers nothing when the read failed or came from the worker's copy", async () => {
    const covered = async (result: { ok: boolean; cachedAt?: string }) =>
      (
        await readCovering(
          async () => result,
          () => ["a"],
        )
      ).covered;
    expect(await covered({ ok: false })).toBeNull();
    expect(await covered({ ok: true, cachedAt: "2026-11-02T19:39:00.000Z" })).toBeNull();
  });
});

describe("unreadOutcomes", () => {
  it("keeps this session's outcomes that still carry their effect, minus those a live read has covered", () => {
    const effect = { lines: [LINE_STEW] };
    const all = [
      settled(1, "add_line", effect),
      settled(2, "edit_line", effect),
      settled(3, "edit_line", undefined),
      settled(4, "add_line", effect, { scope: { sessionId: SYNC_IDS.s2 } }),
    ];
    expect(unreadOutcomes(all, S1).map((o) => o.seq)).toEqual([1, 2]);
    expect(unreadOutcomes(all, S1, [opId(1)]).map((o) => o.seq)).toEqual([2]);
  });
});
