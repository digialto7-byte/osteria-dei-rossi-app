import { describe, expect, it } from "vitest";
import { boardLayout, type BoardGroup, type BoardTable } from "@/lib/reservations/board-layout";
import type { RowView } from "@/lib/reservations/day-view";

const table = (id: string, name: string, position: number): BoardTable => ({ id, name, position });
const TABLES = [
  table("t1", "T1", 1),
  table("t2", "T2", 2),
  table("t3", "T3", 3),
  table("t4", "T4", 4),
];
const GROUPS: BoardGroup[] = [{ id: "g1", name: "Sala", tableIds: ["t1", "t2"] }];

let n = 0;
function row(over: Partial<RowView> & { time: string; minutes: number }): RowView {
  const { time, minutes, ...rest } = over;
  n += 1;
  const [h, m] = time.split(":").map(Number) as [number, number];
  const start = Date.UTC(2026, 11, 2, h, m);
  return {
    id: `r${n}`,
    time,
    startsAt: new Date(start).toISOString(),
    endsAt: new Date(start + minutes * 60_000).toISOString(),
    businessDate: "2026-12-02",
    serviceKey: "dinner",
    party: 2,
    status: "accepted",
    source: "staff",
    name: "Cliente Demo",
    phone: null,
    email: null,
    tables: [],
    leadTable: null,
    groupName: null,
    groupId: null,
    sessionId: null,
    actions: [],
    ...rest,
  } as RowView;
}

describe("boardLayout", () => {
  it("puts a booking on its table, from its start slot, spanning to its end", () => {
    const booking = row({
      time: "20:00",
      minutes: 90,
      tables: [{ id: "t1", name: "T1", joinedTo: null }],
      leadTable: { id: "t1", name: "T1" },
    });
    const board = boardLayout([booking], TABLES, GROUPS, 15);
    const card = board.cards.find((c) => c.tableId === "t1")!;
    expect(card.row.id).toBe(booking.id);
    expect(board.slots[card.startSlot]).toBe("20:00");
    expect(card.spanSlots).toBe(6);
    expect(card.joinedTo).toBeNull();
  });

  it("repeats a multi-table booking on every table, with a join marker on the non-lead ones", () => {
    const booking = row({
      time: "20:00",
      minutes: 60,
      tables: [
        { id: "t1", name: "T1", joinedTo: null },
        { id: "t2", name: "T2", joinedTo: { id: "t1", name: "T1" } },
      ],
      leadTable: { id: "t1", name: "T1" },
    });
    const { cards } = boardLayout([booking], TABLES, GROUPS, 15);
    expect(cards.map((c) => [c.tableId, c.joinedTo])).toEqual([
      ["t1", null],
      ["t2", "T1"],
    ]);
  });

  it("lists a booking with no table under «Da assegnare», in time order", () => {
    const late = row({ time: "21:00", minutes: 60 });
    const early = row({ time: "19:30", minutes: 60 });
    const board = boardLayout([late, early], TABLES, GROUPS, 15);
    expect(board.unassigned.map((r) => r.id)).toEqual([early.id, late.id]);
    expect(board.cards).toEqual([]);
  });

  it("never lets two bookings of one table share a grid cell when they start off the half hour (19:15 + 2 h, then 21:15)", () => {
    const on = [{ id: "t1", name: "T1", joinedTo: null }];
    const a = row({ time: "19:15", minutes: 120, tables: on });
    const b = row({ time: "21:15", minutes: 60, tables: on });
    const { cards } = boardLayout([a, b], TABLES, GROUPS, 15);
    const [first, second] = cards;
    expect(first!.startSlot + first!.spanSlots).toBeLessThanOrEqual(second!.startSlot);
  });

  it("puts a booking on a table the room no longer lists under «Da assegnare», not nowhere", () => {
    const gone = row({
      time: "20:00",
      minutes: 60,
      tables: [{ id: "tx", name: "Tavolo vecchio", joinedTo: null }],
    });
    const board = boardLayout([gone], TABLES, GROUPS, 15);
    expect(board.cards).toEqual([]);
    expect(board.unassigned.map((r) => r.id)).toEqual([gone.id]);
  });

  it("leaves out bookings that no longer hold a table (declined, cancelled, expired, no-show)", () => {
    const gone = ["declined", "cancelled", "expired", "no_show"].map((status) =>
      row({
        time: "20:00",
        minutes: 60,
        status: status as RowView["status"],
        tables: [{ id: "t1", name: "T1", joinedTo: null }],
      }),
    );
    const board = boardLayout(gone, TABLES, GROUPS, 15);
    expect(board.cards).toEqual([]);
    expect(board.unassigned).toEqual([]);
  });

  it("orders the columns by group, then the tables outside any group, and spans the group header", () => {
    const board = boardLayout([], TABLES, GROUPS, 15);
    expect(board.columns.map((c) => c.tableId)).toEqual(["t1", "t2", "t3", "t4"]);
    expect(board.headers).toEqual([
      { name: "Sala", from: 0, span: 2 },
      { name: null, from: 2, span: 2 },
    ]);
  });

  it("covers the earliest start to the latest end, rounded to the slot, and is empty with no booking", () => {
    const a = row({
      time: "19:40",
      minutes: 50,
      tables: [{ id: "t3", name: "T3", joinedTo: null }],
    });
    const board = boardLayout([a], TABLES, GROUPS, 15);
    expect(board.slots[0]).toBe("19:30");
    expect(board.slots.at(-1)).toBe("20:15");
    expect(boardLayout([], TABLES, GROUPS, 15).slots).toEqual([]);
  });
});
