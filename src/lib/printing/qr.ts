import { encode } from "uqr";

/**
 * A QR code as one SVG path (plan 2026-12-13-label-and-comanda-printing §1, ADR-052): vector, so it stays sharp at the printer's 300 dpi
 * whatever the phone does to the page. Built in the browser by `uqr` (MIT, no dependencies); no external QR service, nothing secret in it.
 * Error correction M (15 %): a label on a kitchen box gets scratched and splashed. No quiet zone in the matrix: the sheet keeps a white
 * margin of at least two modules around it.
 */
export function qrPath(text: string): { size: number; d: string } {
  const { size, data } = encode(text, { ecc: "M", border: 0 });
  const parts: string[] = [];
  for (let y = 0; y < size; y++) {
    const row = data[y]!;
    let x = 0;
    while (x < size) {
      if (!row[x]) {
        x++;
        continue;
      }
      const start = x;
      while (x < size && row[x]) x++;
      // One run of dark modules on a row: a 1-module-high rectangle.
      parts.push(`M${start} ${y}h${x - start}v1h${start - x}z`);
    }
  }
  return { size, d: parts.join("") };
}
