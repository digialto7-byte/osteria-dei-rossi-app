import { describe, expect, it } from "vitest";
import { visibleGateFlags } from "@/lib/invoices/gate-flags-view";

// The stored flags stay as history; the screens stop showing "lettura incerta" once the question is closed.
describe("visibleGateFlags", () => {
  const flags = ["total_mismatch", "low_confidence", "supplier_is_buyer", "credit_note"];

  it("hides low_confidence on an approved invoice and keeps every other flag", () => {
    expect(visibleGateFlags("approved", flags)).toEqual([
      "total_mismatch",
      "supplier_is_buyer",
      "credit_note",
    ]);
  });

  it("hides low_confidence on a rejected invoice too", () => {
    expect(visibleGateFlags("rejected", ["low_confidence"])).toEqual([]);
  });

  it.each(["received", "extracting", "extraction_failed", "review", "duplicate"] as const)(
    "changes nothing in %s",
    (status) => {
      expect(visibleGateFlags(status, flags)).toEqual(flags);
    },
  );

  it("does not mutate its input", () => {
    const input = ["low_confidence"];
    visibleGateFlags("approved", input);
    expect(input).toEqual(["low_confidence"]);
  });
});
