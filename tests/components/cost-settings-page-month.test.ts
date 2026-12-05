// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";

// Founder 2026-12-05: «Costi fissi» opens /costi/impostazioni, which had no way to see previous months.
let monthsStatus = 200;
let typedEur = 0;
vi.mock("@/lib/api/client", () => ({
  detailList: () => null,
  apiJson: (url: string, init?: { method?: string }) => {
    if (url.startsWith("/api/fixed-costs/months")) {
      if (monthsStatus !== 200) {
        return Promise.resolve({
          ok: false,
          status: monthsStatus,
          error: { code: "forbidden", message: "no" },
        });
      }
      const empty = { fromInvoicesEur: 0, centres: [], typed: [] };
      return Promise.resolve({
        ok: true,
        status: 200,
        data: {
          months: [
            { ...empty, month: "2026-12-01", typedEur, totalEur: typedEur },
            { ...empty, month: "2026-11-01", typedEur: 0, totalEur: 0 },
          ],
        },
      });
    }
    if (url === "/api/fixed-costs" && init?.method === "POST") {
      typedEur = 1500;
      return Promise.resolve({ ok: true, status: 200, data: {} });
    }
    if (url === "/api/settings") return Promise.resolve({ ok: true, status: 200, data: {} });
    return Promise.resolve({ ok: true, status: 200, data: { periods: [] } });
  },
}));
vi.mock("@/lib/costing/cost-forms", async (orig) => ({
  ...(await orig<typeof import("@/lib/costing/cost-forms")>()),
  rulesFormFrom: () => ({}),
  toFixedCostBody: () => ({ ok: true, body: {} }),
}));
vi.mock("next/link", () => ({
  default: (p: { href: string; children: unknown }) =>
    createElement("a", { href: p.href }, p.children as never),
}));
vi.mock("@/app/(owner)/costi/impostazioni/cost-centres-section", () => ({
  CostCentresSection: () => null,
}));
vi.mock("@/app/(owner)/costi/impostazioni/cost-rules-form", () => ({
  CostRulesForm: () => createElement("div", { "data-testid": "rules" }),
}));
vi.mock("@/app/(owner)/costi/impostazioni/fixed-cost-form", () => ({
  FixedCostForm: (p: { onSubmit: () => void }) =>
    createElement("button", { onClick: p.onSubmit }, "salva-test"),
}));

const { default: CostSettingsPage } = await import("@/app/(owner)/costi/impostazioni/page");

afterEach(() => {
  cleanup();
  monthsStatus = 200;
  typedEur = 0;
});

describe("cost settings page", () => {
  it("shows the fixed-cost month browser with the previous-month button", async () => {
    render(createElement(CostSettingsPage));
    await waitFor(() => expect(screen.getByTestId("fixed-cost-month")).toBeTruthy());
    expect(screen.getByRole("button", { name: /mese precedente/i })).toBeTruthy();
  });

  it("refreshes the card after saving a fixed cost on the same page", async () => {
    render(createElement(CostSettingsPage));
    await waitFor(() => expect(screen.getByTestId("fixed-cost-month")).toBeTruthy());
    expect(screen.queryByTestId("fixed-cost-month-total")).toBeNull();
    fireEvent.click(screen.getByText("salva-test"));
    await waitFor(() =>
      expect(screen.getByTestId("fixed-cost-month-total").textContent).toContain("1.500,00"),
    );
  });

  it("renders no card but the rest of the page when the months API refuses", async () => {
    monthsStatus = 403;
    render(createElement(CostSettingsPage));
    await waitFor(() => expect(screen.getByTestId("rules")).toBeTruthy());
    expect(screen.queryByTestId("fixed-cost-month")).toBeNull();
  });
});
