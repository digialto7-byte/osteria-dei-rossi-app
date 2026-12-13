import { describe, expect, it } from "vitest";
import { decantLabelHref, decantLines, type DecantLabel } from "@/lib/printing/label-view";

const LABEL: DecantLabel = {
  rawLotId: "a4000000-0000-4000-8000-000000000001",
  ingredientId: "a3000000-0000-4000-8000-000000000001",
  ingredientName: "Mozzarella (demo)",
  receivedOn: "2026-12-12",
  expiry: "2026-12-20",
  supplierLotCode: "MOZ-77",
  supplierName: "Caseificio (demo)",
};

describe("decantLines", () => {
  it("ingredient, received, supplier's use-by, supplier lot, supplier, dates as the venue writes them", () => {
    expect(decantLines(LABEL)).toEqual([
      "Mozzarella (demo)",
      "Ricevuto: 12/12/2026",
      "Scadenza fornitore: 20/12/2026",
      "Lotto fornitore: MOZ-77",
      "Fornitore: Caseificio (demo)",
    ]);
  });

  it("a missing expiry or lot code prints a dash, never an invented value", () => {
    const lines = decantLines({ ...LABEL, expiry: null, supplierLotCode: null });
    expect(lines[2]).toBe("Scadenza fornitore: —");
    expect(lines[3]).toBe("Lotto fornitore: —");
  });

  it("English labels in the second locale", () => {
    expect(decantLines(LABEL, "en")[1]).toMatch(/^Received: /);
  });

  it("no cost word or euro sign", () => {
    expect(decantLines(LABEL).join(" ")).not.toMatch(/€|cost|prezzo/i);
  });
});

describe("decantLabelHref", () => {
  it("is the lot's label page under its ingredient", () => {
    expect(decantLabelHref(LABEL.ingredientId, LABEL.rawLotId)).toBe(
      "/magazzino/a3000000-0000-4000-8000-000000000001/lotto/a4000000-0000-4000-8000-000000000001/etichetta",
    );
  });
});
