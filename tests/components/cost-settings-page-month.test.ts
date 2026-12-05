// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";

// Founder 2026-12-05: «Costi fissi» opens /costi/impostazioni, which had no way to see previous months.
let status = 200;
vi.mock("@/lib/api/client", () => ({
  detailList: () => null,
  apiJson: (url: string) => {
    if (status !== 200) {
      return Promise.resolve({
        ok: false,
        status,
        error: { code: "forbidden", message: "no" },
      });
    }
    if (url.startsWith("/api/fixed-costs/months")) {
      return Promise.resolve({
        ok: true,
        status: 200,
        data: {
          months: [
            {
              month: "2026-12-01",
              fromInvoicesEur: 0,
              typedEur: 0,
              totalEur: 0,
              centres: [],
              typed: [],
            },
            {
              month: "2026-11-01",
              fromInvoicesEur: 0,
              typedEur: 0,
              totalEur: 0,
              centres: [],
              typed: [],
            },
          ],
        },
      });
    }
    return Promise.resolve({ ok: true, status: 200, data: { periods: [] } });
  },
}));
vi.mock("next/link", () => ({
  default: (p: { href: string; children: unknown }) =>
    createElement("a", { href: p.href }, p.children as never),
}));
vi.mock("@/app/(owner)/costi/impostazioni/cost-centres-section", () => ({
  CostCentresSection: () => null,
}));
vi.mock("@/app/(owner)/costi/impostazioni/cost-rules-form", () => ({ CostRulesForm: () => null }));
vi.mock("@/app/(owner)/costi/impostazioni/fixed-cost-form", () => ({ FixedCostForm: () => null }));

const { default: CostSettingsPage } = await import("@/app/(owner)/costi/impostazioni/page");

afterEach(() => {
  cleanup();
  status = 200;
});

describe("cost settings page", () => {
  it("shows the fixed-cost month browser with the previous-month button", async () => {
    render(createElement(CostSettingsPage));
    await waitFor(() => expect(screen.getByTestId("fixed-cost-month")).toBeTruthy());
    expect(screen.getByRole("button", { name: /mese precedente/i })).toBeTruthy();
  });

  it("shows no month browser when the API answers 403", async () => {
    status = 403;
    render(createElement(CostSettingsPage));
    await waitFor(() => expect(screen.getByRole("alert")).toBeTruthy());
    expect(screen.queryByTestId("fixed-cost-month")).toBeNull();
  });
});
