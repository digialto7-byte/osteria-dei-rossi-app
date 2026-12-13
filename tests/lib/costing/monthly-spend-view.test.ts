import { describe, expect, it } from "vitest";
import { adjacentMonth, monthlySpendView } from "@/lib/costing/monthly-spend-view";
import type { MonthlySpend } from "@/server/costing/monthly-spend";

const GROUPS = [
  "carne_pesce",
  "latticini",
  "ortofrutta",
  "dispensa",
  "dolci",
  "bevande",
  "vino_alcolici",
  "altro",
  "unassigned",
] as const;

function spend(
  overrides: Partial<MonthlySpend> = {},
  eur: Partial<Record<string, number>> = {},
): MonthlySpend {
  const groups = GROUPS.map((key) => ({ key, eur: eur[key] ?? 0 }));
  const purchases = groups.reduce((sum, g) => sum + g.eur, 0);
  return {
    month: "2026-11-01",
    currentMonth: "2026-12-01",
    totalEur: purchases + 1100,
    notCountedEur: 0,
    purchases: { eur: purchases, groups },
    fixed: {
      month: "2026-11-01",
      fromInvoicesEur: 100,
      typedEur: 1000,
      totalEur: 1100,
      centres: [
        { costCentreId: "cc000000-0000-4000-8000-0000000000c1", name: "Energia", netEur: 100 },
      ],
      typed: [
        { kind: "rent", eur: 1000 },
        { kind: "utilities", eur: 0 },
        { kind: "labour", eur: 0 },
      ],
    },
    ...overrides,
  };
}

describe("monthly spend view («Spesa del mese»)", () => {
  it("formats the totals in euro and lists only the non-zero groups, «Da assegnare» last", () => {
    const view = monthlySpendView(spend({}, { carne_pesce: 1234.5, unassigned: 86.4 }));
    expect(view.month).toBe("Novembre 2026");
    expect(view.total).toBe("2.420,90 €");
    expect(view.purchasesTotal).toBe("1.320,90 €");
    expect(view.fixedTotal).toBe("1.100,00 €");
    expect(view.purchases).toEqual([
      { key: "carne_pesce", label: "Carne e pesce", amount: "1.234,50 €" },
      { key: "unassigned", label: "Da assegnare", amount: "86,40 €" },
    ]);
  });

  it("shows the fixed costs exactly as the Costi fissi card does", () => {
    const view = monthlySpendView(spend());
    expect(view.fixed).toEqual([
      {
        key: "centre-cc000000-0000-4000-8000-0000000000c1",
        label: "Energia",
        source: "da fatture",
        amount: "100,00 €",
      },
      { key: "typed-rent", label: "Affitto", source: "inserito a mano", amount: "1.000,00 €" },
    ]);
  });

  it("names the non-counted centres' amount only when there is one", () => {
    expect(monthlySpendView(spend()).notCounted).toBeNull();
    expect(monthlySpendView(spend({ notCountedEur: 10 })).notCounted).toBe(
      "Non contati nei costi fissi: 10,00 €",
    );
  });

  it("an empty month has no rows", () => {
    const empty = spend({
      totalEur: 0,
      fixed: {
        ...spend().fixed,
        fromInvoicesEur: 0,
        typedEur: 0,
        totalEur: 0,
        centres: [],
        typed: [],
      },
    });
    const view = monthlySpendView(empty);
    expect(view.purchases).toEqual([]);
    expect(view.fixed).toEqual([]);
    expect(view.total).toBe("0,00 €");
  });

  it("knows whether the next month is in the future", () => {
    expect(monthlySpendView(spend()).hasNext).toBe(true);
    expect(monthlySpendView(spend({ month: "2026-12-01" })).hasNext).toBe(false);
  });
});

describe("adjacentMonth", () => {
  it("steps across years as YYYY-MM", () => {
    expect(adjacentMonth("2026-01-01", -1)).toBe("2025-12");
    expect(adjacentMonth("2026-12-01", 1)).toBe("2027-01");
    expect(adjacentMonth("2026-06-01", 1)).toBe("2026-07");
  });
});
