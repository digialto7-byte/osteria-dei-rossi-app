// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { resetMe } from "@/components/use-me";

vi.mock("next/navigation", () => ({
  usePathname: () => "/fatture",
  useRouter: () => ({ replace: vi.fn(), push: vi.fn() }),
}));

import OwnerLayout from "@/app/(owner)/layout";
import { ME_SETTINGS } from "../helpers/me-data";

let role = "owner";
let isDemo = false;
beforeEach(() => {
  resetMe();
  role = "owner";
  isDemo = false;
  vi.stubGlobal("fetch", () =>
    Promise.resolve(
      new Response(
        JSON.stringify({
          user: { id: "a0000000-0000-4000-8000-000000000001", displayName: "Utente Demo", role },
          tenant: { id: "b0000000-0000-4000-8000-000000000001", name: "Osteria Demo", isDemo },
          settings: ME_SETTINGS,
        }),
        { status: 200 },
      ),
    ),
  );
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

const BANNER = "Dati di prova — non sono dati reali.";
const renderPage = () =>
  render(createElement(OwnerLayout, null, createElement("h1", null, "Pagina")));

// Every signed-in page, home included, gets the demo notice from this one layout (CLAUDE.md demo-data).
describe("the signed-in layout and the demo banner", () => {
  it("a demo tenant's owner sees one banner and one link to the reset page", async () => {
    isDemo = true;
    renderPage();
    await waitFor(() => expect(screen.getAllByText(BANNER)).toHaveLength(1));
    const links = screen.getAllByRole("link", { name: "Elimina dati di prova" });
    expect(links).toHaveLength(1);
    expect(links[0]!.getAttribute("href")).toBe("/impostazioni/dati-di-prova");
  });

  it("a waiter of a demo tenant sees the banner but not the link", async () => {
    isDemo = true;
    role = "waiter";
    renderPage();
    await waitFor(() => expect(screen.getAllByText(BANNER)).toHaveLength(1));
    expect(screen.queryByRole("link", { name: "Elimina dati di prova" })).toBeNull();
  });

  it("a tenant without demo data shows no banner", async () => {
    renderPage();
    // The tab bar appears once /api/me has answered, so "no banner" below is an absence for a known tenant.
    await screen.findByRole("navigation", { name: "Sezioni" });
    expect(screen.queryByText(BANNER)).toBeNull();
  });
});

describe("the signed-in layout and the page", () => {
  it("renders the page inside exactly one main", async () => {
    renderPage();
    await screen.findByRole("heading", { name: "Pagina" });
    expect(screen.getAllByRole("main")).toHaveLength(1);
    expect(screen.getByRole("main").contains(screen.getByRole("heading", { name: "Pagina" }))).toBe(
      true,
    );
  });
});

// Incident 2026-11-28: a bad APP_ORIGIN made readAppOrigin() throw inside this layout and every owner page answered 500.
describe("the signed-in layout and the console link", () => {
  const LINK = "Torna alla console";
  afterEach(() => vi.unstubAllEnvs());

  it("shows the link to an admin when CONSOLE_HOST and APP_ORIGIN are valid", async () => {
    role = "admin";
    vi.stubEnv("CONSOLE_HOST", "console.example.com");
    vi.stubEnv("APP_ORIGIN", "https://app.example.com");
    renderPage();
    const links = await screen.findAllByRole("link", { name: LINK });
    expect(links[0]!.getAttribute("href")).toBe("https://console.example.com/");
  });

  it("renders the page without the link, and reports the reason codes, when APP_ORIGIN is invalid", async () => {
    role = "admin";
    vi.stubEnv("CONSOLE_HOST", "console.example.com");
    vi.stubEnv("APP_ORIGIN", "https://Secret-Venue.example.com/\n");
    const logged = vi.spyOn(console, "error").mockImplementation(() => {});
    renderPage();
    await screen.findByRole("heading", { name: "Pagina" });
    await screen.findByRole("navigation", { name: "Sezioni" });
    expect(screen.queryByRole("link", { name: LINK })).toBeNull();
    const text = logged.mock.calls.flat().join(" ");
    expect(text).toContain("APP_ORIGIN");
    expect(text).toContain("uppercase");
    expect(text).toContain("trailing_slash");
    expect(text).not.toContain("Secret-Venue");
    logged.mockRestore();
  });

  it("renders the page without the link when CONSOLE_HOST is invalid", async () => {
    role = "admin";
    vi.stubEnv("CONSOLE_HOST", "https://console.example.com");
    vi.stubEnv("APP_ORIGIN", "https://app.example.com");
    const logged = vi.spyOn(console, "error").mockImplementation(() => {});
    renderPage();
    await screen.findByRole("heading", { name: "Pagina" });
    expect(screen.queryByRole("link", { name: LINK })).toBeNull();
    expect(logged.mock.calls.flat().join(" ")).toContain("has_scheme");
    logged.mockRestore();
  });

  it("reports both variables when both are invalid", async () => {
    vi.stubEnv("CONSOLE_HOST", "Console.example.com");
    vi.stubEnv("APP_ORIGIN", "app.example.com");
    const logged = vi.spyOn(console, "error").mockImplementation(() => {});
    renderPage();
    await screen.findByRole("heading", { name: "Pagina" });
    const text = logged.mock.calls.flat().join(" ");
    expect(text).toContain("CONSOLE_HOST");
    expect(text).toContain("APP_ORIGIN");
    logged.mockRestore();
  });
});
