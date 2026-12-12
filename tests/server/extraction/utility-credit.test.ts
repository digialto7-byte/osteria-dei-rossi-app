// Utility bills and credit notes (live 2026-12-12: 5 of 38 PDFs ended schema_invalid). Synthetic
// data only: invented suppliers and amounts.
import { describe, expect, it } from "vitest";
import { runChecks, suggestedCompetenceMonth } from "@/server/extraction/checks";
import { classifyResponse, schemaDetail } from "@/server/extraction/outcome";
import { SYSTEM_PROMPT } from "@/server/extraction/prompt";
import { InvoiceExtraction, toWireSchema } from "@/server/extraction/schema";
import { confidenceOf, validExtraction, type LineData } from "../../helpers/extraction-data";

const LINE_FIELDS = [
  "description",
  "supplier_code",
  "qty",
  "unit",
  "unit_price",
  "line_amount",
  "vat_rate",
  "lot_code",
  "expiry",
];
const serviceLine = (patch: Partial<Record<keyof LineData, unknown>>) => ({
  description: "Servizio",
  supplier_code: null,
  qty: 1,
  unit: null,
  unit_price: null,
  line_amount: 0,
  vat_rate: 22,
  lot_code: null,
  expiry: null,
  confidence: confidenceOf<LineData["confidence"]>(LINE_FIELDS),
  ...patch,
});

/** An electricity bill read as its VAT summary: 100.00 at 10 %, canone TV 9.00 outside VAT. */
const utilityBill = () => ({
  ...validExtraction(),
  supplier_name: "Energia Demo Spa",
  invoice_number: "B 2026/0001",
  net_total: 109,
  vat_total: 10,
  gross_total: 119,
  is_credit_note: false,
  lines: [
    serviceLine({ description: "Fornitura energia elettrica", line_amount: 100, vat_rate: 10 }),
    serviceLine({ description: "Canone TV", line_amount: 9, vat_rate: 0 }),
  ],
});

/** A credit note printed with minus signs: -2 x 5.00 = -10.00, VAT -1.00, total -11.00. */
const creditNote = () => {
  const data = validExtraction();
  return {
    ...data,
    invoice_number: "NC 3/2026",
    net_total: -10,
    vat_total: -1,
    gross_total: -11,
    is_credit_note: true,
    lines: [{ ...data.lines[0], qty: -2, unit_price: -5, line_amount: -10 }],
  };
};

const reply = (data: unknown) => ({
  stop_reason: "end_turn" as const,
  content: [{ type: "text" as const, text: JSON.stringify(data), citations: null }],
});

describe("utility bill", () => {
  it("is valid with service lines that have no unit or price", () => {
    expect(InvoiceExtraction.safeParse(utilityBill()).success).toBe(true);
  });

  it("is read with no gate flag (totals add up)", () => {
    const checked = runChecks(InvoiceExtraction.parse(utilityBill()));
    expect(checked.data.lines.map((line) => line.qty)).toEqual([1, 1]);
    expect(checked.data.lines.map((line) => line.unit_price)).toEqual([null, null]);
    expect(checked.gateFlags).toEqual([]);
    expect(checked.lineChecks).toEqual([[], []]);
  });

  it("accepts a 6-decimal unit price (EUR/kWh) and stores it at 4 decimals", () => {
    const data = utilityBill();
    data.lines[0] = serviceLine({
      qty: 1000,
      unit: "kWh",
      unit_price: 0.123456,
      line_amount: 123.46,
      vat_rate: 10,
    });
    const parsed = InvoiceExtraction.safeParse(data);
    expect(parsed.success).toBe(true);
    const checked = runChecks(parsed.data!);
    expect(checked.data.lines[0]?.unit_price).toBe(0.1235);
  });

  it("still refuses a negative amount when the document is not a credit note", () => {
    const data = utilityBill();
    data.lines[1] = serviceLine({ description: "Bonus", line_amount: -9 });
    const outcome = classifyResponse(reply(data));
    expect(outcome).toMatchObject({
      ok: false,
      code: "schema_invalid",
      detail: "lines.1.line_amount=negative_not_credit_note",
    });
  });

  it("is extracted end to end from the model reply", () => {
    expect(classifyResponse(reply(utilityBill()))).toMatchObject({ ok: true });
  });
});

