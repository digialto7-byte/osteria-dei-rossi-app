// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { MonthlySpend } from "@/server/costing/monthly-spend";

const KEYS = [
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
const doc = (month: string, beef: number, notCounted = 0): MonthlySpend => ({
  month,
  currentMonth: "2026-12-01",
  totalEur: beef + 1000,
  notCountedEur: notCounted,
  purchases: {
    eur: beef,
    groups: KEYS.map((key) => ({ key, eur: key === "carne_pesce" ? beef : 0 })),
  },
  fixed: {
    month,
    fromInvoicesEur: 0,
    typedEur: 1000,
    totalEur: 1000,
    centres: [],
    typed: [
      { kind: "rent", eur: 1000 },
      { kind: "utilities", eur: 0 },
      { kind: "labour", eur: 0 },
    ],
  },
});

const calls: string[] = [];
let forbidden = false;
vi.mock("@/lib/api/client", () => ({
  apiJson: (url: string) => {
    calls.push(url);
    if (forbidden) return Promise.resolve({ ok: false, status: 403, error: { message: "no" } });
    return Promise.resolve({
      ok: true,
      status: 200,
      data: url.endsWith("?month=2026-11") ? doc("2026-11-01", 50, 10) : doc("2026-12-01", 200),
    });
  },
}));

const { default: MonthlySpendPage } = await import("@/app/(owner)/report/spesa/page");

afterEach(() => {
  cleanup();
  calls.length = 0;
  forbidden = false;
});

describe("«Spesa del mese» page", () => {
  it("starts on the current month and steps back with the picker", async () => {
    render(createElement(MonthlySpendPage));
    await waitFor(() =>
      expect(screen.getByTestId("monthly-spend-month").textContent).toBe("Dicembre 2026"),
    );
    expect(calls[0]).toBe("/api/reports/monthly-spend");
    expect(screen.getByTestId("monthly-spend-sum").textContent).toContain("1.200,00");
    expect(screen.getByTestId("monthly-spend-group-carne_pesce").textContent).toContain("200,00");
    expect(screen.queryByTestId("monthly-spend-group-latticini")).toBeNull();
    expect(screen.queryByTestId("monthly-spend-not-counted")).toBeNull();
    const next = screen.getByRole("button", { name: /mese successivo/i }) as HTMLButtonElement;
    expect(next.disabled).toBe(true);

    fireEvent.click(screen.getByRole("button", { name: /mese precedente/i }));
    await waitFor(() =>
      expect(screen.getByTestId("monthly-spend-month").textContent).toBe("Novembre 2026"),
    );
    expect(calls.at(-1)).toBe("/api/reports/monthly-spend?month=2026-11");
    expect(screen.getByTestId("monthly-spend-not-counted").textContent).toContain(
      "Non contati nei costi fissi: 10,00",
    );
    expect(
      (screen.getByRole("button", { name: /mese successivo/i }) as HTMLButtonElement).disabled,
    ).toBe(false);
  });

  it("a 403 shows the reserved notice and no figures", async () => {
    forbidden = true;
    render(createElement(MonthlySpendPage));
    await waitFor(() => expect(screen.getByRole("alert")).toBeTruthy());
    expect(screen.queryByTestId("monthly-spend-total")).toBeNull();
  });
});
