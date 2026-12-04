import { describe, expect, it } from "vitest";
import { fixedCostMonthView } from "@/lib/costing/fixed-cost-month-view";
import { lastMonths, type FixedCostMonth } from "@/server/costing/fixed-cost-months";

const NOVEMBER: FixedCostMonth = {
  month: "2026-11-01",
  fromInvoicesEur: 130,
  typedEur: 1050,
  totalEur: 1180,
  centres: [
    { costCentreId: "cc000000-0000-4000-8000-0000000000c1", name: "Energia", netEur: 100 },
    { costCentreId: "cc000000-0000-4000-8000-0000000000c2", name: "Pulizie", netEur: 30 },
  ],
  typed: [
    { kind: "rent", eur: 1000 },
    { kind: "utilities", eur: 50 },
    { kind: "labour", eur: 0 },
  ],
};

describe("fixed-cost month view (founder 2026-12-03: one row per cost centre)", () => {
  it("shows one row per centre «da fatture», then the typed rows «inserito a mano», then the total", () => {
    const view = fixedCostMonthView(NOVEMBER);
    expect(view?.month).toBe("Novembre 2026");
    expect(view?.rows).toEqual([
      {
        key: "centre-cc000000-0000-4000-8000-0000000000c1",
        label: "Energia",
        source: "da fatture",
        amount: "100,00 €",
      },
      {
        key: "centre-cc000000-0000-4000-8000-0000000000c2",
        label: "Pulizie",
        source: "da fatture",
        amount: "30,00 €",
      },
      { key: "typed-rent", label: "Affitto", source: "inserito a mano", amount: "1.000,00 €" },
      { key: "typed-utilities", label: "Utenze", source: "inserito a mano", amount: "50,00 €" },
    ]);
    expect(view?.total).toBe("1.180,00 €");
  });

  it("is null for an empty month or no month", () => {
    expect(
      fixedCostMonthView({
        ...NOVEMBER,
        fromInvoicesEur: 0,
        typedEur: 0,
        totalEur: 0,
        centres: [],
        typed: [
          { kind: "rent", eur: 0 },
          { kind: "utilities", eur: 0 },
          { kind: "labour", eur: 0 },
        ],
      }),
    ).toBeNull();
    expect(fixedCostMonthView(undefined)).toBeNull();
  });

  it("the last twelve months end at this month in Rome", () => {
    expect(lastMonths(new Date("2026-12-31T23:30:00Z"), "Europe/Rome")).toEqual({
      from: "2026-02-01",
      to: "2027-01-01",
    });
    expect(lastMonths(new Date("2026-03-10T10:00:00Z"), "Europe/Rome")).toEqual({
      from: "2025-04-01",
      to: "2026-03-01",
    });
  });
});
