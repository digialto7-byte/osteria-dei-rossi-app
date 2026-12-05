"use client";

import { useEffect, useId, useRef, useState, type ReactNode } from "react";
import { t } from "@/lib/i18n";

/**
 * Helping text behind a small round «i» (founder 2026-12-05: "hide all helping text behind (i)").
 * Closed by default; a tap or click toggles the text, Esc closes it. No hover-only behaviour, so
 * it works on phones. The button is a 44 px target (the `tap` token) around a smaller visible disc.
 */
export function InfoTip({ children, label }: { children?: ReactNode; label?: string }) {
  const [open, setOpen] = useState(false);
  const panelId = useId();
  const buttonRef = useRef<HTMLButtonElement>(null);

  useEffect(() => {
    if (!open) return;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        setOpen(false);
        buttonRef.current?.focus();
      }
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [open]);

  return (
    <span className="flex flex-col items-start" data-info-tip="">
      <button
        ref={buttonRef}
        type="button"
        aria-label={label ?? t("common.info")}
        aria-expanded={open}
        aria-controls={panelId}
        onClick={() => setOpen((value) => !value)}
        className="inline-flex min-h-tap min-w-tap items-center justify-center rounded-full outline-focus focus-visible:outline-3 focus-visible:outline-offset-2"
      >
        <span
          aria-hidden="true"
          className="inline-flex size-6 items-center justify-center rounded-full border border-rule-strong bg-surface text-sm font-bold italic text-ink-muted"
        >
          i
        </span>
      </button>
      <span id={panelId} hidden={!open} className="text-ink-muted">
        {children}
      </span>
    </span>
  );
}
