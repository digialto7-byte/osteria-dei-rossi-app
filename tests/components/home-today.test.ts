// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

let role = "owner";
type Reply =
  { ok: true; status: 200; data: unknown } | { ok: false; status: number; error: unknown };
let todayReply: () => Promise<Reply>;
// M25b: Home also reads the newest open alerts, five at most (owner and chef) and acknowledges them.
const EMPTY_ALERTS = { alerts: [], nextCursor: null, canRaiseTest: false };
let alertsReply: () => Promise<Reply> = () =>
  Promise.resolve({ ok: true, status: 200, data: EMPTY_ALERTS });
// The owner's and the admin's Oggi read /api/dashboard, whose `today` block is the /api/today summary (UX plan 3.3, owner
// dashboard plan 2.3). These tests keep scripting the summary with `todayReply`; the dashboard reply wraps it.
let passwordMethod: "link" | "password" = "password";
// QW3: owner and admin also read the number of booking requests waiting (one GET, a count only).
let pendingReply: () => Promise<Reply> = () =>
  Promise.resolve({ ok: true, status: 200, data: { pending: 2 } });
const apiJson = vi.fn((path: string, init?: { method?: string }): Promise<Reply> => {
  if (path === "/api/me/password") {
    return Promise.resolve({
      ok: true,
      status: 200,
      data: { signInMethod: passwordMethod, recentSignIn: false, recentUntil: null, minLength: 10 },
    });
  }
  if (path === "/api/reservations/pending-count") return pendingReply();
  if (path.startsWith("/api/alerts?")) return alertsReply();
  if (path.endsWith("/ack") && init?.method === "POST")
    return Promise.resolve({ ok: true, status: 200, data: { alert: {} } });
  if (path === "/api/today") return todayReply();
  if (path === "/api/dashboard") {
    return todayReply().then((reply) =>
      reply.ok && typeof reply.data === "object" && reply.data !== null && "cards" in reply.data
        ? { ...reply, data: { ...(role === "admin" ? ADMIN : OWNER), today: reply.data } }
        : reply,
    );
  }
  return Promise.resolve({
    ok: true,
    status: 200,
    data: {
      user: { id: "a0000000-0000-4000-8000-000000000001", displayName: "Utente Demo", role },
      tenant: { id: "b0000000-0000-4000-8000-000000000001", name: "Osteria Demo", isDemo: false },
      settings: ME_SETTINGS,
    },
  });
});
vi.mock("@/lib/api/client", () => ({
  apiJson: (path: string, init?: { method?: string }) => apiJson(path, init),
}));
const replace = vi.fn();
vi.mock("next/navigation", () => ({ useRouter: () => ({ replace }) }));

import HomePage from "@/app/(owner)/page";
import { resetMe } from "@/components/use-me";
import { renderDashboard } from "@/server/dashboard/render";
import { dashboardSqlSchema } from "@/server/dashboard/sql-schema";
import { adminSql, ownerSql } from "../fixtures/dashboard-sql";
import { ME_SETTINGS } from "../helpers/me-data";

const OWNER = renderDashboard(dashboardSqlSchema.parse(ownerSql()), "it", "Europe/Rome");
const ADMIN = renderDashboard(dashboardSqlSchema.parse(adminSql()), "it", "Europe/Rome");

const card = (key: string, count: number, more = false) => ({ key, count, more, href: "/x" });
const step = (key: string, done: boolean) => ({ key, done, href: `/${key.toLowerCase()}` });
const SETUP_KEYS = [
  "locations",
  "suppliers",
  "ingredients",
  "openingStock",
  "invoice",
  "staff",
  "device",
  "tables",
  "menu",
];
const setup = (...doneKeys: string[]) => SETUP_KEYS.map((key) => step(key, doneKeys.includes(key)));
const reply =
  (data: unknown): (() => Promise<Reply>) =>
  () =>
    Promise.resolve({ ok: true, status: 200, data });

