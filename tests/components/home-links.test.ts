// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

let role = "owner";
let isDemo = false;
const apiJson = vi.fn((path: string) =>
  Promise.resolve({
    ok: true,
    status: 200,
    // M25b: Home also reads the open alerts (owner and chef): an empty list here; every other path answers /api/me.
    data: path.startsWith("/api/alerts?")
      ? { alerts: [], nextCursor: null, canRaiseTest: false }
      : {
          user: { id: "a0000000-0000-4000-8000-000000000001", displayName: "Utente Demo", role },
          tenant: { id: "b0000000-0000-4000-8000-000000000001", name: "Osteria Demo", isDemo },
          settings: ME_SETTINGS,
        },
  }),
);
vi.mock("@/lib/api/client", () => ({ apiJson: (path: string) => apiJson(path) }));
const replace = vi.fn();
vi.mock("next/navigation", () => ({ useRouter: () => ({ replace }) }));

import HomePage from "@/app/(owner)/page";
import { resetMe } from "@/components/use-me";
import { ME_SETTINGS } from "../helpers/me-data";

beforeEach(() => {
  // useMe keeps one /api/me answer per session; every case starts a new one.
  resetMe();
  apiJson.mockClear();
  replace.mockClear();
  role = "owner";
  isDemo = false;
});
afterEach(cleanup);

const link = (name: string) => screen.queryByRole("link", { name: new RegExp(`^${name}`) });
const open = async (who: string) => {
  role = who;
  const view = render(createElement(HomePage));
  await screen.findByRole("heading", { name: /Utente Demo/ });
  return view;
};

