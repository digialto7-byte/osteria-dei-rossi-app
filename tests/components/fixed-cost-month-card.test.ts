// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { FixedCostMonth } from "@/server/costing/fixed-cost-months";

// Founder 2026-12-05: the card showed only the current month, so an approved November invoice («Consulenze») was invisible.
const DECEMBER: FixedCostMonth = {
  month: "2026-12-01",
  fromInvoicesEur: 0,
  typedEur: 0,
  totalEur: 0,
  centres: [],
  typed: [],
};
const NOVEMBER: FixedCostMonth = {
  month: "2026-11-01",
  fromInvoicesEur: 769.23,
  typedEur: 0,
  totalEur: 769.23,
  centres: [
    { costCentreId: "cc000000-0000-4000-8000-0000000000c1", name: "Consulenze", netEur: 769.23 },
  ],
  typed: [],
};

let months: FixedCostMonth[];
vi.mock("@/lib/api/client", () => ({
  apiJson: () => Promise.resolve({ ok: true, status: 200, data: { months } }),
}));

const { FixedCostMonthCard } = await import("@/app/(owner)/costi/fixed-cost-month-card");

afterEach(cleanup);

describe("FixedCostMonthCard month picker", () => {
  it("starts on the current month and steps back to the previous one", async () => {
    months = [DECEMBER, NOVEMBER];
    render(createElement(FixedCostMonthCard));
    await waitFor(() => expect(screen.getByText("Dicembre 2026")).toBeTruthy());
    expect(screen.getByText("Nessun costo fisso in questo mese.")).toBeTruthy();
    expect(screen.queryByText(/Consulenze/)).toBeNull();

    const prev = screen.getByRole("button", { name: /mese precedente/i }) as HTMLButtonElement;
    const next = screen.getByRole("button", { name: /mese successivo/i }) as HTMLButtonElement;
    expect(next.disabled).toBe(true);
    expect(prev.disabled).toBe(false);

    fireEvent.click(prev);
    expect(screen.getByText("Novembre 2026")).toBeTruthy();
    expect(screen.getByText(/Consulenze/)).toBeTruthy();
    expect(screen.getByTestId("fixed-cost-month-total").textContent).toContain("769,23");
    expect(prev.disabled).toBe(true);
    expect(next.disabled).toBe(false);

    fireEvent.click(next);
    expect(screen.getByText("Dicembre 2026")).toBeTruthy();
    expect(screen.queryByText(/Consulenze/)).toBeNull();
  });
});
