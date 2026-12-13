"use client";

import { useEffect, useState, type CSSProperties, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { pm, pmmValue, printCss, type PageSize } from "@/lib/printing/sheet";

/**
 * What the printer gets (plan 2026-12-13 §2, ADR-052): a child of <body>, so its print stylesheet can hide every other child of body and no
 * blank page follows. Its own <style> comes after globals.css, so its `@page` (62 mm × length, no margin) replaces the A4 one. Hidden on screen;
 * the page shows a preview of the same content. Black on white, sizes in scaled mm only.
 */
export function PrintSheet({ size, children }: { size: PageSize; children: ReactNode }) {
  const [host, setHost] = useState<HTMLElement | null>(null);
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
        fontFamily: "system-ui, -apple-system, 'Segoe UI', Roboto, Arial, sans-serif",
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
export function PrintPreview({ children, label }: { children: ReactNode; label: string }) {
  return (
    <div
      role="img"
      aria-label={label}
      data-testid="print-preview"
      className="max-w-full self-start overflow-x-auto rounded-sm border border-rule-strong"
      style={{ ["--pmm" as string]: "1mm" } as CSSProperties}
    >
      {children}
    </div>
  );
}
