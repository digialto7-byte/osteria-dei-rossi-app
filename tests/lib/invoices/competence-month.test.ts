import { describe, expect, it } from "vitest";
import { fromMonthInput, showCompetenceMonth, toMonthInput } from "@/lib/invoices/competence-month";

describe("competence month helpers", () => {
  it("is offered in review and after approval, only with a non-stock line", () => {
    expect(showCompetenceMonth("review", true)).toBe(true);
    expect(showCompetenceMonth("approved", true)).toBe(true);
    expect(showCompetenceMonth("approved", false)).toBe(false);
    expect(showCompetenceMonth("rejected", true)).toBe(false);
    expect(showCompetenceMonth("extraction_failed", true)).toBe(false);
  });

  it("maps the stored month to the month input and back", () => {
    expect(toMonthInput("2026-11-01")).toBe("2026-11");
    expect(toMonthInput(null)).toBe("");
    expect(fromMonthInput("2026-11")).toBe("2026-11-01");
    expect(fromMonthInput("")).toBeNull();
    expect(fromMonthInput("2026-13")).toBeNull();
  });
});
