import { LABEL_WIDTH_MM, PRINT_SCALE_MAX_PCT, PRINT_SCALE_MIN_PCT } from "./settings";

// Pure page maths for the print sheets (plan 2026-12-13-label-and-comanda-printing §2, ADR-052). Every printed size is in millimetres
// times the venue's scale, so one setting corrects a phone that prints off scale. The page is exactly the label: `@page { size: 62mm
// <L>mm; margin: 0 }`, one label = one page, and the browser is never asked to fit anything.

/** CSS px per millimetre (CSS fixes 96 px per inch). */
export const PX_PER_MM = 96 / 25.4;

/**
 * A size in mm times the scale percentage, rounded UP to 0.1 mm. The `@page` box uses it while the printed page sizes itself exactly
 * (calc(var(--pmm) * n)), so the page is never shorter than the label: a label taller than its page would spill a blank second label off the
 * continuous roll. The extra is under 0.1 mm of white.
 */
export function scaledMm(mm: number, scalePct: number): number {
  // The epsilon keeps an exact product (62 × 95 = 5890) from being pushed up by floating-point noise.
  return Math.ceil((mm * scalePct) / 10 - 1e-9) / 10;
}

export interface PageSize {
  /** Unscaled page width in mm (the roll). */
  widthMm: number;
  /** Unscaled page length in mm. */
  lengthMm: number;
  scalePct: number;
}

/** The scaled page box: what `@page size` says and what the sheet's pages measure. */
export function pageBox({ widthMm, lengthMm, scalePct }: PageSize): {
  width: number;
  length: number;
} {
  return { width: scaledMm(widthMm, scalePct), length: scaledMm(lengthMm, scalePct) };
}

/**
 * The print stylesheet of one sheet. It comes after globals.css's A4 `@page`, so it wins (same specificity, later rule). In print only the
 * sheet is shown (it is a child of body, see PrintSheet) and every other child of body is display:none, so no blank page follows. On screen
 * the sheet is hidden: each page shows its own preview. Each page sizes itself in the same scaled mm (pageStyle), so page and @page agree.
 */
export function printCss(size: PageSize): string {
  const { width, length } = pageBox(size);
  return [
    "[data-print-sheet]{display:none}",
    "@media print{",
    `@page{size:${width}mm ${length}mm;margin:0}`,
    "html,body{margin:0!important;padding:0!important;background:#fff!important;min-height:0!important;height:auto!important}",
    "body>*:not([data-print-sheet]){display:none!important}",
    "[data-print-sheet]{display:block!important}",
    "[data-print-page]{overflow:hidden;break-after:page;page-break-after:always;box-shadow:none!important;outline:none!important}",
    "[data-print-page]:last-child{break-after:auto;page-break-after:auto}",
    "}",
  ].join("");
}

/** A length in mm times the scale, as CSS: every size on a sheet goes through it (the sheet sets --pmm to the scaled millimetre). */
export function pm(mm: number): string {
  return `calc(var(--pmm) * ${mm})`;
}

/** The value of --pmm for a scale percentage: "1mm" at 100 %. */
export function pmmValue(scalePct: number): string {
  return `${scalePct / 100}mm`;
}

/** The suggested scale after a test print: the ruler should measure 50 mm; measured larger → smaller scale. Clamped to the setting's range. */
export function suggestedScale(
  currentPct: number,
  measuredMm: number,
  expectedMm = 50,
): number | null {
  if (!Number.isFinite(measuredMm) || measuredMm <= 0) return null;
  const next = Math.round((currentPct * expectedMm) / measuredMm);
  return Math.min(PRINT_SCALE_MAX_PCT, Math.max(PRINT_SCALE_MIN_PCT, next));
}

/** The default label page: 62 mm wide and the venue's length. */
export function labelPage(lengthMm: number, scalePct: number): PageSize {
  return { widthMm: LABEL_WIDTH_MM, lengthMm, scalePct };
}

/** A measured content height (CSS px, at scale 100) as a page length in whole mm, rounded up, at least `minMm`. For the comanda (PR 2). */
export function lengthFromPx(heightPx: number, minMm: number): number {
  return Math.max(minMm, Math.ceil(heightPx / PX_PER_MM));
}

/** The URL a batch label's QR carries: only the id; the batch screen it opens reads /api/batches/:id, so RLS decides (another tenant → 404). */
export function batchQrUrl(origin: string, batchId: string): string {
  return `${origin.replace(/\/+$/, "")}/produzione/${encodeURIComponent(batchId)}`;
}

/** The font stack of everything printed: system fonts, which carry the Italian letters at every weight. */
export const PRINT_FONT = "system-ui, -apple-system, 'Segoe UI', Roboto, Arial, sans-serif";
