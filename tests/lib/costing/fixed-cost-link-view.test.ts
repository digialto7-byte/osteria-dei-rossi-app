import { describe, expect, it } from "vitest";
import {
  categoryOptions,
  fixedCostSplitView,
  invoiceFixedCostView,
  toCategory,
} from "@/lib/costing/fixed-cost-link-view";
import { lastMonths } from "@/server/costing/invoice-fixed-costs";

const BASE = {
  invoiceId: "e1000000-0000-4000-8000-0000000000e1",
  category: null,
  month: "2026-11-01",
  netEur: 100,
  linkedAt: null,
  blockedBy: null,
} as const;

describe("fixed-cost link view", () => {
  it("offers «Nessuno» and the six categories", () => {
    expect(categoryOptions().map((option) => option.label)).toEqual([
      "Nessuno",
      "Affitto",
      "Utenze",
      "Personale",
      "Manutenzione",
      "Consulenze",
      "Altro",
    ]);
    expect(categoryOptions("rent").map((option) => option.value)).toEqual(["", "rent"]);
    expect(toCategory("")).toBeNull();
    expect(toCategory("rent")).toBe("rent");
  });

  it("hides the card before approval, explains a mixed invoice, else shows the picker", () => {
    expect(invoiceFixedCostView({ ...BASE, blockedBy: "invoice_not_approved" })).toEqual({
      kind: "hidden",
    });
    expect(invoiceFixedCostView({ ...BASE, blockedBy: "invoice_has_stock_lines" }).kind).toBe(
      "blocked",
    );
    expect(invoiceFixedCostView({ ...BASE, category: "utilities" })).toMatchObject({
      kind: "picker",
      value: "utilities",
      month: "Novembre 2026",
    });
  });

  it("splits a month «da fatture» and «inserito a mano», leaving empty categories out", () => {
    const view = fixedCostSplitView({
      month: "2026-11-01",
      fromInvoicesEur: 100,
      typedEur: 1050,
      totalEur: 1150,
      categories: [
        { category: "rent", fromInvoicesEur: 0, typedEur: 1000, totalEur: 1000 },
        { category: "utilities", fromInvoicesEur: 100, typedEur: 50, totalEur: 150 },
        { category: "other", fromInvoicesEur: 0, typedEur: 0, totalEur: 0 },
      ],
    });
    expect(view?.rows.map((row) => row.label)).toEqual(["Affitto", "Utenze"]);
    expect(view?.rows[1]).toMatchObject({
      fromInvoices: "100,00\u00a0€",
      typed: "50,00\u00a0€",
      total: "150,00\u00a0€",
    });
    expect(fixedCostSplitView(undefined)).toBeNull();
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
