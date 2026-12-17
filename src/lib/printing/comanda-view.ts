import { firedLine, ticketHeading, type FiredLineView } from "@/lib/kitchen/kitchen-view";
import { t } from "@/lib/i18n";
import { DEFAULT_LOCALE, type Locale } from "@/lib/i18n/locale";
import type { KitchenTicket } from "@/server/kitchen/output";

// The printed comanda (comanda printing PR 2, plan 2026-12-13 §6, ADR-052). Its words are the kitchen screen's own (ticketHeading, firedLine),
// so the paper says exactly what the screen says for that send: no second formula. No euro value: a kitchen ticket carries none.

export interface ComandaView {
  table: string;
  covers: string;
  /** "1ª uscita" or "Subito". */
  uscita: string;
  /** "Aggiunta" for a later ticket of the same uscita, else null. */
  addition: string | null;
  /** "20:31 · Cameriere Demo". */
  sent: string;
  lines: (FiredLineView & { id: string; sharedText: string | null })[];
}

export function comandaView(ticket: KitchenTicket, locale: Locale = DEFAULT_LOCALE): ComandaView {
  const heading = ticketHeading(ticket, locale);
  return {
    table: heading.table,
    covers: heading.covers,
    uscita: heading.course,
    addition: heading.segueBadge,
    sent: heading.sent,
    lines: ticket.lines.map((line) => {
      const view = firedLine(line, locale);
      return {
        ...view,
        id: line.id,
        sharedText: view.shared ? t("orders.line.shared", {}, locale) : null,
      };
    }),
  };
}

/** How long after «Invia» an applied send still opens the print sheet by itself. Later (a sync replay) prints nothing: «Ristampa» is there. */
export const AUTO_PRINT_WINDOW_MS = 20_000;
/** How long the «Stampa comanda» bar stays after an automatic print. */
export const AUTO_PRINT_BAR_MS = 30_000;
/** A printed comanda is at least this long (the cutter and the board clip need some paper). */
export const COMANDA_MIN_MM = 30;

/**
 * Whether a send this tab queued opens the print sheet by itself: the venue switched it on, the server applied the op (not a conflict, a
 * rejection, a duplicate of an earlier send or a drop), it settled within the window (so not a later sync replay), and the page is in view.
 */
export function shouldAutoPrint(input: {
  enabled: boolean;
  status: string;
  queuedAt: number;
  settledAt: number;
  visible: boolean;
}): boolean {
  return (
    input.enabled &&
    input.status === "applied" &&
    input.visible &&
    input.settledAt >= input.queuedAt &&
    input.settledAt - input.queuedAt <= AUTO_PRINT_WINDOW_MS
  );
}

/** The print read of these lines: `/api/kitchen/tickets/print?lines=a,b` (at most 50 ids, the first ones kept). */
export function comandaPrintUrl(lineIds: readonly string[]): string {
  return `/api/kitchen/tickets/print?lines=${[...new Set(lineIds)].slice(0, 50).map(encodeURIComponent).join(",")}`;
}
