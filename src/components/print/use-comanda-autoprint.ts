"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { AUTO_PRINT_WINDOW_MS, shouldAutoPrint } from "@/lib/printing/comanda-view";
import type { OutcomeRecord } from "@/lib/sync/types";
import type { ComandaJob } from "./comanda-print-job";
import { nextComandaJobId } from "./comanda-job-id";

interface Pending {
  lineIds: string[];
  queuedAt: number;
}

/**
 * The comanda after «Invia» (comanda printing PR 2, plan 2026-12-13 §6): only on this tab, only for the sends it queued itself while online, only
 * once the server applied them (the outbox outcome), within 20 s, with the page in view and the venue's switch on. A send replayed later by the
 * sync, or queued offline, prints nothing by itself («Ristampa» is there). A fire op is remembered with its own line ids; a «Via la n» call op with
 * the ids of the uscita it calls (the caller passes them).
 */
export function useComandaAutoPrint(enabled: boolean, outcomes: readonly OutcomeRecord[]) {
  const pending = useRef(new Map<string, Pending>());
  const latest = useRef(outcomes);
  const [job, setJob] = useState<ComandaJob | null>(null);

  /** Settles every remembered send whose outcome is in; prints the applied ones that qualify. */
  const settle = useCallback(
    (list: readonly OutcomeRecord[]) => {
      const ready: string[] = [];
      for (const outcome of list) {
        const entry = pending.current.get(outcome.opId);
        if (!entry) continue;
        pending.current.delete(outcome.opId);
        const print = shouldAutoPrint({
          enabled,
          status: outcome.status,
          queuedAt: entry.queuedAt,
          settledAt: outcome.settledAt,
          visible: document.visibilityState === "visible",
        });
        if (print) ready.push(...entry.lineIds);
      }
      if (ready.length > 0)
        setJob({ id: nextComandaJobId(), lineIds: [...new Set(ready)], mode: "auto" });
    },
    [enabled],
  );

  const remember = useCallback(
    (opIds: readonly string[], lineIds: readonly string[]) => {
      if (!enabled || typeof navigator === "undefined" || !navigator.onLine || lineIds.length === 0)
        return;
      const now = Date.now();
      for (const [id, entry] of pending.current) {
        if (now - entry.queuedAt > AUTO_PRINT_WINDOW_MS) pending.current.delete(id);
      }
      for (const opId of opIds) pending.current.set(opId, { lineIds: [...lineIds], queuedAt: now });
      // The outbox may have applied the send before the queue call returned here.
      settle(latest.current);
    },
    [enabled, settle],
  );

  useEffect(() => {
    latest.current = outcomes;
    // Turning a settled send into a print job is the effect's job here: the outcomes come from the outbox store.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    settle(outcomes);
  }, [outcomes, settle]);

  return { job, setJob, remember };
}
