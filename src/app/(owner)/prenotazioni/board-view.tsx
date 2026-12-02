import type { CSSProperties } from "react";
import { Muted, SubHeading } from "@/components/ui";
import { t } from "@/lib/i18n";
import {
  boardLayout,
  type Board,
  type BoardGroup,
  type BoardTable,
} from "@/lib/reservations/board-layout";
import { rowTitle, statusWord, type RowView } from "@/lib/reservations/day-view";
import type { DayServiceView } from "./day-view";

// The booking slots start every 15 minutes by default (slot_minutes), so a 15-minute grid keeps two bookings of one table out of each other's cells.
const SLOT_MINUTES = 15;

/** One booking as a button: the time, the covers and the name; "con T1" on a table joined to another; a dashed border while it waits for an answer. */
function Card({
  row,
  joinedTo,
  selected,
  style,
  onSelect,
}: {
  row: RowView;
  joinedTo: string | null;
  selected: boolean;
  style?: CSSProperties;
  onSelect: (id: string) => void;
}) {
  return (
    <button
      type="button"
      data-board-card={row.id}
      aria-pressed={selected}
      aria-label={`${rowTitle(row)} · ${statusWord(row.status)}`}
      style={style}
      onClick={() => onSelect(row.id)}
      className={
        "num m-0.5 flex min-h-tap min-w-0 flex-col items-start justify-start overflow-hidden rounded-md border-[1.5px] bg-surface px-2 py-1 text-left text-sm " +
        (row.status === "pending" ? "border-dashed " : "") +
        (selected ? "border-ink outline-3 outline-focus" : "border-rule-strong")
      }
    >
      <span className="font-bold">
        {row.time} · {row.party}
      </span>
      <span className="w-full truncate">{row.name ?? "—"}</span>
      {joinedTo && (
        <span className="text-ink-muted">{t("reservations.board.joined", { lead: joinedTo })}</span>
      )}
    </button>
  );
}

/** PC: tables are the columns (group headers above), time the rows. */
function Columns({
  board,
  selectedId,
  onSelect,
}: {
  board: Board;
  selectedId: string | null;
  onSelect: (id: string) => void;
}) {
  const cols = board.columns.length;
  return (
    <div
      data-board-layout="columns"
      className="hidden overflow-x-auto lg:grid"
      style={{
        gridTemplateColumns: `4rem repeat(${cols}, minmax(8rem, 1fr))`,
        gridAutoRows: "minmax(1.5rem, auto)",
      }}
    >
      {board.headers.map((header) => (
        <div
          key={header.from}
          className="border-b border-rule-strong px-1 pb-1 font-bold text-ink-muted"
          style={{ gridRow: 1, gridColumn: `${header.from + 2} / span ${header.span}` }}
        >
          {header.name}
        </div>
      ))}
      {board.columns.map((column, index) => (
        <div
          key={column.tableId}
          className="px-1 font-bold"
          style={{ gridRow: 2, gridColumn: index + 2 }}
        >
          {column.name}
        </div>
      ))}
      {board.slots.map((slot, index) => (
        <div
          key={slot}
          className="num border-t border-rule text-ink-muted"
          style={{ gridRow: index + 3, gridColumn: 1 }}
        >
          {slot}
        </div>
      ))}
      {board.cards.map((card) => (
        <Card
          key={`${card.row.id}:${card.tableId}`}
          row={card.row}
          joinedTo={card.joinedTo}
          selected={selectedId === card.row.id}
          onSelect={onSelect}
          style={{
            gridRow: `${card.startSlot + 3} / span ${card.spanSlots}`,
            gridColumn: board.columns.findIndex((c) => c.tableId === card.tableId) + 2,
          }}
        />
      ))}
    </div>
  );
}

/** Phone (360 px): a row per table, time running to the right and scrolling sideways. */
function Rows({
  board,
  selectedId,
  onSelect,
}: {
  board: Board;
  selectedId: string | null;
  onSelect: (id: string) => void;
}) {
  const groupOf = new Map(board.headers.map((header) => [header.from, header.name]));
  return (
    <div
      data-board-layout="rows"
      className="grid overflow-x-auto lg:hidden"
      style={{
        gridTemplateColumns: `6rem repeat(${board.slots.length}, 3rem)`,
        gridAutoRows: "minmax(3rem, auto)",
      }}
    >
      {board.slots.map((slot, index) => (
        <div
          key={slot}
          className="num border-l border-rule pl-1 text-ink-muted"
          style={{ gridRow: 1, gridColumn: index + 2 }}
        >
          {slot}
        </div>
      ))}
      {board.columns.map((column, index) => (
        <div
          key={column.tableId}
          className="sticky left-0 z-10 flex flex-col justify-center border-t border-rule bg-paper pr-1 font-bold"
          style={{ gridRow: index + 2, gridColumn: 1 }}
        >
          {groupOf.get(index) && (
            <span className="text-xs font-normal text-ink-muted">{groupOf.get(index)}</span>
          )}
          <span>{column.name}</span>
        </div>
      ))}
      {board.cards.map((card) => (
        <Card
          key={`${card.row.id}:${card.tableId}`}
          row={card.row}
          joinedTo={card.joinedTo}
          selected={selectedId === card.row.id}
          onSelect={onSelect}
          style={{
            gridRow: board.columns.findIndex((c) => c.tableId === card.tableId) + 2,
            gridColumn: `${card.startSlot + 2} / span ${card.spanSlots}`,
          }}
        />
      ))}
    </div>
  );
}

/**
 * The board of the day (Schema): per service, the bookings as cards on the room's tables against time, and a «Da assegnare» strip for the ones with no table. Presentational:
 * the placing is `boardLayout` (src/lib/reservations/board-layout.ts); a tap on a card hands the booking id to the page, which shows the same row and sheets as the list.
 */
export function BoardView({
  services,
  tables,
  groups,
  selectedId,
  onSelect,
}: {
  services: DayServiceView[];
  tables: BoardTable[];
  groups: BoardGroup[];
  selectedId: string | null;
  onSelect: (id: string) => void;
}) {
  return (
    <div className="flex flex-col gap-6">
      {services.map((service) => {
        const board = boardLayout(service.reservations, tables, groups, SLOT_MINUTES);
        return (
          <section key={service.key} aria-label={service.name} className="flex flex-col gap-3">
            <SubHeading>{service.name}</SubHeading>
            {board.unassigned.length > 0 && (
              <div data-board-unassigned className="flex flex-col gap-1">
                <p className="font-bold">{t("reservations.board.unassigned")}</p>
                <div className="flex flex-wrap gap-1">
                  {board.unassigned.map((row) => (
                    <Card
                      key={row.id}
                      row={row}
                      joinedTo={null}
                      selected={selectedId === row.id}
                      onSelect={onSelect}
                      style={{ minWidth: "9rem" }}
                    />
                  ))}
                </div>
              </div>
            )}
            {board.cards.length === 0 ? (
              <Muted>{t("reservations.board.empty")}</Muted>
            ) : (
              <>
                <Columns board={board} selectedId={selectedId} onSelect={onSelect} />
                <Rows board={board} selectedId={selectedId} onSelect={onSelect} />
              </>
            )}
          </section>
        );
      })}
    </div>
  );
}
