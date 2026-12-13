import { describe, expect, it } from "vitest";
import { splitExtractionError } from "@/lib/invoices/extraction-error";

describe("splitExtractionError", () => {
  it("returns a plain code with no detail", () => {
    expect(splitExtractionError("provider_timeout")).toEqual({
      code: "provider_timeout",
      detail: null,
    });
  });

  it("splits schema_invalid and the rule that failed", () => {
    expect(
      splitExtractionError("schema_invalid:lines.0.line_amount=negative_not_credit_note"),
    ).toEqual({
      code: "schema_invalid",
      detail: "lines.0.line_amount=negative_not_credit_note",
    });
  });

  it("treats an empty detail or a leading colon as no detail", () => {
    expect(splitExtractionError("schema_invalid:")).toEqual({
      code: "schema_invalid",
      detail: null,
    });
    expect(splitExtractionError(":x")).toEqual({ code: ":x", detail: null });
  });
});
