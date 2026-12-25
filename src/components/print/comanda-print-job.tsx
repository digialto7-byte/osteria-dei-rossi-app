"use client";

import { useEffect, useState } from "react";
import { Button, ErrorAlert, Muted } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import { AUTO_PRINT_BAR_MS, comandaPrintUrl } from "@/lib/printing/comanda-view";
import type { KitchenTicket } from "@/server/kitchen/output";
import { ComandaPrint } from "./comanda-print";

export interface ComandaJob {
  /** A new id per job: the page keys the job on it, so a new job never shows the previous one's tickets or skips its automatic print. */
  id: number;
  lineIds: string[];
  /** After a send (opens the print sheet by itself, goes after 30 s) or «Ristampa» (marked RISTAMPA, stays until closed). */
  mode: "auto" | "reprint";
}

/**
 * Reads the tickets of a print job from GET /api/kitchen/tickets/print and shows the comanda bar. An automatic job that finds no ticket (all
 * dishes held for a later uscita) or cannot read one goes away without a word: the kitchen screen already has the send. A «Ristampa» says why.
 */
export function ComandaPrintJob({
  job,
  scalePct,
  onClose,
}: {
  job: ComandaJob;
  scalePct: number;
  onClose: () => void;
}) {
  const [tickets, setTickets] = useState<KitchenTicket[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const auto = job.mode === "auto";

  useEffect(() => {
    let live = true;
    void (async () => {
      const result = await apiJson<{ tickets: KitchenTicket[] }>(comandaPrintUrl(job.lineIds));
      if (!live) return;
      if (result.ok && result.data.tickets.length > 0) return setTickets(result.data.tickets);
      if (auto) return onClose();
      setError(result.ok ? t("print.comanda.none") : result.error.message);
    })();
    return () => {
      live = false;
    };
    // A job is read once; onClose changing identity must not read it again.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [job]);

  useEffect(() => {
    if (!auto || tickets === null) return;
    const timer = setTimeout(onClose, AUTO_PRINT_BAR_MS);
    return () => clearTimeout(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [auto, tickets]);

  if (tickets) {
    return (
      <ComandaPrint
        tickets={tickets}
        scalePct={scalePct}
        auto={auto}
        reprint={!auto}
        onClose={onClose}
      />
    );
  }
  if (auto) return null;
  return (
    <div
      role="dialog"
      aria-label={t("print.comanda.title")}
      data-testid="comanda-print"
      className="fixed inset-x-0 bottom-0 z-50 flex flex-col gap-3 border-t border-rule-strong bg-surface p-4"
    >
      {error ? <ErrorAlert message={error} /> : <Muted>{t("common.loading")}</Muted>}
      <Button variant="secondary" onClick={onClose}>
        {t("print.comanda.close")}
      </Button>
    </div>
  );
}
