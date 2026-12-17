"use client";

import { useEffect, useRef, useState } from "react";
import { InfoTip } from "@/components/info-tip";
import { Button, warningNoteClass } from "@/components/ui";
import { t } from "@/lib/i18n";
import {
  attemptPrint,
  currentPrintEnv,
  printModeKey,
  showFallbackUpFront,
  type PrintEnv,
  type PrintOutcome,
} from "@/lib/printing/print-mode";

/** The device's print mode, read after mount (the server render cannot know it). Null until then. */
export function usePrintEnv(): PrintEnv | null {
  const [env, setEnv] = useState<PrintEnv | null>(null);
  useEffect(() => {
    // Reading the browser is the effect's job here.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    setEnv(currentPrintEnv());
  }, []);
  return env;
}

/**
 * The «Stampa» button of a print page (plan 2026-12-13 §7, ADR-052). A web app cannot print silently: the tap opens the phone's print sheet
 * and the person taps «Stampa» there. Never fails silently: when no print sheet is seen, or in an iOS Home-Screen app (where print() has been
 * a no-op on some versions), the button stays and the page offers to open the same address in the browser or copy it.
 */
export function PrintControls({
  label,
  disabled = false,
  onOutcome,
  autoStart = false,
}: {
  label: string;
  disabled?: boolean;
  onOutcome?: (outcome: PrintOutcome) => void;
  /** Opens the print sheet once by itself as soon as the device is known (the comanda after a send); the button stays for a retry. */
  autoStart?: boolean;
}) {
  const env = usePrintEnv();
  const [busy, setBusy] = useState(false);
  const [outcome, setOutcome] = useState<PrintOutcome | null>(null);
  const [copied, setCopied] = useState(false);
  const started = useRef(false);

  async function print() {
    setBusy(true);
    setCopied(false);
    const result = await attemptPrint(window);
    setOutcome(result);
    setBusy(false);
    onOutcome?.(result);
  }

  useEffect(() => {
    if (!autoStart || disabled || env === null || started.current) return;
    started.current = true;
    // One automatic attempt, after the device is known; a refused or silent print leaves the button and the fallback.
    void print();
    // print() is stable enough for one call; re-running on its identity would print twice.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [autoStart, disabled, env]);

  async function copy() {
    try {
      await navigator.clipboard.writeText(window.location.href);
      setCopied(true);
    } catch {
      setCopied(false);
    }
  }

  const fallback =
    env !== null && (showFallbackUpFront(env) || (outcome !== null && outcome !== "opened"));
  return (
    <div className="flex flex-col gap-3" data-print="hide" data-testid="print-controls">
      <div className="flex flex-wrap items-center gap-3">
        <Button onClick={() => void print()} disabled={disabled || busy}>
          {label}
        </Button>
        <InfoTip>
          <span className="text-sm leading-snug">{t("print.help")}</span>
        </InfoTip>
      </div>
      {outcome === "not_seen" && (
        <p role="status" className={warningNoteClass}>
          {t("print.notSeen")}
        </p>
      )}
      {outcome === "failed" && (
        <p role="alert" className={warningNoteClass}>
          {t("print.failed")}
        </p>
      )}
      {fallback && env && (
        <div className="flex flex-col gap-2" data-testid="print-fallback">
          <p className="text-sm leading-snug text-ink-muted">
            {t(env.ios ? "print.fallback.iosHint" : "print.fallback.hint")}
          </p>
          <div className="flex flex-wrap gap-3">
            <Button
              variant="secondary"
              onClick={() => window.open(window.location.href, "_blank", "noopener")}
            >
              {t("print.fallback.open")}
            </Button>
            <Button variant="secondary" onClick={() => void copy()}>
              {t("print.fallback.copy")}
            </Button>
          </div>
          {copied && (
            <p role="status" className="text-sm text-ink-muted">
              {t("print.fallback.copied")}
            </p>
          )}
        </div>
      )}
      {env && (
        <p className="text-sm text-ink-muted" data-testid="print-mode">
          {t("print.mode.line", { mode: t(printModeKey(env)) })}
        </p>
      )}
    </div>
  );
}
