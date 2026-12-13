// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { resetMe } from "@/components/use-me";
import { ME_SETTINGS } from "../helpers/me-data";

const item = (n: number, name: string, group: string | null, isDrink = false) => ({
  id: `d0000000-0000-4000-8000-00000000000${n}`,
  name,
  baseUnit: "kg",
  group,
  isDrink,
  isStock: true,
  allergens: [],
  allergenStatus: "confirmed",
  allergensConfirmedAt: null,
  defaultShelfLifeDays: null,
  isActive: true,
});
const COCA = item(1, "COCA COLA 33 CL", null);
const MANZO = item(2, "Manzo muscolo", null);
const FARINA = item(3, "Farina 00", "dispensa");

let role = "owner";
const calls: { path: string; init?: { method?: string; body?: unknown } }[] = [];
const ok = (data: unknown) => Promise.resolve({ ok: true, status: 200, data });
const apiJson = vi.fn((path: string, init?: { method?: string; body?: unknown }) => {
  calls.push({ path, init });
  if (path === "/api/me") {
    return ok({
      user: { id: "a0000000-0000-4000-8000-000000000001", displayName: "Utente Demo", role },
      tenant: { id: "b0000000-0000-4000-8000-000000000001", name: "Osteria Demo" },
      settings: ME_SETTINGS,
    });
  }
  if (path === "/api/ingredients/group-suggestions") {
    return ok({
      suggestions: [
        { id: COCA.id, group: "bevande", isDrink: true },
        { id: MANZO.id, group: "carne_pesce", isDrink: false },
      ],
    });
  }
  if (path === "/api/ingredients/groups") return ok({ updated: 1 });
  if (path.startsWith("/api/ingredients")) return ok({ ingredients: [COCA, FARINA, MANZO] });
  return Promise.resolve({ ok: false, status: 404, error: { code: "not_found", message: "x" } });
});
vi.mock("@/lib/api/client", () => ({
  apiJson: (path: string, init?: { method?: string; body?: unknown }) => apiJson(path, init),
}));

import IngredientGroupsPage from "@/app/(owner)/anagrafiche/ingredienti/gruppi/page";

beforeEach(() => {
  resetMe();
  role = "owner";
  calls.length = 0;
  apiJson.mockClear();
});
afterEach(cleanup);

const patches = () =>
  calls.filter((c) => c.path === "/api/ingredients/groups").map((c) => c.init?.body);

describe("Gruppi", () => {
  it("lists items by group with «Da assegnare» first", async () => {
    render(createElement(IngredientGroupsPage));
    const headings = await screen.findAllByRole("heading", { level: 2 });
    expect(headings.map((h) => h.textContent)).toEqual(["Da assegnare (2)", "Dispensa (1)"]);
  });

  it("moves the selected items to a group", async () => {
    render(createElement(IngredientGroupsPage));
    fireEvent.click(await screen.findByRole("checkbox", { name: "Seleziona COCA COLA 33 CL" }));
    fireEvent.change(screen.getByRole("combobox", { name: "Sposta in gruppo" }), {
      target: { value: "bevande" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Sposta" }));
    await waitFor(() => expect(patches()).toEqual([{ ids: [COCA.id], group: "bevande" }]));
    expect(await screen.findByRole("status")).toBeTruthy();
  });

  it("selects a whole group and marks it as drinks", async () => {
    render(createElement(IngredientGroupsPage));
    fireEvent.click(
      await screen.findByRole("checkbox", { name: "Seleziona tutto il gruppo Da assegnare" }),
    );
    fireEvent.click(screen.getByRole("button", { name: "Segna come bevanda" }));
    await waitFor(() => expect(patches()).toEqual([{ ids: [COCA.id, MANZO.id], isDrink: true }]));
  });

  it("pre-fills suggestions, saves nothing until confirmed, and sends only the ticked ones", async () => {
    render(createElement(IngredientGroupsPage));
    fireEvent.click(await screen.findByRole("button", { name: "Suggerisci gruppi" }));
    const manzo = await screen.findByRole("checkbox", {
      name: "Manzo muscolo · Suggerito: Carne e pesce",
    });
    expect(patches()).toEqual([]);
    fireEvent.click(manzo);
    fireEvent.click(screen.getByRole("button", { name: "Conferma i suggerimenti selezionati" }));
    await waitFor(() =>
      expect(patches()).toEqual([
        { ids: [COCA.id], group: "bevande" },
        { ids: [COCA.id], isDrink: true },
      ]),
    );
  });

  it("confirms the group and the drink flag separately: a declined «Bevanda» is not sent", async () => {
    render(createElement(IngredientGroupsPage));
    fireEvent.click(await screen.findByRole("button", { name: "Suggerisci gruppi" }));
    const drink = (await screen.findByRole("checkbox", {
      name: "«Bevanda per la rivendita» per COCA COLA 33 CL",
    })) as HTMLInputElement;
    expect(drink.checked).toBe(true);
    expect(
      screen.queryByRole("checkbox", { name: "«Bevanda per la rivendita» per Manzo muscolo" }),
    ).toBeNull();
    fireEvent.click(drink);
    fireEvent.click(screen.getByRole("button", { name: "Conferma i suggerimenti selezionati" }));
    await waitFor(() =>
      expect(patches()).toEqual([
        { ids: [MANZO.id], group: "carne_pesce" },
        { ids: [COCA.id], group: "bevande" },
      ]),
    );
  });

  it("discarding suggestions writes nothing", async () => {
    render(createElement(IngredientGroupsPage));
    fireEvent.click(await screen.findByRole("button", { name: "Suggerisci gruppi" }));
    fireEvent.click(await screen.findByRole("button", { name: "Annulla suggerimenti" }));
    expect(await screen.findByRole("button", { name: "Suggerisci gruppi" })).toBeTruthy();
    expect(patches()).toEqual([]);
  });

  it("a chef sees no controls", async () => {
    role = "chef";
    render(createElement(IngredientGroupsPage));
    await screen.findByText("Operazione non consentita per il tuo ruolo.");
    expect(screen.queryByRole("button", { name: "Suggerisci gruppi" })).toBeNull();
    expect(within(document.body).queryAllByRole("checkbox")).toHaveLength(0);
  });
});
