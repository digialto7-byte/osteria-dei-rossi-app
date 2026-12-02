import type { RowView } from "./day-view";

// The Prenotazioni board (founder 2026-12-02): tables against time. Pure: it only places what the API already decided (the bookings with their
// tables and times, the room's tables and groups); it computes no status, availability or table.

export interface BoardTable {
  id: string;
  name: string;
  position: number;
}
export interface BoardGroup {
  id: string;
  name: string;
  tableIds: string[];
}

export interface BoardColumn {
  tableId: string;
  name: string;
}
/** A group header over `span` columns from column `from`; `name` is null over the tables that belong to no group. */
export interface BoardHeader {
  name: string | null;
  from: number;
  span: number;
}
export interface BoardCard {
  row: RowView;
  tableId: string;
  /** Index into `slots` where the card starts, and how many slots it covers (at least 1). */
  startSlot: number;
  spanSlots: number;
  /** The lead table's name on a table joined to another one; null on the lead (and on a single table). */
  joinedTo: string | null;
}
export interface Board {
  slots: string[];
  columns: BoardColumn[];
  headers: BoardHeader[];
  cards: BoardCard[];
  /** Bookings with no table yet, by time. */
  unassigned: RowView[];
}

/** Statuses that no longer hold a table or need an answer: they are not drawn. */
const NOT_DRAWN = new Set(["declined", "cancelled", "expired", "no_show"]);

const minutesOf = (time: string): number => {
  const [h, m] = time.split(":").map(Number);
  return (h ?? 0) * 60 + (m ?? 0);
};
const label = (minutes: number): string =>
  `${String(Math.floor(minutes / 60) % 24).padStart(2, "0")}:${String(minutes % 60).padStart(2, "0")}`;
const lengthOf = (row: RowView): number =>
  Math.max(1, Math.round((Date.parse(row.endsAt) - Date.parse(row.startsAt)) / 60_000));

/** Lays the day's bookings on the room's tables. `slot` is the grid step in minutes. */
export function boardLayout(
  rows: readonly RowView[],
  tables: readonly BoardTable[],
  groups: readonly BoardGroup[],
  slot: number,
): Board {
  const shown = rows.filter((row) => !NOT_DRAWN.has(row.status));

  // Columns: each group's tables in table order, then the tables outside any group. A table in several groups sits under the first.
  const ordered = [...tables].sort(
    (a, b) => a.position - b.position || a.name.localeCompare(b.name),
  );
  const used = new Set<string>();
  const columns: BoardColumn[] = [];
  const headers: BoardHeader[] = [];
  const push = (name: string | null, members: readonly BoardTable[]) => {
    if (members.length === 0) return;
    headers.push({ name, from: columns.length, span: members.length });
    for (const member of members) columns.push({ tableId: member.id, name: member.name });
  };
  for (const group of groups) {
    const members = ordered.filter((tb) => group.tableIds.includes(tb.id) && !used.has(tb.id));
    members.forEach((tb) => used.add(tb.id));
    push(group.name, members);
  }
  push(
    null,
    ordered.filter((tb) => !used.has(tb.id)),
  );

  // A booking whose tables the room no longer lists (a table deactivated since) has nowhere to be drawn: it joins «Da assegnare», never vanishes.
  const known = new Set(ordered.map((tb) => tb.id));
  const onKnown = (row: RowView) => row.tables.some((assigned) => known.has(assigned.id));
  const unassigned = shown
    .filter((row) => !onKnown(row))
    .sort((a, b) => a.startsAt.localeCompare(b.startsAt));
  const placed = shown.filter(onKnown);
  if (placed.length === 0) return { slots: [], columns, headers, cards: [], unassigned };

  const first = Math.min(...placed.map((row) => minutesOf(row.time)));
  const last = Math.max(...placed.map((row) => minutesOf(row.time) + lengthOf(row)));
  const from = Math.floor(first / slot) * slot;
  const to = Math.ceil(last / slot) * slot;
  const slots: string[] = [];
  for (let at = from; at < to; at += slot) slots.push(label(at));

  const column = new Map(columns.map((c, index) => [c.tableId, index]));
  const cards: BoardCard[] = [];
  for (const row of placed) {
    const start = minutesOf(row.time);
    const startSlot = Math.floor((start - from) / slot);
    const spanSlots = Math.max(1, Math.ceil((start + lengthOf(row) - from) / slot) - startSlot);
    for (const assigned of row.tables) {
      cards.push({
        row,
        tableId: assigned.id,
        startSlot,
        spanSlots,
        joinedTo: assigned.joinedTo?.name ?? null,
      });
    }
  }
  // Table order of the columns, then time; a booking on a table the room no longer lists is dropped from the grid (the list still shows it).
  cards.sort(
    (a, b) =>
      (column.get(a.tableId) ?? 0) - (column.get(b.tableId) ?? 0) || a.startSlot - b.startSlot,
  );
  return { slots, columns, headers, cards: cards.filter((c) => column.has(c.tableId)), unassigned };
}
