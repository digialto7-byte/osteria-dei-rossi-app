import type { CSSProperties } from "react";
import { comandaView } from "@/lib/printing/comanda-view";
import { PRINT_FONT, pm } from "@/lib/printing/sheet";
import type { KitchenTicket } from "@/server/kitchen/output";

/**
 * One printed comanda, 62 mm wide, its length set by the content (comanda printing PR 2). Large type, readable at arm's length on the kitchen
 * board: the table, covers and uscita, the time and who sent it, then every dish with its quantity or weight, its note, «Da dividere», and a
 * voided dish struck through with its reason, all in the kitchen screen's words. A reprint says «RISTAMPA», so the kitchen never cooks it twice.
 */
/**
 * The ticket's own font, line height and padding: the off-screen measure and the printed page render the same box, so the page length is the
 * printed height (a different font in the measure could wrap a dish onto one more line and cut the last one off the paper).
 */
export const COMANDA_TICKET_STYLE: CSSProperties = {
  padding: `${pm(2)} ${pm(2.5)} ${pm(6)}`,
  color: "#000",
  background: "#fff",
  fontFamily: PRINT_FONT,
  lineHeight: 1.2,
};

export function ComandaTicket({
  ticket,
  reprintLabel,
}: {
  ticket: KitchenTicket;
  reprintLabel?: string;
}) {
  const view = comandaView(ticket);
  return (
    <div style={COMANDA_TICKET_STYLE} data-testid="comanda-ticket">
      {reprintLabel && (
        <p
          style={{
            margin: `0 0 ${pm(1)}`,
            fontSize: pm(3.2),
            fontWeight: 700,
            letterSpacing: "0.08em",
          }}
        >
          {reprintLabel}
        </p>
      )}
      <p
        style={{
          margin: 0,
          fontSize: pm(7),
          lineHeight: 1.05,
          fontWeight: 800,
          overflowWrap: "anywhere",
        }}
      >
        {view.table}
      </p>
      <p style={{ margin: `${pm(1)} 0 0`, fontSize: pm(4.6), lineHeight: 1.15, fontWeight: 700 }}>
        {view.uscita} · {view.covers}
        {view.addition ? ` · ${view.addition.toUpperCase()}` : ""}
      </p>
      <p style={{ margin: `${pm(0.6)} 0 ${pm(1.5)}`, fontSize: pm(3.4), lineHeight: 1.2 }}>
        {view.sent}
      </p>
      <div style={{ borderTop: `${pm(0.5)} solid #000` }} />
      {view.lines.map((line) => (
        <div
          key={line.id}
          style={{ padding: `${pm(1.6)} 0`, borderBottom: `${pm(0.2)} dashed #000` }}
          data-line-id={line.id}
        >
          <p
            style={{
              margin: 0,
              fontSize: pm(5),
              lineHeight: 1.15,
              fontWeight: 700,
              overflowWrap: "anywhere",
              textDecoration: line.voided ? "line-through" : "none",
            }}
          >
            {line.text}
          </p>
          {line.sharedText && (
            <p style={{ margin: `${pm(0.6)} 0 0`, fontSize: pm(3.6), fontWeight: 700 }}>
              {line.sharedText}
            </p>
          )}
          {line.note && (
            <p
              style={{
                margin: `${pm(0.6)} 0 0`,
                fontSize: pm(4),
                lineHeight: 1.2,
                fontStyle: "italic",
                overflowWrap: "anywhere",
              }}
            >
              {line.note}
            </p>
          )}
          {line.voidText && (
            <p style={{ margin: `${pm(0.6)} 0 0`, fontSize: pm(4), fontWeight: 800 }}>
              {line.voidText}
            </p>
          )}
        </div>
      ))}
    </div>
  );
}
