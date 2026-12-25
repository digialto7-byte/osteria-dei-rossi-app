"use client";

import { useLayoutEffect, useRef, useState, type CSSProperties } from "react";
import { Button } from "@/components/ui";
import { t } from "@/lib/i18n";
import { COMANDA_MIN_MM } from "@/lib/printing/comanda-view";
import { LABEL_WIDTH_MM } from "@/lib/printing/settings";
import { lengthFromPx, pm } from "@/lib/printing/sheet";
import type { KitchenTicket } from "@/server/kitchen/output";
import { ComandaTicket } from "./comanda-ticket";
import { PrintControls } from "./print-controls";
import { PrintPage, PrintSheet } from "./print-sheet";

/**
 * The printed comanda (comanda printing PR 2, plan 2026-12-13 §6, ADR-052): measures the tickets at real size off screen, then hands the print
 * sheet one page per ticket, 62 mm wide and as long as the longest ticket (one `@page` per job), at the venue's scale. A bar at the bottom of
 * the screen holds «Stampa comanda» (with the never-silent fallback) and «Chiudi». `auto`: the print sheet opens by itself once (after a send),
 * and the bar goes after 30 s; the kitchen screen stays the source of truth, so a dismissed sheet loses nothing.
 */
export function ComandaPrint({
  tickets,
  scalePct,
  reprint = false,
  auto = false,
  onClose,
}: {
  tickets: KitchenTicket[];
  scalePct: number;
  reprint?: boolean;
  auto?: boolean;
  onClose: () => void;
}) {
  const measure = useRef<HTMLDivElement>(null);
  const [lengthMm, setLengthMm] = useState<number | null>(null);
  const [sheetReady, setSheetReady] = useState(false);
  const reprintLabel = reprint ? t("print.comanda.reprintMark") : undefined;

  useLayoutEffect(() => {
    const box = measure.current;
    if (!box) return;
    const tallest = Math.max(
      0,
      ...Array.from(box.children).map((child) => (child as HTMLElement).offsetHeight),
    );
    // Measuring the rendered tickets is the effect's job here: their height depends on the text and the fonts.
    setLengthMm(lengthFromPx(tallest, COMANDA_MIN_MM));
  }, [tickets, reprintLabel]);

  return (
    <>
      <div
        ref={measure}
        aria-hidden="true"
        data-testid="comanda-measure"
        style={
          {
            position: "fixed",
            left: "-10000px",
            top: 0,
            visibility: "hidden",
            pointerEvents: "none",
            ["--pmm"]: "1mm",
          } as CSSProperties
        }
      >
        {tickets.map((ticket) => (
          <div key={ticket.key} style={{ width: pm(LABEL_WIDTH_MM) }}>
            <ComandaTicket ticket={ticket} reprintLabel={reprintLabel} />
          </div>
        ))}
      </div>
      {lengthMm !== null && (
        <PrintSheet
          size={{ widthMm: LABEL_WIDTH_MM, lengthMm, scalePct }}
          onReady={() => setSheetReady(true)}
        >
          {tickets.map((ticket) => (
            <PrintPage key={ticket.key} widthMm={LABEL_WIDTH_MM} lengthMm={lengthMm}>
              <ComandaTicket ticket={ticket} reprintLabel={reprintLabel} />
            </PrintPage>
          ))}
        </PrintSheet>
      )}
      <div
        role="dialog"
        aria-label={t("print.comanda.title")}
        data-testid="comanda-print"
        className="fixed inset-x-0 bottom-0 z-50 flex flex-col gap-3 border-t border-rule-strong bg-surface p-4 shadow-[0_-4px_16px_rgb(0_0_0/0.18)]"
      >
        <p className="font-bold">
          {t(tickets.length === 1 ? "print.comanda.readyOne" : "print.comanda.readyMany", {
            table: tickets[0]?.tableName ?? "",
            count: tickets.length,
          })}
        </p>
        <PrintControls
          label={t("print.comanda.button")}
          disabled={lengthMm === null || !sheetReady}
          autoStart={auto}
        />
        <Button variant="secondary" onClick={onClose}>
          {t("print.comanda.close")}
        </Button>
      </div>
    </>
  );
}
