import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { LotRow } from "@/app/(owner)/magazzino/[ingredientId]/lot-row";
import {
  BatchLabelContent,
  DecantLabelContent,
  qrSideMm,
  TestPrintContent,
} from "@/components/print/label-contents";
import { PrintControls } from "@/components/print/print-controls";
import { PrintPage } from "@/components/print/print-sheet";
import { LOT } from "./stock-fixtures";

// Label printing PR 1 (plan 2026-12-13 §3–§4): what goes on the 62 mm page. Sizes are scaled mm only; no euro value anywhere.
const LINES = [
  "Ragù (demo)",
  "Prodotto: 13/12/2026 10:00",
  "Da consumare entro: 16/12/2026 10:00",
  "Porzioni: 12",
  "Lotto: 261213-RAG-1",
  "Operatore: CD",
];
const QR = "https://app.example.test/produzione/1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed";

describe("BatchLabelContent", () => {
  const html = renderToStaticMarkup(
    createElement(
      PrintPage,
      { widthMm: 62, lengthMm: 40 },
      createElement(BatchLabelContent, { lines: LINES, qrText: QR, qrLabel: "QR", lengthMm: 40 }),
    ),
  );

  it("prints every line of the label, recipe and use-by in bold", () => {
    for (const line of LINES) expect(html).toContain(line);
    expect(html).toMatch(/font-weight:700[^>]*>Ragù \(demo\)</);
    expect(html).toMatch(/font-weight:700[^>]*>Da consumare entro/);
  });

  it("the QR carries the batch URL, as a crisp vector", () => {
    expect(html).toContain(`data-qr-text="${QR}"`);
    expect(html).toContain('shape-rendering="crispEdges"');
    expect(html).toContain('<path d="M');
  });

  it("the page is 62 × length in scaled mm, black on white", () => {
    expect(html).toContain("width:calc(var(--pmm) * 62)");
    expect(html).toContain("height:calc(var(--pmm) * 40)");
    expect(html).toContain("background:#fff");
  });

  it("no euro value", () => {
    expect(html).not.toMatch(/€|costo|prezzo/i);
  });
});

describe("BatchLabelContent order", () => {
  it("prints the use-by and the lot (traceability) right after the recipe, the produced time last", () => {
    const html = renderToStaticMarkup(
      createElement(BatchLabelContent, {
        lines: [...LINES, "Diviso da: X-1"],
        qrText: QR,
        qrLabel: "QR",
        lengthMm: 40,
      }),
    );
    const at = (text: string) => html.indexOf(text);
    expect(at("Da consumare")).toBeLessThan(at("Lotto:"));
    expect(at("Lotto:")).toBeLessThan(at("Porzioni:"));
    expect(at("Operatore:")).toBeLessThan(at("Prodotto:"));
    expect(at("Prodotto:")).toBeLessThan(at("Diviso da: X-1"));
    expect(html).toMatch(/font-weight:700[^>]*>Lotto: /);
  });
});

describe("qrSideMm", () => {
  it("at most 22 mm, never taller than the label minus its padding", () => {
    expect(qrSideMm(40)).toBe(20);
    expect(qrSideMm(25)).toBe(20);
    expect(qrSideMm(24)).toBe(19);
  });
});

describe("DecantLabelContent", () => {
  it("prints the lines, the ingredient in bold, and no QR", () => {
    const html = renderToStaticMarkup(
      createElement(DecantLabelContent, {
        lines: ["Mozzarella (demo)", "Ricevuto: 12/12/2026", "Fornitore: Caseificio (demo)"],
      }),
    );
    expect(html).toMatch(/font-weight:700[^>]*>Mozzarella \(demo\)</);
    expect(html).toContain("Ricevuto: 12/12/2026");
    expect(html).not.toContain("<svg");
  });
});

describe("TestPrintContent", () => {
  const html = renderToStaticMarkup(
    createElement(TestPrintContent, {
      caption: "Prova",
      rulerLabel: "50 mm",
      boxLabel: "40 × 20 mm",
      qrText: QR,
      qrLabel: "QR",
    }),
  );

  it("has a 50 mm ruler and a 40 × 20 mm box in scaled mm", () => {
    expect(html).toContain(
      'width:calc(var(--pmm) * 50);height:calc(var(--pmm) * 5)" data-testid="test-ruler"',
    );
    expect(html).toMatch(
      /data-testid="test-box" style="[^"]*width:calc\(var\(--pmm\) \* 40\);height:calc\(var\(--pmm\) \* 20\)/,
    );
    expect(html).toContain("40 × 20 mm");
  });

  it("has six ruler ticks (every 10 mm)", () => {
    expect(html.match(/height:calc\(var\(--pmm\) \* 4.4\)/g)).toHaveLength(6);
  });
});

describe("PrintControls", () => {
  it("renders the print button before the device mode is known (server render), and hides itself from print", () => {
    const html = renderToStaticMarkup(createElement(PrintControls, { label: "Stampa etichetta" }));
    expect(html).toContain("Stampa etichetta");
    expect(html).toContain('data-print="hide"');
    expect(html).not.toContain("print-fallback");
  });
});

describe("LotRow: the decant label link", () => {
  const render = (props: Record<string, unknown>) =>
    renderToStaticMarkup(
      createElement("ul", null, createElement(LotRow, { lot: LOT, unit: "kg", ...props })),
    );

  it("a real lot with a label page shows «Etichetta»", () => {
    const html = render({ labelHref: "/magazzino/i/lotto/l/etichetta" });
    expect(html).toContain('href="/magazzino/i/lotto/l/etichetta"');
    expect(html).toContain("Etichetta");
  });

  it("the «Senza lotto» bucket never shows it", () => {
    const html = renderToStaticMarkup(
      createElement(
        "ul",
        null,
        createElement(LotRow, { lot: { ...LOT, rawLotId: null }, unit: "kg", labelHref: "/x" }),
      ),
    );
    expect(html).not.toContain('href="/x"');
  });

  it("without a label page nothing changes", () => {
    expect(render({})).not.toContain("Etichetta");
  });
});