describe("rounding after the amount check", () => {
  it("checks qty x a 6-decimal price before rounding it", () => {
    const data = utilityBill();
    data.lines[0] = serviceLine({
      qty: 2000,
      unit_price: 0.123456,
      line_amount: 246.912,
      vat_rate: 10,
    });
    const checked = runChecks(InvoiceExtraction.parse(data));
    expect(checked.lineChecks[0]).toEqual([]);
    expect(checked.data.lines[0]?.unit_price).toBe(0.1235);
  });
});

describe("a too-long reply", () => {
  it("still names a fault inside its first lines", () => {
    const data = validExtraction();
    const bad = { ...data.lines[0], line_amount: -1 };
    const lines = [bad, ...Array.from({ length: 200 }, () => data.lines[0])];
    expect(classifyResponse(reply({ ...data, lines }))).toMatchObject({
      code: "schema_invalid",
      detail: "lines.0.line_amount=negative_not_credit_note",
    });
  });
});

describe("credit note", () => {
  it("accepts negative amounts when is_credit_note is true", () => {
    expect(InvoiceExtraction.safeParse(creditNote()).success).toBe(true);
  });

  it("stores magnitudes, flags credit_note and passes the totals gate", () => {
    const checked = runChecks(InvoiceExtraction.parse(creditNote()));
    expect(checked.data).toMatchObject({ net_total: 10, vat_total: 1, gross_total: 11 });
    expect(checked.data.lines[0]).toMatchObject({ qty: 2, unit_price: 5, line_amount: 10 });
    expect(checked.gateFlags).toEqual(["credit_note"]);
    expect(checked.totalsDiff).toBe(0);
    expect(checked.lineChecks).toEqual([[]]);
  });

  it("flags credit_note when the amounts are printed without a sign", () => {
    const checked = runChecks(
      InvoiceExtraction.parse({ ...validExtraction(), is_credit_note: true }),
    );
    expect(checked.gateFlags).toEqual(["credit_note"]);
    expect(checked.data.gross_total).toBe(33);
  });

  it("refuses negative totals when is_credit_note is false", () => {
    for (const flag of [false]) {
      const outcome = classifyResponse(reply({ ...creditNote(), is_credit_note: flag }));
      expect(outcome).toMatchObject({ ok: false, code: "schema_invalid" });
      expect((outcome as { detail: string }).detail).toBe(
        "net_total=negative_not_credit_note,vat_total=negative_not_credit_note,gross_total=negative_not_credit_note",
      );
    }
  });
});

describe("is_credit_note on the wire", () => {
  it("is required in the schema sent to the model", () => {
    const wire = toWireSchema() as { required: string[]; properties: Record<string, unknown> };
    expect(wire.required).toContain("is_credit_note");
    expect(wire.properties.is_credit_note).toBeDefined();
  });

  it("reads as false (not declared) when a reply leaves it out", () => {
    const parsed = InvoiceExtraction.parse(validExtraction());
    expect(parsed.is_credit_note).toBe(false);
  });

  it("turns empty optional texts into null instead of failing", () => {
    const data = utilityBill();
    data.lines[0] = serviceLine({ line_amount: 100, vat_rate: 10, unit: "", supplier_code: "" });
    const checked = runChecks(InvoiceExtraction.parse({ ...data, payment_terms: "" }));
    expect(checked.data.payment_terms).toBeNull();
    expect(checked.data.lines[0]).toMatchObject({ unit: null, supplier_code: null });
  });
});