describe("Oggi, the home page", () => {
  it("reads /api/me once", async () => {
    await open("owner");
    expect(apiJson.mock.calls.filter(([path]) => path === "/api/me")).toHaveLength(1);
  });

  it("shows the account card, with the role word the e2e suite reads", async () => {
    await open("owner");
    expect(screen.getByText("Osteria Demo")).toBeTruthy();
    expect(screen.getByTestId("role").textContent).toBe("Ruolo: Titolare");
  });

  // Re-pinned on purpose by the Home redesign (founder 2026-12-03): «Da fare» is one list of rows, no separate big primary button.
  it("gives the owner Carica una fattura as the first «Da fare» row, to /fatture", async () => {
    const { container } = await open("owner");
    expect(link("Carica una fattura")?.getAttribute("href")).toBe("/fatture");
    const todo = screen.getByRole("region", { name: "Da fare" });
    expect(todo.querySelector("a")?.getAttribute("href")).toBe("/fatture");
    const primaries = [...container.querySelectorAll("a")].filter((a) =>
      a.className.includes("bg-accent"),
    );
    expect(primaries).toHaveLength(0);
  });

  it.each(["owner", "admin", "chef"])(
    "gives the %s no primary-button link: every action is a row with an icon and an arrow",
    async (who) => {
      const { container } = await open(who);
      const primaries = [...container.querySelectorAll("a")].filter((a) =>
        a.className.includes("bg-accent"),
      );
      expect(primaries).toHaveLength(0);
      const rows = [...screen.getByRole("region", { name: "Da fare" }).querySelectorAll("a")];
      expect(rows.length).toBeGreaterThan(0);
      for (const row of rows) {
        expect(row.querySelectorAll("svg[aria-hidden='true']")).toHaveLength(2);
      }
    },
  );

  // Home-menu cleanup (founder 2026-11-29): Home keeps one primary and the three daily rows; tables, menu, payables, costs and import
  // are one tap away in the bar and in Altro (tests/lib/nav/nav-model.test.ts).
  it.each(["owner", "admin"])(
    "%s keeps bookings, day close and kitchen tickets on Home, nothing else",
    async (who) => {
      await open(who);
      expect(link("Prenotazioni")?.getAttribute("href")).toBe("/prenotazioni?filter=da-confermare");
      expect(link("Chiusura del giorno")?.getAttribute("href")).toBe("/chiusura");
      expect(link("Comande")?.getAttribute("href")).toBe("/cucina");
      for (const moved of [
        "Tavoli",
        "Menu e prezzi",
        "Pagamenti",
        "Costi dei piatti",
        "Importa da file",
      ]) {
        expect(screen.queryByRole("link", { name: new RegExp(`^${moved}`) }), moved).toBeNull();
      }
    },
  );

  it("gives the admin the bookings first, no staff card (it is in the drawer) and no alerts", async () => {
    // Re-pinned on purpose (menu drawer, founder 2026-12-03): «Personale e dispositivi» left Home.
    await open("admin");
    expect(link("Prenotazioni")?.getAttribute("href")).toBe("/prenotazioni?filter=da-confermare");
    expect(link("Personale e dispositivi")).toBeNull();
    expect(link("Avvisi")).toBeNull();
  });

  it("gives the owner and the admin the first-steps list, with seven steps", async () => {
    for (const who of ["owner", "admin"]) {
      const { container } = await open(who);
      const summary = screen.getByText(/^Primi passi · /);
      const list = summary.parentElement!.querySelector("ul")!;
      expect(list.querySelectorAll("a")).toHaveLength(7);
      expect(container.textContent).toContain("Carica il magazzino iniziale");
      expect(container.textContent).toContain("Carica la prima fattura");
      cleanup();
    }
  });

  it("gives the chef the kitchen jobs, no first steps, no money and no euro sign", async () => {
    const { container } = await open("chef");
    expect(link("Nuova produzione")?.getAttribute("href")).toBe("/produzione/nuova");
    expect(link("Conteggio giornaliero")?.getAttribute("href")).toBe("/magazzino/conteggi");
    expect(link("Registra uno spreco")?.getAttribute("href")).toBe("/magazzino?azione=spreco");
    expect(screen.queryByText(/^Primi passi · /)).toBeNull();
    for (const forbidden of ["/pagamenti", "/costi", "/fatture", "/menu", "/tavoli"]) {
      expect(container.querySelector(`a[href="${forbidden}"]`), forbidden).toBeNull();
    }
    expect(container.textContent).not.toContain("€");
  });

  it("sends the waiter to the tables and renders nothing", async () => {
    role = "waiter";
    const { container } = render(createElement(HomePage));
    await waitFor(() => expect(replace).toHaveBeenCalledWith("/tavoli"));
    expect(replace).toHaveBeenCalledTimes(1);
    expect(container.innerHTML).toBe("");
  });

  // Re-pinned on purpose by the Home redesign (founder 2026-12-03): the account card is gone; the venue sits under «Ciao, {name}».
  it("shows the venue name under the greeting, not as a display-face line", async () => {
    await open("owner");
    const line = screen.getByTestId("role").parentElement!;
    expect(line.textContent).toBe("Osteria Demo · Ruolo: Titolare");
    expect(line.className).not.toContain("font-display");
    expect(line.previousElementSibling?.textContent).toBe("Ciao, Utente Demo");
  });

  it("shows «Caricamento…» and no greeting while /api/me is still pending", async () => {
    apiJson.mockImplementationOnce(() => new Promise(() => {}));
    render(createElement(HomePage));
    expect(await screen.findByText("Caricamento…")).toBeTruthy();
    expect(screen.queryByRole("heading", { name: /Utente Demo/ })).toBeNull();
  });

  it.each(["owner", "admin", "chef"])("does not redirect the %s", async (who) => {
    await open(who);
    expect(replace).not.toHaveBeenCalled();
  });

  it("has no Esci inside the page: it lives in the header band (QW6, tests/components/app-shell.test.ts)", async () => {
    await open("chef");
    expect(screen.queryByRole("button", { name: "Esci" })).toBeNull();
  });

  it("says so when the account is enabled for no venue", async () => {
    apiJson.mockImplementationOnce(() =>
      Promise.resolve({
        ok: false,
        status: 403,
        error: { code: "no_tenant", message: "x" },
      } as never),
    );
    render(createElement(HomePage));
    expect(await screen.findByRole("alert")).toBeTruthy();
    expect(screen.getByRole("alert").textContent).toContain("non è abilitato");
  });

  it.each([500, 0])(
    "says the access could not be checked, with a retry, on a %i",
    async (status) => {
      apiJson.mockImplementationOnce(() =>
        Promise.resolve({ ok: false, status, error: { code: "boom", message: "x" } } as never),
      );
      render(createElement(HomePage));
      const alert = await screen.findByRole("alert");
      expect(alert.textContent).toContain("Non riusciamo a verificare");
      expect(screen.queryByText("Non hai effettuato l'accesso.")).toBeNull();
      expect(screen.queryByRole("link", { name: "Accedi" })).toBeNull();
      fireEvent.click(screen.getByRole("button", { name: "Riprova" }));
      await screen.findByRole("heading", { name: /Utente Demo/ });
    },
  );

  it("offers the login when signed out", async () => {
    apiJson.mockImplementationOnce(() =>
      Promise.resolve({
        ok: false,
        status: 401,
        error: { code: "unauthenticated", message: "x" },
      } as never),
    );
    render(createElement(HomePage));
    expect((await screen.findByRole("link", { name: "Accedi" })).getAttribute("href")).toBe(
      "/login",
    );
  });
});

// The demo notice of every signed-in page, home included, comes from the (owner) layout
// (tests/components/owner-layout.test.ts). The home page must not draw a second one.
describe("Home page demo banner", () => {
  it.each(["owner", "chef"])("draws no banner of its own for a demo tenant's %s", async (who) => {
    isDemo = true;
    role = who;
    render(createElement(HomePage));
    await screen.findByRole("heading", { name: /Utente Demo/ });
    expect(screen.queryByText("Dati di prova — non sono dati reali.")).toBeNull();
    expect(link("Elimina dati di prova")).toBeNull();
  });
});