const OWNER_TODAY = {
  cards: [
    card("alerts", 3),
    card("invoicesToReview", 2),
    card("payablesOverdue", 1),
    card("payablesUnpaid", 4),
    card("batchesUseBy", 1),
    card("countOpen", 1),
  ],
  setup: setup("invoice"),
};

beforeEach(() => {
  resetMe();
  apiJson.mockClear();
  replace.mockClear();
  role = "owner";
  passwordMethod = "password";
  todayReply = reply(OWNER_TODAY);
  alertsReply = reply(EMPTY_ALERTS);
  pendingReply = reply({ pending: 2 });
});
afterEach(cleanup);

const open = async (who: string) => {
  role = who;
  const view = render(createElement(HomePage));
  await screen.findByRole("heading", { name: /Utente Demo/ });
  return view;
};
const link = (name: string) => screen.getByRole("link", { name: new RegExp(`^${name}`) });

describe("Oggi with counts (owner)", () => {
  it("fetches /api/dashboard once, after /api/me, and never /api/today", async () => {
    await open("owner");
    await screen.findByText("Fatture da rivedere · 2");
    expect(apiJson.mock.calls.filter(([p]) => p === "/api/dashboard")).toHaveLength(1);
    // M25b: the owner's Home also reads the three newest open alerts.
    expect(
      apiJson.mock.calls
        .map(([p]) => p)
        .filter((p) => p !== "/api/dashboard/opens" && p !== "/api/me/password"),
    ).toEqual([
      "/api/me",
      "/api/dashboard",
      "/api/reservations/pending-count",
      "/api/alerts?filter=open&limit=5",
    ]);
    expect(apiJson.mock.calls.map(([p]) => p)).not.toContain("/api/today");
  });

  it("puts a word badge with the count on the actions that have one", async () => {
    await open("owner");
    expect(
      within(link("Carica una fattura").parentElement!).getByText("Fatture da rivedere · 2"),
    ).toBeTruthy();
    // Home «Notifiche» (founder 2026-12-03): the box carries no count badge any more; it lists the alerts themselves.
    expect(screen.queryByText(/Avvisi da vedere/)).toBeNull();
  });

  it("shows Niente da fare for a count of 0", async () => {
    todayReply = reply({
      ...OWNER_TODAY,
      cards: OWNER_TODAY.cards.map((c) => ({ ...c, count: 0 })),
    });
    await open("owner");
    await waitFor(() =>
      expect(screen.getAllByText("Niente da fare").length).toBeGreaterThanOrEqual(1),
    );
    expect(screen.queryByText(/Fatture da rivedere/)).toBeNull();
  });

  it("shows no euro sign in the to-do block, for any count (the dashboard tiles below it do show money)", async () => {
    const { container } = await open("owner");
    await screen.findByText("Fatture da rivedere · 2");
    await screen.findByTestId("dashboard-tiles");
    container.querySelector("[data-dashboard]")?.remove();
    expect(container.textContent).not.toContain("€");
  });

  it("the badges add no links: the page has the same links before and after the counts arrive", async () => {
    let release: (reply: Reply) => void = () => {};
    todayReply = () => new Promise((resolve) => (release = resolve));
    const { container } = await open("owner");
    const before = container.querySelectorAll("a").length;
    release({ ok: true, status: 200, data: OWNER_TODAY });
    await screen.findByText("Fatture da rivedere · 2");
    await screen.findByTestId("dashboard-tiles");
    container.querySelector("[data-dashboard]")?.remove();
    expect(container.querySelectorAll("a")).toHaveLength(before);
  });
});

