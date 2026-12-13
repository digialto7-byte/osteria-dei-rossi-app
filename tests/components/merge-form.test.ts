// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Ingredient } from "@/server/master/ingredients";

// «Unisci con…»: choosing the target reads the preview; blockers disable the confirm; the confirm POSTs and reports back.

const base = (id: string, name: string): Ingredient => ({
  id,
  name,
  baseUnit: "kg",
  group: null,
  isDrink: false,
  isStock: true,
  allergens: [],
  allergenStatus: "confirmed",
  allergensConfirmedAt: null,
  defaultShelfLifeDays: null,
  isActive: true,
  mergedIntoId: null,
});
const SOURCE = base("d0000000-0000-4000-8000-000000000001", "Parmigiano (demo)");
const TARGET = base("d0000000-0000-4000-8000-000000000002", "Parmigiano Reggiano (demo)");

const preview = (blockers: unknown[] = []) => ({
  source: { id: SOURCE.id, name: SOURCE.name, baseUnit: "kg" },
  target: { id: TARGET.id, name: TARGET.name, baseUnit: "kg" },
  supplierItems: 2,
  invoiceLines: 0,
  recipes: [],
  stockByLocation: blockers.length ? [{ locationId: "l", location: "Cucina", qty: 1 }] : [],
  staffMealRule: "none",
  allergensAdded: [],
  groupCopied: null,
  blockers,
  warnings: [],
});

let nextPreview = preview();
const calls: { path: string; init?: { method?: string; body?: unknown } }[] = [];
vi.mock("@/lib/api/client", () => ({
  apiJson: (path: string, init?: { method?: string; body?: unknown }) => {
    calls.push({ path, init });
    if (init?.method === "POST")
      return Promise.resolve({ ok: true, status: 200, data: { merge: {} } });
    return Promise.resolve({ ok: true, status: 200, data: { preview: nextPreview } });
  },
}));

import { MergeForm } from "@/app/(owner)/anagrafiche/ingredienti/merge-form";

const onDone = vi.fn();
const onCancel = vi.fn();
beforeEach(() => {
  calls.length = 0;
  nextPreview = preview();
  onDone.mockReset();
  onCancel.mockReset();
});
afterEach(cleanup);

const renderForm = () =>
  render(createElement(MergeForm, { source: SOURCE, all: [SOURCE, TARGET], onDone, onCancel }));

describe("MergeForm", () => {
  it("reads the preview for the chosen target, then merges on Conferma", async () => {
    renderForm();
    const confirm = screen.getByRole("button", { name: "Conferma unione" });
    expect(confirm).toHaveProperty("disabled", true);
    fireEvent.change(screen.getByRole("combobox"), { target: { value: TARGET.id } });
    expect(await screen.findByText("Articoli dei fornitori spostati: 2")).toBeTruthy();
    expect(calls[0]?.path).toBe(`/api/ingredients/${SOURCE.id}/merge?target=${TARGET.id}`);
    expect(confirm).toHaveProperty("disabled", false);
    fireEvent.click(confirm);
    await vi.waitFor(() => expect(onDone).toHaveBeenCalled());
    expect(calls[1]).toEqual({
      path: `/api/ingredients/${SOURCE.id}/merge`,
      init: { method: "POST", body: { targetId: TARGET.id } },
    });
    expect(onDone).toHaveBeenCalledWith(
      "«Parmigiano (demo)» è stato unito a «Parmigiano Reggiano (demo)».",
    );
  });

  it("shows the blockers with the stock per location and keeps Conferma disabled", async () => {
    nextPreview = preview([{ code: "merge_source_has_stock" }]);
    renderForm();
    fireEvent.change(screen.getByRole("combobox"), { target: { value: TARGET.id } });
    expect(await screen.findByText("Non si può unire:")).toBeTruthy();
    expect(screen.getByText(/^Cucina: 1\s?kg$/)).toBeTruthy();
    expect(screen.getByRole("button", { name: "Conferma unione" })).toHaveProperty(
      "disabled",
      true,
    );
    fireEvent.click(screen.getByRole("button", { name: "Annulla" }));
    expect(onCancel).toHaveBeenCalled();
  });

  it("says so when no other ingredient can be the target", () => {
    render(createElement(MergeForm, { source: SOURCE, all: [SOURCE], onDone, onCancel }));
    expect(
      screen.getByText("Nessun altro ingrediente attivo con la stessa unità base."),
    ).toBeTruthy();
  });
});
