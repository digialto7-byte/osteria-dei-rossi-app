import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { ExtractionNotes } from "@/app/(owner)/fatture/extraction-notes";
import type { InvoiceItem } from "@/server/invoices/invoices";

type Notes = Parameters<typeof ExtractionNotes>[0]["invoice"];
const base: Notes = {
  status: "review",
  gateFlags: [],
  extractionError: null,
  totalsDiff: null,
  duplicateOf: null,
  duplicateWarningOf: null,
} satisfies Pick<InvoiceItem, keyof Notes>;
const html = (over: Partial<Notes>) =>
  renderToStaticMarkup(createElement(ExtractionNotes, { invoice: { ...base, ...over } }));

describe("ExtractionNotes", () => {
  it("approved + low_confidence: no note", () => {
    expect(html({ status: "approved", gateFlags: ["low_confidence"] })).toBe("");
  });

  it("rejected + low_confidence: no note either", () => {
    expect(html({ status: "rejected", gateFlags: ["low_confidence"] })).toBe("");
  });

  it("review + low_confidence: the note is shown", () => {
    expect(html({ status: "review", gateFlags: ["low_confidence"] })).toContain(
      "Da verificare: lettura incerta",
    );
  });

  it("approved + total_mismatch: the note and the difference are still shown", () => {
    const out = html({ status: "approved", gateFlags: ["total_mismatch"], totalsDiff: -0.06 });
    expect(out).toContain("Il totale non corrisponde");
    expect(out).toContain("-0,06");
  });

  it("approved with both flags: only the mismatch remains", () => {
    const out = html({ status: "approved", gateFlags: ["low_confidence", "total_mismatch"] });
    expect(out).not.toContain("lettura incerta");
    expect(out).toContain("Il totale non corrisponde");
  });
});
