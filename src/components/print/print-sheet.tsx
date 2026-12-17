"use client";

import { useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { warningNoteClass } from "@/components/ui";
import { createPortal } from "react-dom";
import { PRINT_FONT, pm, pmmValue, printCss, type PageSize } from "@/lib/printing/sheet";

/**
 * What the printer gets (plan 2026-12-13 §2, ADR-052): a child of <body>, so its print stylesheet can hide every other child of body and no
 * blank page follows. Its own <style> comes after globals.css, so its `@page` (62 mm × length, no margin) replaces the A4 one. Hidden on screen;
 * the page shows a preview of the same content. Black on white, sizes in scaled mm only.
 */
export function PrintSheet({
  size,
  children,
  onReady,
}: {
  size: PageSize;
  children?: ReactNode;
  /** Called once the sheet is in the document, so a print started after it finds the sheet. */
  onReady?: () => void;
}) {
  const [host, setHost] = useState<HTMLElement | null>(null);
  useEffect(() => {
    if (host) onReady?.();
    // Only the mount matters; a new onReady identity must not call it again.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [host]);
  useEffect(() => {
    // The portal needs the document; it exists only after the first render in the browser.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    setHost(document.body);
  }, []);
  if (!host) return null;
  return createPortal(
    <div
      data-print-sheet=""
      data-testid="print-sheet"
      style={{ ["--pmm" as string]: pmmValue(size.scalePct) } as CSSProperties}
    >
      <style>{printCss(size)}</style>
      {children}
    </div>,
    host,
  );
}

/** One printed page: exactly the label (scaled), white, black ink, clipped. */
export function PrintPage({
  widthMm,
  lengthMm,
  children,
}: {
  widthMm: number;
  lengthMm: number;
  children?: ReactNode;
}) {
  return (
    <div
      data-print-page=""
      style={{
        width: pm(widthMm),
        height: pm(lengthMm),
        overflow: "hidden",
        background: "#fff",
        color: "#000",
        boxSizing: "border-box",
        fontFamily: PRINT_FONT,
      }}
    >
      {children}
    </div>
  );
}

/**
 * The on-screen preview of a page at real size (scale 100): a white box with a thin rule, so the person sees what will come out of the printer.
 * It scrolls sideways rather than shrink on a narrow phone.
 */
export function PrintPreview({
  children,
  label,
  overflowWarning,
}: {
  children?: ReactNode;
  label: string;
  /** Said when the content is taller than its page (it would be cut on the label). */
  overflowWarning?: string;
}) {
  const ref = useRef<HTMLDivElement>(null);
  const [overflows, setOverflows] = useState(false);
  useEffect(() => {
    // Measuring the rendered page is the effect's job here: the content's height depends on the fonts and the text.
    const page = ref.current?.querySelector<HTMLElement>("[data-print-page]");
    const inner = page?.firstElementChild as HTMLElement | null | undefined;
    if (!page || !inner) return;
    const content = Array.from(inner.querySelectorAll<HTMLElement>("p"));
    const bottom = page.getBoundingClientRect().bottom;
    setOverflows(content.some((line) => line.getBoundingClientRect().bottom > bottom + 0.5));
  }, [children]);
  return (
    <>
      <div
        ref={ref}
        role="img"
        aria-label={label}
        data-testid="print-preview"
        className="max-w-full self-start overflow-x-auto rounded-sm border border-rule-strong"
        style={{ ["--pmm" as string]: "1mm" } as CSSProperties}
      >
        {children}
      </div>
      {overflows && overflowWarning && (
        <p role="status" className={warningNoteClass} data-testid="print-overflow">
          {overflowWarning}
        </p>
      )}
    </>
  );
}