describe("Oggi: Primi passi from the server", () => {
  it("shows Da fare and Fatto on the seven steps", async () => {
    await open("owner");
    const summary = await screen.findByText(/^Primi passi · /);
    await screen.findAllByText("Da fare");
    const list = summary.parentElement!.querySelector("ul")!;
    expect(within(list).getByRole("link", { name: /^Ubicazioni/ }).textContent).toContain(
      "Da fare",
    );
    expect(
      within(list).getByRole("link", { name: /^Carica la prima fattura/ }).textContent,
    ).toContain("Fatto");
    expect(list.querySelectorAll("a")).toHaveLength(7);
  });

  it("words the progress exactly and starts collapsed: 1 di 7 with the locations done, 0 di 7 on a fresh tenant", async () => {
    todayReply = reply({ ...OWNER_TODAY, setup: setup("locations") });
    const view = await open("owner");
    const summary = await screen.findByText("Primi passi · 1 di 7");
    expect(summary.closest("details")!.hasAttribute("open")).toBe(false);
    view.unmount();
    resetMe();
    todayReply = reply({ ...OWNER_TODAY, setup: setup() });
    await open("owner");
    expect(await screen.findByText("Primi passi · 0 di 7")).toBeTruthy();
  });

  it("a fresh owner sees Ubicazioni · Da fare, and Fatto once a location exists", async () => {
    todayReply = reply({ ...OWNER_TODAY, setup: setup() });
    const first = await open("owner");
    const row = await screen.findByRole("link", { name: /^Ubicazioni/ });
    await waitFor(() => expect(row.textContent).toContain("Da fare"));
    first.unmount();

    resetMe();
    todayReply = reply({ ...OWNER_TODAY, setup: setup("locations") });
    await open("owner");
    const again = await screen.findByRole("link", { name: /^Ubicazioni/ });
    await waitFor(() => expect(again.textContent).toContain("Fatto"));
  });

  it("hides the whole list once every step is done", async () => {
    todayReply = reply({ ...OWNER_TODAY, setup: setup(...SETUP_KEYS) });
    await open("owner");
    await screen.findByText("Fatture da rivedere · 2");
    expect(screen.queryByText(/^Primi passi · /)).toBeNull();
  });

  it("while the counts load, the list is there without any state", async () => {
    todayReply = () => new Promise(() => {});
    await open("owner");
    const summary = screen.getByText(/^Primi passi · /);
    const list = summary.closest("details")!;
    expect(list.querySelectorAll("a")).toHaveLength(7);
    // Re-pinned on purpose by the Home redesign (founder 2026-12-03): «Da fare» is now also the title of the actions panel, so the step states are looked for inside the list.
    expect(within(list as HTMLElement).queryByText("Da fare")).toBeNull();
    expect(within(list as HTMLElement).queryByText("Fatto")).toBeNull();
  });
});

describe("Oggi: roles", () => {
  // Home-menu cleanup: the admin's Fatture row left Home, so the invoices count is no longer on the admin's Home.
  it("the admin gets no alerts badge and no invoices count on Home", async () => {
    todayReply = reply({
      ...OWNER_TODAY,
      cards: OWNER_TODAY.cards.filter((c) => c.key !== "alerts"),
    });
    await open("admin");
    await screen.findByTestId("dashboard-tiles");
    expect(screen.queryByText(/Avvisi da vedere/)).toBeNull();
    expect(screen.queryByText(/Fatture da rivedere/)).toBeNull();
  });

  it("the chef sees lots, alerts and the count in progress, no first steps, no euro sign", async () => {
    todayReply = reply({
      cards: [card("alerts", 2), card("batchesUseBy", 1), card("countOpen", 1)],
      setup: null,
    });
    const { container } = await open("chef");
    expect(await screen.findByText("Lotti in scadenza · 1")).toBeTruthy();
    // M25b: "Cosa preparare" (a second link to /avvisi) is gone; the «Notifiche» box (founder 2026-12-03) has no count badge.
    expect(screen.queryByText(/Avvisi da vedere/)).toBeNull();
    expect(screen.queryByRole("link", { name: /^Cosa preparare/ })).toBeNull();
    expect(within(link("Conteggio giornaliero")).getByText("Conteggio in corso")).toBeTruthy();
    expect(screen.queryByText(/^Primi passi · /)).toBeNull();
    expect(container.textContent).not.toContain("€");
  });

  it("the waiter is sent to the tables and /api/today is never read", async () => {
    role = "waiter";
    render(createElement(HomePage));
    await waitFor(() => expect(replace).toHaveBeenCalledWith("/tavoli"));
    expect(apiJson.mock.calls.map(([p]) => p)).not.toContain("/api/today");
  });
});