describe("schema_invalid detail", () => {
  it("names paths and codes only, never a value", () => {
    const data = { ...validExtraction(), supplier_name: "SEGRETO", invoice_date: "SEGRETO" };
    const outcome = classifyResponse(reply(data));
    expect(outcome).toMatchObject({ ok: false, code: "schema_invalid" });
    const detail = (outcome as { detail: string }).detail;
    expect(detail).toBe("invoice_date=invalid_format");
    expect(detail).not.toMatch(/segreto/i);
  });

  it("names an unknown top-level key by its parent path only", () => {
    const outcome = classifyResponse(reply({ ...validExtraction(), SEGRETO: true }));
    expect(outcome).toMatchObject({ detail: "root=unrecognized_keys" });
  });

  it("says json for an unparsable reply and no_text without a text block", () => {
    const broken = {
      stop_reason: "end_turn" as const,
      content: [{ type: "text" as const, text: "{", citations: null }],
    };
    expect(classifyResponse(broken)).toMatchObject({ code: "schema_invalid", detail: "json" });
    expect(classifyResponse({ stop_reason: "end_turn", content: [] })).toMatchObject({
      code: "schema_invalid",
      detail: "no_text",
    });
  });

  it("keeps at most three issues, only [a-z0-9_.=,] and 200 characters", () => {
    const issues = Array.from({ length: 5 }, (_, i) => ({
      code: "custom",
      path: ["lines", i, "Line Amount €"],
      message: "x".repeat(100),
    }));
    const detail = schemaDetail(issues);
    expect(detail.split(",")).toHaveLength(3);
    expect(detail).toMatch(/^[a-z0-9_.=,]{1,200}$/);
  });
});

describe("prompt", () => {
  it("tells the model how to read credit notes and utility bills", () => {
    expect(SYSTEM_PROMPT).toMatch(/is_credit_note true/);
    expect(SYSTEM_PROMPT).toMatch(/riepilogo IVA/);
    expect(SYSTEM_PROMPT).toMatch(/never an amount that adds previous balances/);
    expect(SYSTEM_PROMPT).toMatch(/without a printed quantity gets qty 1/);
  });
});

describe("billing period and competence month", () => {
  const bill = (patch: Record<string, unknown>) =>
    InvoiceExtraction.parse({ ...utilityBill(), is_utility_bill: true, ...patch });

  it("suggests the month the printed period ends in", () => {
    const data = bill({ period_start: "2026-10-15", period_end: "2026-11-14" });
    expect(suggestedCompetenceMonth(data)).toBe("2026-11-01");
  });

  it("suggests nothing without a printed end, for other documents, or for a reversed period", () => {
    expect(
      suggestedCompetenceMonth(bill({ period_start: "2026-10-01", period_end: "" })),
    ).toBeNull();
    expect(
      suggestedCompetenceMonth(bill({ is_utility_bill: false, period_end: "2026-11-30" })),
    ).toBeNull();
    expect(
      suggestedCompetenceMonth(bill({ period_start: "2026-12-01", period_end: "2026-11-30" })),
    ).toBeNull();
  });

  it("defaults the new fields when a reply leaves them out, and refuses a non-date period", () => {
    const parsed = InvoiceExtraction.parse(validExtraction());
    expect(parsed).toMatchObject({ is_utility_bill: false, period_start: "", period_end: "" });
    const outcome = classifyResponse(reply({ ...utilityBill(), period_end: "novembre" }));
    expect(outcome).toMatchObject({
      code: "schema_invalid",
      detail: "period_end=iso_date_or_empty",
    });
  });

  it("requires the new fields on the wire", () => {
    const wire = toWireSchema() as { required: string[] };
    expect(wire.required).toEqual(
      expect.arrayContaining(["is_utility_bill", "period_start", "period_end"]),
    );
  });

  it("tells the model never to derive a period from the invoice date", () => {
    expect(SYSTEM_PROMPT).toMatch(/Never derive a period from the invoice date/);
  });
});
