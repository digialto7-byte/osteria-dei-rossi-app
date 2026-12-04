// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { PLATFORM_API_SCHEMAS } from "@/lib/platform/api";
import { DEMO_TENANT_ID } from "./console-fixtures";

// SP5 PR 3 (docs/plans/2026-12-03-sp5-entitlements.md §5): the console's «Funzionalità» section. One read; each write is one POST, then the section reads again.
// Enforce is asked first; going back to observe is not.
type Reply =
  | { ok: true; status: number; data: unknown }
  | { ok: false; status: number; error: { code: string; message: string } };

const calls: { path: string; method?: string; body?: unknown }[] = [];
let replies: Record<string, Reply[]> = {};
vi.mock("@/lib/api/client", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/api/client")>()),
  apiJson: (path: string, init?: { method?: string; body?: unknown }) => {
    calls.push({ path, method: init?.method, body: init?.body });
    const next = replies[path]?.shift();
    return Promise.resolve(next ?? { ok: true, status: 200, data: EXAMPLE });
  },
}));

const { VenueEntitlements } = await import("@/components/console/venue-entitlements");

const EXAMPLE = PLATFORM_API_SCHEMAS.tenantEntitlementsResponse.example;
const BASE = `/api/platform/tenants/${DEMO_TENANT_ID}/entitlements`;
const ok = (data: unknown): Reply => ({ ok: true, status: 200, data });
const posts = () => calls.filter((c) => c.method === "POST");
const mount = () => render(createElement(VenueEntitlements, { tenantId: DEMO_TENANT_ID }));

beforeEach(() => {
  calls.length = 0;
  replies = {};
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(new Date("2026-11-15T10:00:00Z"));
});
afterEach(() => {
  vi.useRealTimers();
  cleanup();
});

describe("the «Funzionalità» section", () => {
  it("shows the mode, the plan, each feature's state and the observations", async () => {
    mount();
    expect(await screen.findByText(/Osservazione: nulla viene bloccato/)).toBeTruthy();
    expect((screen.getByLabelText("Piano") as HTMLSelectElement).value).toBe("legacy-full");
    expect(screen.getByText("sempre attiva")).toBeTruthy();
    expect(
      screen.getByText(
        "spenta · nel piano · eccezione: spenta, motivo unpaid, fino al 31 dic 2026",
      ),
    ).toBeTruthy();
    expect(screen.getByText("oggi · stock · api/stock · 3 volte")).toBeTruthy();
    expect(calls).toEqual([{ path: BASE, method: undefined, body: undefined }]);
  });

  it("enforce is asked first, then posted with confirm, then the section reads again", async () => {
    mount();
    fireEvent.click(await screen.findByRole("button", { name: "Passa ad applicazione" }));
    expect(posts()).toEqual([]);
    expect(
      screen.getByText(/vengono bloccate subito per tutte le persone del locale/),
    ).toBeTruthy();
    replies[`${BASE}/mode`] = [ok({ changed: true, mode: "enforce" })];
    replies[BASE] = [ok({ ...EXAMPLE, mode: "enforce" })];
    fireEvent.click(screen.getByRole("button", { name: "Sì, applica" }));
    expect(await screen.findByRole("button", { name: "Torna a osservazione" })).toBeTruthy();
    expect(posts()).toEqual([
      { path: `${BASE}/mode`, method: "POST", body: { mode: "enforce", confirm: true } },
    ]);
    expect(screen.getByText("Salvato.")).toBeTruthy();
  });

  it("«Annulla» on the question posts nothing", async () => {
    mount();
    fireEvent.click(await screen.findByRole("button", { name: "Passa ad applicazione" }));
    fireEvent.click(screen.getByRole("button", { name: "Annulla" }));
    expect(posts()).toEqual([]);
    expect(screen.getByRole("button", { name: "Passa ad applicazione" })).toBeTruthy();
  });

  it("back to observe needs no question", async () => {
    replies[BASE] = [ok({ ...EXAMPLE, mode: "enforce" })];
    mount();
    fireEvent.click(await screen.findByRole("button", { name: "Torna a osservazione" }));
    await waitFor(() =>
      expect(posts()).toEqual([
        { path: `${BASE}/mode`, method: "POST", body: { mode: "observe" } },
      ]),
    );
  });

  it("changes the plan; the button waits for a different plan", async () => {
    mount();
    const button = await screen.findByRole("button", { name: "Cambia piano" });
    expect(button.hasAttribute("disabled")).toBe(true);
    fireEvent.change(screen.getByLabelText("Piano"), { target: { value: "tier-1" } });
    replies[`${BASE}/plan`] = [ok({ changed: true, planKey: "tier-1" })];
    fireEvent.click(button);
    await waitFor(() =>
      expect(posts()).toEqual([
        { path: `${BASE}/plan`, method: "POST", body: { planKey: "tier-1" } },
      ]),
    );
  });

  it("saves an exception with its reason code and the Rome midnight after the last day", async () => {
    mount();
    fireEvent.change(await screen.findByLabelText("Funzionalità"), { target: { value: "stock" } });
    fireEvent.change(screen.getByLabelText("Stato"), { target: { value: "on" } });
    fireEvent.change(screen.getByLabelText(/^Motivo \(codice\)/), {
      target: { value: "prova_gratuita" },
    });
    fireEvent.change(screen.getByLabelText("Ultimo giorno (facoltativo)"), {
      target: { value: "2026-12-31" },
    });
    replies[`${BASE}/overrides`] = [
      ok({ featureKey: "stock", enabled: true, expiresAt: "2026-12-31T23:00:00.000Z" }),
    ];
    fireEvent.click(screen.getByRole("button", { name: "Salva eccezione" }));
    await waitFor(() =>
      expect(posts()).toEqual([
        {
          path: `${BASE}/overrides`,
          method: "POST",
          body: {
            featureKey: "stock",
            enabled: true,
            reasonCode: "prova_gratuita",
            expiresAt: "2026-12-31T23:00:00.000Z",
          },
        },
      ]),
    );
  });

  it("a refusal (400) says to check the fields; only switchable features can be picked", async () => {
    mount();
    const select = (await screen.findByLabelText("Funzionalità")) as HTMLSelectElement;
    expect([...select.options].map((o) => o.value)).toEqual(["stock"]);
    fireEvent.change(screen.getByLabelText(/^Motivo \(codice\)/), { target: { value: "trial" } });
    replies[`${BASE}/overrides`] = [
      { ok: false, status: 400, error: { code: "invalid_request", message: "dal server" } },
    ];
    fireEvent.click(screen.getByRole("button", { name: "Salva eccezione" }));
    expect(await screen.findByText("Richiesta non valida: controlla i campi.")).toBeTruthy();
  });

  it("says when there are no observations", async () => {
    replies[BASE] = [ok({ ...EXAMPLE, observations: [] })];
    mount();
    expect(await screen.findByText("Nessuna osservazione negli ultimi 30 giorni.")).toBeTruthy();
  });
});