describe("Oggi: when the read fails", () => {
  const failures: [string, () => Promise<Reply>][] = [
    [
      "a 500",
      () =>
        Promise.resolve({
          ok: false,
          status: 500,
          error: { code: "today_unavailable", message: "x" },
        }),
    ],
    [
      "a network failure",
      () => Promise.resolve({ ok: false, status: 0, error: { code: "network", message: "x" } }),
    ],
    ["a reply of the wrong shape", reply({ nothing: true })],
  ];

  it.each(failures)("%s: the actions stay, one alert, no badge", async (_name, fail) => {
    todayReply = fail;
    await open("owner");
    await waitFor(() => expect(screen.getAllByRole("alert")).toHaveLength(1));
    expect(screen.getByRole("alert").textContent).toContain("Il cruscotto non è disponibile.");
    expect(link("Carica una fattura").getAttribute("href")).toBe("/fatture");
    // «Notifiche» renders nothing without an open alert, so no link to /avvisi here.
    expect(screen.queryByRole("link", { name: "Vedi tutte" })).toBeNull();
    expect(screen.queryByText(/da rivedere|Avvisi da vedere|Niente da fare/)).toBeNull();
    expect(screen.getByText(/^Primi passi · /).parentElement!.querySelectorAll("a")).toHaveLength(
      7,
    );
  });

  it("the chef's failure keeps the old notice about today's numbers, and Riprova reads /api/today again", async () => {
    todayReply = () =>
      Promise.resolve({
        ok: false,
        status: 500,
        error: { code: "today_unavailable", message: "x" },
      });
    await open("chef");
    await screen.findByRole("alert");
    expect(screen.getByRole("alert").textContent).toContain("numeri di oggi");
    todayReply = reply({
      cards: [card("alerts", 2), card("batchesUseBy", 1), card("countOpen", 0)],
      setup: null,
    });
    fireEvent.click(screen.getByRole("button", { name: "Riprova" }));
    expect(await screen.findByText("Lotti in scadenza · 1")).toBeTruthy();
    expect(apiJson.mock.calls.filter(([p]) => p === "/api/today")).toHaveLength(2);
  });

  it("Riprova asks /api/dashboard again and then shows the badges", async () => {
    todayReply = () =>
      Promise.resolve({ ok: false, status: 500, error: { code: "x", message: "x" } });
    await open("owner");
    await screen.findByRole("alert");
    todayReply = reply(OWNER_TODAY);
    fireEvent.click(screen.getByRole("button", { name: "Riprova" }));
    expect(await screen.findByText("Fatture da rivedere · 2")).toBeTruthy();
    expect(screen.queryByRole("alert")).toBeNull();
  });
});

