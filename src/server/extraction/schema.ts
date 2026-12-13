import { z } from "zod";
import { decimals4 } from "@/lib/numbers/decimals";
import { MAX_DESCRIPTION_CHARS, MAX_EXTRACTED_LINES } from "@/server/extraction/constants";

// What the model must return. Absent values are null, never omitted. No enums (their casing
// drifts). Zod enforces every limit after the call; the wire form drops the ones the API rejects.

// Signed: a credit note may print its amounts with a minus sign. Negative values are allowed only on
// a document the model marks as a credit note (the root check below); runChecks stores magnitudes.
const signed = (max: number) =>
  z.number().min(-max).max(max).refine(decimals4, "at most 4 decimals");
// Quantity and unit price may carry more decimals (a utility bill prints EUR/kWh with 6); runChecks
// rounds them to the 4 decimals of the numeric(12,4) columns.
const signedFine = (max: number) => z.number().min(-max).max(max);
const text = (max: number) => z.string().min(1).max(max);
// A nullable text may also come back empty; runChecks turns "" into null (cleanOrNull).
const optText = (max: number) => z.string().max(max).nullable();
const confidence = z.number().min(0).max(1);
// A billing period date: ISO, or "" when the document prints none. Not nullable: the API caps
// union-typed parameters at 16 and the schema already uses 15. runChecks turns "" into null.
const periodDate = z
  .string()
  .refine((value) => value === "" || z.iso.date().safeParse(value).success, "iso date or empty")
  .default("");

const lineConfidence = z.strictObject({
  description: confidence,
  supplier_code: confidence,
  qty: confidence,
  unit: confidence,
  unit_price: confidence,
  line_amount: confidence,
  vat_rate: confidence,
  lot_code: confidence,
  expiry: confidence,
});

const headerConfidence = z.strictObject({
  supplier_name: confidence,
  supplier_vat: confidence,
  invoice_number: confidence,
  invoice_date: confidence,
  due_date: confidence,
  payment_terms: confidence,
  net_total: confidence,
  vat_total: confidence,
  gross_total: confidence,
});

const line = z.strictObject({
  description: text(MAX_DESCRIPTION_CHARS),
  supplier_code: optText(64),
  // 1 when the document prints no quantity (a utility bill, a service), as the e-invoice mapper
  // stores an absent Quantita (prompt). Not nullable: the API caps union-typed parameters at 16.
  qty: signedFine(1e6),
  unit: optText(20),
  unit_price: signedFine(1e6).nullable(),
  line_amount: signed(1e6),
  vat_rate: z.number().min(0).max(100).refine(decimals4).nullable(),
  lot_code: optText(64),
  expiry: z.iso.date().nullable(),
  confidence: lineConfidence,
});

/** The issue message of a negative amount on a document not marked as a credit note. */
export const NEGATIVE_NOT_CREDIT_NOTE = "negative_not_credit_note";

export const InvoiceExtraction = z
  .strictObject({
    supplier_name: optText(200),
    supplier_vat: optText(64),
    invoice_number: optText(64),
    invoice_date: z.iso.date().nullable(),
    due_date: z.iso.date().nullable(),
    payment_terms: optText(200),
    net_total: signed(1e7).nullable(),
    vat_total: signed(1e7).nullable(),
    gross_total: signed(1e7).nullable(),
    // True for a nota di credito (TD04). Required on the wire (not nullable: the union cap); a reply
    // without it reads as false, which allows no negative amount.
    is_credit_note: z.boolean().default(false),
    // True for a utility or service bill (electricity, gas, water, telephone). Same rules as above.
    is_utility_bill: z.boolean().default(false),
    // The billing or consumption period of a utility bill, when printed (else ""). The month of its
    // end is suggested as the invoice's competence month (fixed costs of that month).
    period_start: periodDate,
    period_end: periodDate,
    lines: z.array(line).max(MAX_EXTRACTED_LINES),
    confidence: headerConfidence,
  })
  .superRefine(
    // Runs once the shape is valid; classifyResponse re-checks a too-long reply on its first lines.
    (data, ctx) => {
      if (data.is_credit_note === true) return;
      const negative = (value: unknown) => typeof value === "number" && value < 0;
      const issue = (path: (string | number)[]) =>
        ctx.addIssue({ code: "custom", message: NEGATIVE_NOT_CREDIT_NOTE, path });
      for (const key of ["net_total", "vat_total", "gross_total"] as const) {
        if (negative(data[key])) issue([key]);
      }
      if (!Array.isArray(data.lines)) return;
      data.lines.forEach((entry, index) => {
        if (entry === null || typeof entry !== "object") return;
        for (const key of ["qty", "unit_price", "line_amount"] as const) {
          if (negative(entry[key])) issue(["lines", index, key]);
        }
      });
    },
  );

export type InvoiceExtraction = z.infer<typeof InvoiceExtraction>;
export type ExtractedLine = InvoiceExtraction["lines"][number];

// The only keywords sent to the structured-output API. An allowlist, not a blocklist: the API
// answers 400 to anything it does not support (numeric and length limits, array limits, and
// complex regex patterns such as the one z.iso.date() adds next to `format: "date"`). Every
// dropped limit is still enforced by Zod on the parsed reply (see outcome.ts, classifyResponse).
// $ref and $defs are not used by this schema, so they are not listed.
export const WIRE_ALLOWED_KEYS: ReadonlySet<string> = new Set([
  "type",
  "properties",
  "required",
  "additionalProperties",
  "items",
  "anyOf",
  "format",
  "description",
  "enum",
  "const",
]);

/** Keeps allowlisted keywords of a schema node; the keys of a `properties` map are field names. */
function strip(node: unknown): unknown {
  if (Array.isArray(node)) return node.map(strip);
  if (node === null || typeof node !== "object") return node;
  const out: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(node as Record<string, unknown>)) {
    if (!WIRE_ALLOWED_KEYS.has(key)) continue;
    if (key === "properties" && value !== null && typeof value === "object") {
      out[key] = Object.fromEntries(
        Object.entries(value as Record<string, unknown>).map(([name, child]) => [
          name,
          strip(child),
        ]),
      );
    } else {
      out[key] = strip(value);
    }
  }
  if (out.type === "object") out.additionalProperties = false;
  return out;
}

/** The JSON schema sent as `output_config.format.schema`. */
export function toWireSchema(): Record<string, unknown> {
  return strip(z.toJSONSchema(InvoiceExtraction)) as Record<string, unknown>;
}