// M25b step 13 (plan §3.1.7): Home opens with the open alerts, then the tiles, then the to-dos, "Primi passi", the account card, "Esci".
describe("Home order (M25b)", () => {
  const alertItem = (n: number) => ({
    id: `a1000000-0000-4000-8000-00000000000${n}`,
    kind: "test_alert",
    severity: "info",
    entityType: "tenant",
    entityId: null,
    businessDate: "2026-10-25",
    createdAt: "2026-10-25T00:30:00.000Z",
    title: `Avviso ${n}`,
    body: `Corpo ${n}`,
    href: null,
    acknowledged: null,
  });
  const alertList = (n: number, nextCursor: string | null = null) => ({
    alerts: Array.from({ length: n }, (_, i) => alertItem(i + 1)),
    nextCursor,
    canRaiseTest: true,
  });
  const before = (a: Element, b: Element) =>
    Boolean(a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING);

  // QW4 (ADR-041): the actions come before the dashboard for owner and admin; the alert strip stays first.
  // Re-pinned on purpose by the Home redesign (founder 2026-12-03): the venue line under the greeting replaces the account card at the bottom.
  it("owner: h1 and venue, Notifiche, Carica una fattura, the last action, the dashboard, Primi passi", async () => {
    alertsReply = reply(alertList(3));
    const { container } = await open("owner");
    await screen.findByTestId("dashboard-tiles");
    await screen.findByText("Avviso 1");
    const main = container;
    const h1 = main.querySelector("h1")!;
    const strip = screen.getByRole("heading", { level: 2, name: "Notifiche" }).closest("section")!;
    const dashboard = main.querySelector("[data-dashboard]")!;
    const firstAction = screen.getByRole("link", { name: /^Carica una fattura/ });
    const lastAction = screen.getByRole("link", { name: /^Comande/ });
    const steps = screen.getByText(/^Primi passi · /);
    const venue = screen.getByTestId("role");
    const chain = [h1, venue, strip, firstAction, lastAction, dashboard, steps];
    for (let i = 0; i < chain.length - 1; i++) {
      expect(before(chain[i]!, chain[i + 1]!), `step ${i}`).toBe(true);
    }
    // "Esci" is no longer part of the page: it is in the header band (QW6).
    expect(screen.queryByRole("button", { name: "Esci" })).toBeNull();
  });

  // Re-pinned on purpose (menu drawer, founder 2026-12-03): «Personale e dispositivi» left Home; the admin's first action is Prenotazioni.
  // Re-pinned on purpose by the Home redesign (founder 2026-12-03): the venue line under the greeting replaces the account card at the bottom.
  it("admin: h1 and venue, Prenotazioni, the last action, the dashboard, Primi passi, and no Personale card", async () => {
    const { container } = await open("admin");
    await screen.findByTestId("dashboard-tiles");
    const dashboard = container.querySelector("[data-dashboard]")!;
    const firstAction = screen.getByRole("link", { name: /^Prenotazioni/ });
    expect(screen.queryByRole("link", { name: /^Personale e dispositivi/ })).toBeNull();
    const lastAction = screen.getByRole("link", { name: /^Comande/ });
    const steps = screen.getByText(/^Primi passi · /);
    const chain = [
      container.querySelector("h1")!,
      screen.getByTestId("role"),
      firstAction,
      lastAction,
      dashboard,
      steps,
    ];
    for (let i = 0; i < chain.length - 1; i++) {
      expect(before(chain[i]!, chain[i + 1]!), `step ${i}`).toBe(true);
    }
  });

  it("the chef's Home is unchanged: strip, then the actions, with no dashboard", async () => {
    alertsReply = reply(alertList(1));
    const { container } = await open("chef");
    await screen.findByText("Avviso 1");
    expect(container.querySelector("[data-dashboard]")).toBeNull();
    const strip = screen.getByRole("heading", { level: 2, name: "Notifiche" }).closest("section")!;
    expect(before(strip, screen.getByRole("link", { name: /^Nuova produzione/ }))).toBe(true);
  });

  it("owner: one /api/dashboard and one /api/alerts?filter=open&limit=5, none to /api/today", async () => {
    await open("owner");
    await screen.findByText("Fatture da rivedere · 2");
    const paths = apiJson.mock.calls.map(([p]) => p);
    expect(paths.filter((p) => p === "/api/dashboard")).toHaveLength(1);
    expect(paths.filter((p) => p === "/api/alerts?filter=open&limit=5")).toHaveLength(1);
    expect(paths).not.toContain("/api/today");
  });

  // Re-pinned on purpose by the Home redesign (founder 2026-12-03): the admin gets the Notifiche box too (was: zero /api/alerts, no box).
  it("admin: one /api/dashboard and one /api/alerts?filter=open&limit=5, and the Notifiche box", async () => {
    alertsReply = reply(alertList(2));
    await open("admin");
    await screen.findByTestId("dashboard-tiles");
    await screen.findByText("Avviso 2");
    const paths = apiJson.mock.calls.map(([p]) => p);
    expect(paths.filter((p) => p === "/api/dashboard")).toHaveLength(1);
    expect(paths.filter((p) => p === "/api/alerts?filter=open&limit=5")).toHaveLength(1);
    expect(screen.getByRole("heading", { level: 2, name: "Notifiche" })).toBeTruthy();
  });

  it("the Notifiche box shows an icon per alert kind", async () => {
    alertsReply = reply({
      alerts: [
        { ...alertItem(1), kind: "payable_due_today" },
        { ...alertItem(2), kind: "raw_lot_expiring" },
      ],
      nextCursor: null,
      canRaiseTest: true,
    });
    await open("owner");
    await screen.findByText("Avviso 2");
    const strip = screen.getByRole("heading", { level: 2, name: "Notifiche" }).closest("section")!;
    expect(
      [...strip.querySelectorAll("li svg")].map((svg) => svg.getAttribute("data-icon")),
    ).toEqual(["euro", "clock"]);
  });

  it("chef: one /api/today and one alerts read, no tiles, no euro sign", async () => {
    todayReply = reply({ cards: [card("alerts", 2)], setup: null });
    alertsReply = reply(alertList(2));
    const { container } = await open("chef");
    await screen.findByText("Avviso 2");
    const paths = apiJson.mock.calls.map(([p]) => p);
    expect(paths.filter((p) => p === "/api/today")).toHaveLength(1);
    expect(paths.filter((p) => p === "/api/alerts?filter=open&limit=5")).toHaveLength(1);
    expect(paths).not.toContain("/api/dashboard");
    expect(screen.queryByTestId("dashboard-tiles")).toBeNull();
    expect(container.textContent).not.toContain("€");
  });

  it("waiter: no request beyond /api/me", async () => {
    role = "waiter";
    render(createElement(HomePage));
    await waitFor(() => expect(replace).toHaveBeenCalledWith("/tavoli"));
    expect(apiJson.mock.calls.map(([p]) => p)).toEqual(["/api/me"]);
  });

  it("strip: three alerts give three rows and Vedi tutte to /avvisi", async () => {
    alertsReply = reply(alertList(3));
    await open("owner");
    await screen.findByText("Avviso 3");
    const strip = screen.getByRole("heading", { level: 2, name: "Notifiche" }).closest("section")!;
    expect(strip.querySelectorAll("li")).toHaveLength(3);
    expect(within(strip).getByRole("link", { name: "Vedi tutte" }).getAttribute("href")).toBe(
      "/avvisi",
    );
  });

  it("strip: no open alert renders no Notifiche box at all (no empty state)", async () => {
    await open("owner");
    await screen.findByTestId("dashboard-tiles");
    await waitFor(() =>
      expect(apiJson.mock.calls.map(([p]) => p)).toContain("/api/alerts?filter=open&limit=5"),
    );
    expect(screen.queryByRole("heading", { level: 2, name: "Notifiche" })).toBeNull();
    expect(screen.queryByText("Nessun avviso da vedere.")).toBeNull();
    expect(screen.queryByRole("link", { name: "Vedi tutte" })).toBeNull();
  });

  it("strip: Ho visto posts the acknowledgement, then reads the alerts and the counts again", async () => {
    alertsReply = reply(alertList(3));
    await open("owner");
    await screen.findByText("Avviso 1");
    const dashboardBefore = apiJson.mock.calls.filter(([p]) => p === "/api/dashboard").length;
    fireEvent.click(screen.getAllByRole("button", { name: "Ho visto" })[0]!);
    await waitFor(() =>
      expect(
        apiJson.mock.calls.filter(([p]) => p === "/api/alerts?filter=open&limit=5"),
      ).toHaveLength(2),
    );
    const acks = apiJson.mock.calls.filter(([p]) => p.endsWith("/ack"));
    expect(acks).toHaveLength(1);
    expect(acks[0]![0]).toBe("/api/alerts/a1000000-0000-4000-8000-000000000001/ack");
    await waitFor(() =>
      expect(apiJson.mock.calls.filter(([p]) => p === "/api/dashboard")).toHaveLength(
        dashboardBefore + 1,
      ),
    );
  });

  it("strip: an alerts failure is one alert in the strip while the tiles still render", async () => {
    alertsReply = () =>
      Promise.resolve({ ok: false, status: 500, error: { code: "x", message: "x" } });
    await open("owner");
    await screen.findByTestId("dashboard-tiles");
    await waitFor(() => expect(screen.getAllByRole("alert")).toHaveLength(1));
    const strip = screen.getByRole("heading", { level: 2, name: "Notifiche" }).closest("section")!;
    expect(within(strip).getByRole("alert").textContent).toBe("Gli avvisi non sono disponibili.");
  });

  it("strip: a reply of the wrong shape is the same error", async () => {
    alertsReply = reply({ nothing: true });
    await open("owner");
    await waitFor(() => expect(screen.getAllByRole("alert")).toHaveLength(1));
  });
});

// Re-pinned on purpose by the Home redesign (founder 2026-12-03): the account card is gone; «Imposta o cambia password» is in the ☰ drawer and the laptop sidebar (tests/components/app-shell.test.ts).
describe("the password link left Home", () => {
  it.each(["owner", "admin", "chef"])(
    "the %s's Home shows no password link and never asks the status",
    async (who) => {
      await open(who);
      await waitFor(() => expect(apiJson.mock.calls.length).toBeGreaterThan(1));
      expect(apiJson.mock.calls.map(([path]) => path)).not.toContain("/api/me/password");
      expect(screen.queryByRole("link", { name: /password/i })).toBeNull();
    },
  );
});

// QW3 (docs/plans/2026-11-13-ux-quick-wins.md): "Prenotazioni da confermare · n" on the Home of the owner and the admin.
describe("Home: booking requests (QW3)", () => {
  const paths = () => apiJson.mock.calls.map(([p]) => p);

  it.each(["owner", "admin"])(
    "the %s reads the count once and sees it on the Prenotazioni row",
    async (who) => {
      await open(who);
      const row = link("Prenotazioni");
      expect(row.getAttribute("href")).toBe("/prenotazioni?filter=da-confermare");
      // The admin's primary action is the bookings (menu drawer, founder 2026-12-03): its badge sits next to the link, not inside it.
      const holder = who === "admin" ? row.parentElement! : row;
      expect(await within(holder).findByText("Prenotazioni da confermare · 2")).toBeTruthy();
      expect(paths().filter((p) => p === "/api/reservations/pending-count")).toHaveLength(1);
    },
  );

  it("says Niente da fare when no request waits", async () => {
    pendingReply = reply({ pending: 0 });
    await open("owner");
    const row = link("Prenotazioni");
    await waitFor(() => expect(within(row).getByText("Niente da fare")).toBeTruthy());
  });

  it("the chef never reads the count and has no Prenotazioni row", async () => {
    await open("chef");
    await screen.findByText("Lotti in scadenza · 1");
    expect(paths()).not.toContain("/api/reservations/pending-count");
    expect(screen.queryByRole("link", { name: /^Prenotazioni/ })).toBeNull();
  });

  it("with an error the row stays, without a badge, and the rest of Home is there", async () => {
    pendingReply = () =>
      Promise.resolve({ ok: false, status: 500, error: { code: "internal", message: "x" } });
    await open("owner");
    await screen.findByText("Fatture da rivedere · 2");
    const row = link("Prenotazioni");
    expect(row.textContent).not.toMatch(/da confermare ·|Niente da fare/);
  });

  it("shows a count only: no customer name, phone or e-mail on the row", async () => {
    await open("owner");
    const row = link("Prenotazioni");
    await within(row).findByText("Prenotazioni da confermare · 2");
    expect(row.textContent).not.toMatch(/@|\+39|Cliente/);
  });
});
