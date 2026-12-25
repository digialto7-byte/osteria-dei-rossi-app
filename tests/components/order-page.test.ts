// @vitest-environment jsdom
import { createElement, type ReactNode } from "react";
import {
  act,
  cleanup,
  createEvent,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { resetMe } from "@/components/use-me";
import type { ServiceMenu } from "@/server/menu/output";
import type { OrderView } from "@/server/orders/output";
import { MENU, PASTA_ITEM, SOUP_ITEM, STEAK_ITEM, STEW_ITEM } from "../helpers/order-components";
import { LINE_SOUP, LINE_STEAK, LINE_STEW, OIDS, ORDER_VIEW, STEW } from "../helpers/orders-data";
import { BILL, BILL_BY_COVERS, BILL_BY_ITEMS, BILL_CLOSED, TOKEN } from "../helpers/bill-data";
import { assignLine, initialSplitForm, splitBodyFrom } from "@/lib/bill/split-form";
import { bridge, startRuntime, stopRuntime } from "../helpers/sync-runtime";
import { addDraft, DEMO, DUE, openDraft } from "../helpers/sync-data";

// The Comanda page after M20 (plan step 20): the page READS /api/menu and /api/table-sessions/:id/lines and WRITES only into the outbox. Here
// apiJson answers the reads and records every call, a real runtime (memory outbox, the real queue and overlay) stands behind the
// `@/pwa/use-outbox` hooks, and nothing is ever sent.
type Init = { method?: string; body?: unknown } | undefined;
type Result =
  | { ok: true; status: number; data: unknown; cachedAt?: string }
  | { ok: false; status: number; error: { code: string; message: string; details?: unknown } };

let menuReply: Result;
/** When set, the menu read waits for it (a menu still loading). */
let menuHold: Promise<Result> | null;
let viewReply: Result;
/** The bill replies by path (M21): `/bill`, `/bill?parts=n`, `/bill/split` and `/close`. */
let billReply: (path: string, init: Init) => Result;
/** What `PATCH /api/table-sessions/:id` answers (the header's "Conto richiesto" and "Modifica coperti", P2b-4). */
let patchReply: Result;
let query = "";
/** When set, /api/me answers this instead of the waiter with settings (SP1 step 10). */
let meReply: Promise<Result> | null = null;
const calls: Array<{ path: string; init: Init }> = [];
const ok = (data: unknown, cachedAt?: string): Result => ({
  ok: true,
  status: 200,
  data,
  ...(cachedAt ? { cachedAt } : {}),
});
const apiJson = vi.fn((path: string, init?: Init): Promise<Result> => {
  calls.push({ path, init });
  if (path === "/api/me" && meReply !== null) return meReply;
  if (path === "/api/me") {
    return Promise.resolve(
      ok({
        user: { id: DEMO.id, displayName: DEMO.displayName, role: "waiter" },
        tenant: { id: "b0000000-0000-4000-8000-000000000001", name: "Osteria Demo" },
        settings: ME_SETTINGS,
      }),
    );
  }
  if (path === "/api/menu") return menuHold ?? Promise.resolve(menuReply);
  if (path === `/api/table-sessions/${OIDS.session}/lines`) return Promise.resolve(viewReply);
  if (path === `/api/table-sessions/${OIDS.session}` && init?.method === "PATCH") {
    return Promise.resolve(patchReply);
  }
  if (
    path.startsWith(`/api/table-sessions/${OIDS.session}/bill`) ||
    path === `/api/table-sessions/${OIDS.session}/close`
  ) {
    return Promise.resolve(billReply(path, init));
  }
  return Promise.resolve({ ok: false, status: 404, error: { code: "not_found", message: "x" } });
});
vi.mock("@/lib/api/client", async () => ({
  ...(await vi.importActual<typeof import("@/lib/api/client")>("@/lib/api/client")),
  apiJson: (path: string, init?: Init) => apiJson(path, init),
}));
const push = vi.fn();
vi.mock("next/navigation", () => ({
  useSearchParams: () => new URLSearchParams(`s=${OIDS.session}${query}`),
  useRouter: () => ({ push }),
}));
// A plain anchor: the click is the browser's own, so "navigates at once" is "the click was not stopped" (QW12).
vi.mock("next/link", () => ({
  default: ({ href, children, ...rest }: { href: string; children?: ReactNode }) =>
    createElement("a", { href, ...rest }, children),
}));
vi.mock("@/components/forget-user", () => ({ forgetUser: () => undefined }));
vi.mock("@/pwa/use-outbox", async () => (await import("../helpers/sync-runtime")).useOutboxMock());

import OrderPage from "@/app/(owner)/tavoli/comanda/page";
import { LeaveGuardProvider } from "@/components/nav/leave-guard";
import { AppShellView } from "@/app/(owner)/app-shell";
import { ME_SETTINGS } from "../helpers/me-data";

beforeEach(async () => {
  resetMe();
  window.localStorage.clear();
  menuReply = ok(MENU);
  menuHold = null;
  viewReply = ok(ORDER_VIEW);
  billReply = () => ok(BILL_HERE);
  patchReply = ok({});
  query = "";
  meReply = null;
  calls.length = 0;
  apiJson.mockClear();
  push.mockClear();
  await startRuntime();
});
afterEach(() => {
  cleanup();
  stopRuntime();
  vi.useRealTimers();
});

// The M21 fixtures, on this page's session (the order view's covers are 4).
const BILL_HERE = { ...BILL, sessionId: OIDS.session, covers: 4 };
const BILL_PATH = `/api/table-sessions/${OIDS.session}/bill`;
const CLOSE_PATH = `/api/table-sessions/${OIDS.session}/close`;
const SPLIT_PATH = `${BILL_PATH}/split`;
const writes = () => calls.filter((c) => c.init?.method);
const reads = (path: string) => calls.filter((c) => c.path === path && !c.init?.method);
const LINES = `/api/table-sessions/${OIDS.session}/lines`;
const pending = () => bridge.runtime!.outbox.pending();
const item = (id: string) =>
  document.querySelector(`[data-menu-item-id="${id}"]:not([data-pinned])`) as HTMLElement;
const row = (id: string) => document.querySelector(`[data-line-id="${id}"]`) as HTMLElement;
const open = async () => {
  render(createElement(OrderPage));
  await screen.findByRole("heading", { name: "Tavolo 1 (demo)" });
  await waitFor(() => expect(item(SOUP_ITEM.id)).not.toBeNull());
};
const queued = async (n: number) => {
  await waitFor(async () => expect(await pending()).toHaveLength(n));
  return pending();
};

describe("Comanda page: reading", () => {
  it("follows the device's high contrast on its [data-sala] root, with no toggle of its own", async () => {
    window.localStorage.setItem("kitchen.contrast", "high");
    await open();
    await waitFor(() =>
      expect(document.querySelector("[data-sala]")?.getAttribute("data-contrast")).toBe("high"),
    );
    expect(screen.queryByRole("button", { name: "Alto contrasto" })).toBeNull();
  });

  it("reads the menu and the order once each and shows the table, the covers and the status", async () => {
    await open();
    expect(reads("/api/menu")).toHaveLength(1);
    expect(reads(LINES)).toHaveLength(1);
    expect(screen.getByText(/^4 coperti · /)).toBeTruthy();
    expect(screen.getByText("Aperto")).toBeTruthy();
    expect(screen.getByRole("link", { name: "← Tavoli" }).getAttribute("href")).toBe("/tavoli");
  });

  it("the waiter's markup has no cost, margin, GP or food cost", async () => {
    await open();
    expect(document.body.textContent).not.toMatch(/Costo|Margine|Food cost|\bGP\b/);
  });

  it("starts on the first course, with the pinned strip before the menu", async () => {
    await open();
    expect(screen.getByRole("tab", { name: /^Antipasti/ }).getAttribute("aria-selected")).toBe(
      "true",
    );
    const first = document.querySelector("[data-menu-item-id]") as HTMLElement;
    expect(first.getAttribute("data-pinned")).toBe("true");
    expect(first.getAttribute("data-menu-item-id")).toBe(OIDS.item3);
  });

  it("counts the order's lines on the tabs and on the bar", async () => {
    await open();
    expect(screen.getByRole("tab", { name: "Primi · 1" })).toBeTruthy();
    expect(screen.getByRole("tab", { name: "Secondi · 1" })).toBeTruthy();
    expect(screen.getByRole("button", { name: "Comanda · 2 righe · 1 da inviare" })).toBeTruthy();
  });

  it("the chef (403) sees one message and no menu, and no euro sign in it", async () => {
    const denied: Result = { ok: false, status: 403, error: { code: "forbidden", message: "no" } };
    menuReply = denied;
    viewReply = denied;
    render(createElement(OrderPage));
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toBe("La comanda non è disponibile per il tuo ruolo.");
    expect(alert.textContent).not.toContain("€");
    expect(document.querySelector("[data-menu-item-id]")).toBeNull();
  });

  it("an unknown session (and nothing queued for it) says so", async () => {
    viewReply = {
      ok: false,
      status: 404,
      error: { code: "not_found", message: "Sessione non trovata." },
    };
    render(createElement(OrderPage));
    expect((await screen.findByRole("alert")).textContent).toBe("Sessione non trovata.");
  });

  it("a closed table says so and offers no menu", async () => {
    const closed: OrderView = {
      ...ORDER_VIEW,
      session: { ...ORDER_VIEW.session, closed: true, status: "closed" },
    };
    viewReply = ok(closed);
    render(createElement(OrderPage));
    await screen.findByRole("heading", { name: "Tavolo 1 (demo)" });
    expect(await screen.findByText("Il tavolo è stato chiuso.")).toBeTruthy();
    expect(document.querySelector("[data-menu-item-id]")).toBeNull();
  });

  it("an open comanda shows no stray code text around the tabs and the menu", async () => {
    await open();
    expect(document.body.textContent).not.toMatch(/session\.closed|&&/);
  });

  it("a closed table on the Comanda tab has no course tabs, pinned strip or menu", async () => {
    viewReply = ok({
      ...ORDER_VIEW,
      session: { ...ORDER_VIEW.session, closed: true, status: "closed" },
    });
    render(createElement(OrderPage));
    await screen.findByRole("heading", { name: "Tavolo 1 (demo)" });
    fireEvent.click(await screen.findByRole("tab", { name: "Comanda" }));
    expect(screen.getByRole("tab", { name: "Comanda" }).getAttribute("aria-selected")).toBe("true");
    expect(document.querySelector("[data-menu-item-id]")).toBeNull();
    expect(screen.queryByRole("tab", { name: /^Antipasti/ })).toBeNull();
    expect(screen.queryByRole("region", { name: "Da proporre" })).toBeNull();
    expect(document.body.textContent).not.toMatch(/session\.closed|&&/);
  });

  it("the header's meta line reads the opener and the coperto from the order (P2b-10)", async () => {
    await open();
    expect(screen.getByText(/^4 coperti · /).textContent!.replace(/\u00a0/g, " ")).toBe(
      "4 coperti · Cameriere Demo · 20:14 · Coperto 10,00 €",
    );
  });

  it("a cached reply from before those fields shows the covers only, with no placeholder", async () => {
    const { openedBy: _a, openedAt: _b, openedToday: _c, coperto: _d, ...old } = ORDER_VIEW.session;
    viewReply = ok({ ...ORDER_VIEW, session: old } as unknown as OrderView);
    await open();
    expect(screen.getByText("4 coperti").textContent).toBe("4 coperti");
    expect(document.body.textContent).not.toMatch(/Cameriere Demo ·|Coperto \d|undefined|null/);
  });

  it("reads the menu and the order again when the page becomes visible", async () => {
    await open();
    await act(async () => {
      document.dispatchEvent(new Event("visibilitychange"));
    });
    await waitFor(() => expect(reads("/api/menu")).toHaveLength(2));
    expect(reads(LINES)).toHaveLength(2);
  });

  it("a menu that changed shows the dish greyed after the next read", async () => {
    await open();
    const out: ServiceMenu = {
      ...MENU,
      categories: MENU.categories.map((c) => ({
        ...c,
        items: c.items.map((i) =>
          i.id === STEW_ITEM.id
            ? {
                ...i,
                available: false,
                unavailableReason: "no_portions" as const,
                portionsLeft: 0,
                lowStock: false,
              }
            : i,
        ),
      })),
    };
    menuReply = ok(out);
    await act(async () => {
      document.dispatchEvent(new Event("visibilitychange"));
    });
    fireEvent.click(screen.getByRole("tab", { name: /^Secondi/ }));
    await waitFor(() => expect(item(STEW_ITEM.id).getAttribute("aria-disabled")).toBe("true"));
  });

  it("reads the order again as soon as queued operations leave the outbox (the server has them)", async () => {
    await open();
    const op = await bridge.runtime!.outbox.enqueue(addDraft(9));
    await waitFor(() => expect(bridge.runtime!.getSnapshot().pending).toBe(1));
    const before = reads(LINES).length;
    await bridge.runtime!.outbox.settle([{ opId: op.opId, status: "applied", settledAt: 1 }]);
    await waitFor(() => expect(reads(LINES).length).toBe(before + 1));
  });
});

describe("Comanda page: an operation the server took, before the order is read again", () => {
  const NEW_LINE = {
    ...LINE_STEW,
    id: addDraft(9).scope.lineId!,
    updatedAt: "2026-11-02T19:40:00+00:00",
  };
  const failed: Result = {
    ok: false,
    status: 0,
    error: { code: "network", message: "Nessuna rete" },
  };
  const unread = async () =>
    (await bridge.runtime!.outbox.outcomes()).filter((o) => o.unread !== undefined).length;
  const settleAdd = async () => {
    const op = await bridge.runtime!.outbox.enqueue(addDraft(9));
    await waitFor(() => expect(row(NEW_LINE.id).textContent).toContain("In coda"));
    await bridge.runtime!.outbox.settle([
      { opId: op.opId, status: "applied", settledAt: 1, unread: { lines: [NEW_LINE] } },
    ]);
    await waitFor(() => expect(row(NEW_LINE.id)?.textContent ?? "").not.toContain("In coda"));
  };
  const readAgain = async () => {
    const before = reads(LINES).length;
    await act(async () => {
      document.dispatchEvent(new Event("visibilitychange"));
    });
    await waitFor(() => expect(reads(LINES).length).toBe(before + 1));
  };

  it("stays while the read fails or is the worker's older copy, and gives way to the next live read", async () => {
    await open();
    viewReply = failed;
    await settleAdd();
    expect(row(NEW_LINE.id)).not.toBeNull();

    viewReply = ok(ORDER_VIEW, "2026-11-02T19:39:00.000Z");
    await readAgain();
    expect(row(NEW_LINE.id)).not.toBeNull();
    expect(await unread()).toBe(1);

    // A colleague removed it meanwhile: the live view is without it, and the kept answer does not bring it back.
    viewReply = ok(ORDER_VIEW);
    await readAgain();
    await waitFor(() => expect(row(NEW_LINE.id)).toBeNull());
    await waitFor(async () => expect(await unread()).toBe(0));
  });

  it("effects that show up after the first read (the queue opened late) cause exactly one more read", async () => {
    await open();
    const { outbox } = bridge.runtime!;
    vi.spyOn(outbox, "pending").mockResolvedValue([]); // the operation left the outbox before this page saw it
    const before = reads(LINES).length;
    const op = await outbox.enqueue(addDraft(9));
    await act(async () => {
      await outbox.settle([
        { opId: op.opId, status: "applied", settledAt: 1, unread: { lines: [NEW_LINE] } },
      ]);
    });
    await waitFor(async () => expect(await unread()).toBe(0));
    expect(reads(LINES)).toHaveLength(before + 1);
  });

  it("a live view is shown as it is even when the kept answer cannot be dropped from the phone", async () => {
    await open();
    viewReply = failed;
    await settleAdd();
    vi.spyOn(bridge.runtime!.outbox, "markRead").mockRejectedValue(new Error("storage"));
    viewReply = ok(ORDER_VIEW);
    await readAgain();
    await waitFor(() => expect(row(NEW_LINE.id)).toBeNull());
    expect(await unread()).toBe(1);
  });

  it("a table the server opened whose order cannot be read says why, next to what the phone knows", async () => {
    viewReply = {
      ok: false,
      status: 500,
      error: { code: "internal", message: "Errore del server" },
    };
    const { outbox } = bridge.runtime!;
    const op = await outbox.enqueue(openDraft(1));
    const session = {
      id: OIDS.session,
      tableId: OIDS.table,
      tableName: "Tavolo 1 (demo)",
      covers: 2,
      openedAt: "2026-11-02T19:14:00+00:00",
      businessDate: "2026-11-02",
      waiter: DEMO,
      billRequested: false,
      coperto: null,
    };
    await outbox.settle([
      { opId: op.opId, status: "applied", settledAt: 1, unread: { lines: [], session } },
    ]);
    await open();
    expect((await screen.findByRole("alert")).textContent).toBe("Errore del server");
  });

  it("right after an applied send nothing is left to send, so the bar offers no Invia", async () => {
    await open();
    expect(screen.getByRole("button", { name: "Comanda · 2 righe · 1 da inviare" })).toBeTruthy();
    viewReply = failed;
    const op = await bridge.runtime!.outbox.enqueue({
      ...addDraft(3),
      kind: "fire",
      payload: { sessionId: OIDS.session, lineIds: [LINE_STEW.id] },
      scope: { sessionId: OIDS.session },
    });
    await waitFor(() => expect(bridge.runtime!.getSnapshot().pending).toBe(1));
    const fired = { ...LINE_STEW, state: "fired" as const };
    await act(async () => {
      await bridge.runtime!.outbox.settle([
        { opId: op.opId, status: "applied", settledAt: 1, unread: { lines: [fired] } },
      ]);
    });
    await waitFor(() => expect(bridge.runtime!.getSnapshot().pending).toBe(0));
    expect(await screen.findByRole("button", { name: "Comanda · 2 righe" })).toBeTruthy();
    expect(screen.queryByRole("button", { name: /^Invia secondi/ })).toBeNull();
  });
});

describe("Comanda page: a dish sold by weight (P2-0b)", () => {
  const plain = (text: string | null) => (text ?? "").replaceAll("\u00a0", " ");
  const WEIGHT_MENU = (weightMaxG = 3000): ServiceMenu => ({
    ...MENU,
    weightMaxG,
    categories: MENU.categories.map((c) =>
      c.name === "Secondi" ? { ...c, items: [...c.items, STEAK_ITEM] } : c,
    ),
  });
  const tapSteak = async (weightMaxG = 3000) => {
    menuReply = ok(WEIGHT_MENU(weightMaxG));
    await open();
    fireEvent.click(screen.getByRole("tab", { name: /^Secondi/ }));
    fireEvent.click(item(STEAK_ITEM.id));
  };
  const typeWeight = (value: string) =>
    fireEvent.change(screen.getByLabelText(/^Peso \(g\)/), { target: { value } });

  it("the tile shows the price per 100 g and 'Restano circa 1,4 kg'", async () => {
    menuReply = ok(WEIGHT_MENU());
    await open();
    fireEvent.click(screen.getByRole("tab", { name: /^Secondi/ }));
    const text = plain(item(STEAK_ITEM.id).textContent);
    expect(text).toContain("4,25 € / 100 g");
    expect(text).toContain("Restano circa 1,4 kg");
  });

  it("a tap opens the weight sheet and adds nothing; a portion dish still adds in one tap", async () => {
    await tapSteak();
    expect(screen.getByRole("dialog", { name: /Bistecca a peso/ })).toBeTruthy();
    expect(await pending()).toHaveLength(0);
    fireEvent.click(screen.getByRole("button", { name: "Annulla" }));
    fireEvent.click(item(STEW_ITEM.id));
    expect(await queued(1)).toHaveLength(1);
  });

  it("Aggiungi queues one add_line with weightG and no qty, labelled with the weight and the price per 100 g", async () => {
    await tapSteak();
    typeWeight("1190");
    fireEvent.click(screen.getByRole("button", { name: "Aggiungi" }));
    const [op] = await queued(1);
    expect(op).toMatchObject({
      kind: "add_line",
      payload: {
        sessionId: OIDS.session,
        menuItemId: STEAK_ITEM.id,
        course: "secondi",
        weightG: 1190,
      },
      label: { dishName: STEAK_ITEM.name, weightG: 1190, pricePer100g: 4.25 },
    });
    expect("qty" in op!.payload).toBe(false);
    expect("unitPrice" in op!.label).toBe(false);
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(writes()).toHaveLength(0);
  });

  it("the queued line shows its weight and price per 100 g, 'In coda' and no amount", async () => {
    await tapSteak();
    typeWeight("1190");
    fireEvent.click(screen.getByRole("button", { name: "Aggiungi" }));
    const [op] = await queued(1);
    const line = await waitFor(() => {
      const found = row((op!.payload as { lineId: string }).lineId);
      expect(found).not.toBeNull();
      return found;
    });
    const text = plain(line.textContent);
    expect(text).toContain("1,19 kg · 4,25 € / 100 g");
    expect(text).toContain("In coda");
    expect(text).not.toContain("Importo");
  });

  it("asks 'Confermi 1.200 g?' from 3 times the reference portion, and adds only after Conferma", async () => {
    await tapSteak();
    typeWeight("1200");
    fireEvent.click(screen.getByRole("button", { name: "Aggiungi" }));
    expect(plain(screen.getByText(/Confermi/).textContent)).toBe("Confermi 1.200 g?");
    expect(await pending()).toHaveLength(0);
    fireEvent.click(screen.getByRole("button", { name: "Conferma" }));
    const [op] = await queued(1);
    expect((op!.payload as { weightG: number }).weightG).toBe(1200);
  });

  it("the sheet's maximum is the menu's weightMaxG: 3 500 g needs 4 000", async () => {
    await tapSteak(3000);
    typeWeight("3500");
    expect((screen.getByRole("button", { name: "Aggiungi" }) as HTMLButtonElement).disabled).toBe(
      true,
    );
    cleanup();
    await tapSteak(4000);
    typeWeight("3500");
    expect((screen.getByRole("button", { name: "Aggiungi" }) as HTMLButtonElement).disabled).toBe(
      false,
    );
  });

  it("a weighted draft of the server shows its amount from the reply, and its editor queues only weightG", async () => {
    menuReply = ok(WEIGHT_MENU());
    viewReply = ok({ ...ORDER_VIEW, lines: [...ORDER_VIEW.lines, LINE_STEAK] });
    await open();
    const line = row(LINE_STEAK.id);
    const text = plain(line.textContent);
    expect(text).toContain("1,23 kg · 4,25 € / 100 g");
    expect(text).toContain("Importo 52,28 €");
    fireEvent.click(within(line).getByRole("button", { name: /^Modifica Bistecca/ }));
    expect(screen.queryByRole("button", { name: "Più una porzione" })).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: /^Cambia il peso/ }));
    typeWeight("1300");
    fireEvent.click(screen.getByRole("button", { name: "Salva" }));
    const [op] = await queued(1);
    expect(op).toMatchObject({
      kind: "edit_line",
      payload: { lineId: LINE_STEAK.id, weightG: 1300 },
    });
  });

  it("no cost, margin or VAT word reaches the waiter's markup", async () => {
    await tapSteak();
    typeWeight("1200");
    expect(document.body.textContent).not.toMatch(/Costo|Margine|Food cost|\bGP\b|IVA/);
  });
});

describe("Comanda page: writing goes into the outbox, never to the endpoints", () => {
  it("a tap on a dish enqueues one add_line (fresh line id, stamp, dish and price) and shows 'In coda' at once", async () => {
    await open();
    fireEvent.click(screen.getByRole("tab", { name: /^Primi/ }));
    fireEvent.click(item(SOUP_ITEM.id));
    const [op] = await queued(1);
    expect(op).toMatchObject({
      kind: "add_line",
      userId: DEMO.id,
      payload: {
        sessionId: OIDS.session,
        lineId: expect.stringMatching(/^[0-9a-f-]{36}$/),
        menuItemId: SOUP_ITEM.id,
        course: "primi",
      },
      label: { tableName: "Tavolo 1 (demo)", dishName: SOUP_ITEM.name, unitPrice: 9 },
    });
    expect(op!.clientTs).toMatch(/Z$/);
    const line = await waitFor(() => {
      const found = row((op!.payload as { lineId: string }).lineId);
      expect(found).not.toBeNull();
      return found;
    });
    expect(within(line).getByText("In coda")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Comanda · 3 righe · 2 da inviare" })).toBeTruthy();
    expect(writes()).toHaveLength(0);
  });

  it("an unavailable dish adds nothing", async () => {
    await open();
    fireEvent.click(screen.getByRole("tab", { name: /^Primi/ }));
    fireEvent.click(item(PASTA_ITEM.id));
    expect(await pending()).toHaveLength(0);
  });

  it("two taps are two lines with two ids", async () => {
    await open();
    fireEvent.click(screen.getByRole("tab", { name: /^Primi/ }));
    fireEvent.click(item(SOUP_ITEM.id));
    fireEvent.click(item(SOUP_ITEM.id));
    const ops = await queued(2);
    const ids = ops.map((op) => (op.payload as { lineId: string }).lineId);
    expect(new Set(ids).size).toBe(2);
    expect(ops.map((op) => op.seq)).toEqual([1, 2]);
  });

  describe("'Scarta' and 'Rimuovi' on a queued add", () => {
    async function tapSoup() {
      await open();
      fireEvent.click(screen.getByRole("tab", { name: /^Primi/ }));
      fireEvent.click(item(SOUP_ITEM.id));
      const [op] = await queued(1);
      await waitFor(() => expect(row((op!.payload as { lineId: string }).lineId)).not.toBeNull());
      return op!;
    }

    it("'Scarta' on an add that was never sent deletes it from the outbox; the sheet loses the line; nothing is queued instead", async () => {
      const op = await tapSoup();
      fireEvent.click(screen.getByRole("button", { name: "Scarta" }));
      await waitFor(async () => expect(await pending()).toHaveLength(0));
      expect(row((op.payload as { lineId: string }).lineId)).toBeNull();
      expect(await bridge.runtime!.outbox.outcomes()).toEqual([]);
    });

    it("'Scarta' on an add that was already tried queues a removal after it (the add replays, then voids)", async () => {
      const op = await tapSoup();
      await bridge.runtime!.outbox.markAttempt(op.opId, 5_000);
      fireEvent.click(await screen.findByRole("button", { name: "Scarta" }));
      const after = await queued(2);
      expect(after.map((o) => o.kind)).toEqual(["add_line", "remove_line"]);
      expect(after[1]!.payload).toEqual({ lineId: (op.payload as { lineId: string }).lineId });
    });

    it("'Rimuovi' in the editor of a queued add throws it away as well", async () => {
      const op = await tapSoup();
      fireEvent.click(
        within(row((op.payload as { lineId: string }).lineId)).getByRole("button", {
          name: /^Modifica/,
        }),
      );
      fireEvent.click(screen.getByRole("button", { name: "Rimuovi" }));
      await waitFor(async () => expect(await pending()).toHaveLength(0));
      expect(row((op.payload as { lineId: string }).lineId)).toBeNull();
    });
  });

  describe("editing a line", () => {
    const edit = async () => {
      await open();
      fireEvent.click(screen.getByRole("button", { name: /^Modifica 2 × Spezzatino/ }));
    };

    it("a change enqueues one edit_line with only that field, stamped after the line's own, and the line says 'In coda'", async () => {
      await edit();
      fireEvent.click(screen.getByRole("button", { name: "Più una porzione" }));
      const [op] = await queued(1);
      expect(op).toMatchObject({
        kind: "edit_line",
        payload: { lineId: OIDS.line1, qty: 3 },
        scope: { sessionId: OIDS.session, lineId: OIDS.line1 },
      });
      expect(Date.parse(op!.clientTs)).toBeGreaterThan(Date.parse(LINE_STEW.clientUpdatedAt));
      await waitFor(() =>
        expect(within(row(OIDS.line1)).getByText("3 × Spezzatino con polenta (demo)")).toBeTruthy(),
      );
      expect(within(row(OIDS.line1)).getByText("In coda")).toBeTruthy();
      expect(writes()).toHaveLength(0);
    });

    it("a second change is stamped after the first one's stamp", async () => {
      await edit();
      fireEvent.click(screen.getByRole("button", { name: "Più una porzione" }));
      await queued(1);
      await waitFor(() =>
        expect(screen.getByRole("button", { name: "Più una porzione" })).toBeTruthy(),
      );
      fireEvent.click(screen.getByRole("button", { name: "Più una porzione" }));
      const ops = await queued(2);
      expect(Date.parse(ops[1]!.clientTs)).toBeGreaterThan(Date.parse(ops[0]!.clientTs));
      expect(ops[1]!.payload).toEqual({ lineId: OIDS.line1, qty: 4 });
    });

    it("moving to another course sends the course", async () => {
      await edit();
      fireEvent.change(screen.getByRole("combobox", { name: /^Portata/ }), {
        target: { value: "dolci" },
      });
      const [op] = await queued(1);
      expect(op!.payload).toEqual({ lineId: OIDS.line1, course: "dolci" });
      await waitFor(() => expect(screen.getByRole("tab", { name: "Dolci · 1" })).toBeTruthy());
    });

    it("a note unchanged queues nothing", async () => {
      await edit();
      fireEvent.blur(screen.getByRole("textbox", { name: /^Nota/ }));
      expect(await pending()).toHaveLength(0);
    });

    it("Rimuovi on a line the server holds queues a removal, and the line leaves the sheet at once", async () => {
      await edit();
      fireEvent.click(screen.getByRole("button", { name: "Rimuovi" }));
      const [op] = await queued(1);
      expect(op).toMatchObject({ kind: "remove_line", payload: { lineId: OIDS.line1 } });
      await waitFor(() => expect(row(OIDS.line1)).toBeNull());
      expect(screen.getByRole("button", { name: "Comanda · 1 riga" })).toBeTruthy();
      expect(writes()).toHaveLength(0);
    });

    it("Fatto closes the editor", async () => {
      await edit();
      fireEvent.click(screen.getByRole("button", { name: "Fatto" }));
      expect(screen.queryByRole("button", { name: "Fatto" })).toBeNull();
    });
  });

  describe("offline: the session only this phone knows", () => {
    it("a 404 read with a queued open_table shows the table from the op, takes orders, and shows no error", async () => {
      viewReply = {
        ok: false,
        status: 0,
        error: { code: "network", message: "Connessione assente." },
      };
      await bridge.runtime!.queue.queueOpenTable({
        tableId: OIDS.table,
        tableName: "Tavolo 3 (demo)",
        sessionId: OIDS.session,
        covers: 2,
      });
      render(createElement(OrderPage));
      await screen.findByRole("heading", { name: "Tavolo 3 (demo)" });
      // P2b-10: the phone's own time and "Apertura in coda", and no coperto: the server has not applied the open.
      const meta = screen.getByText(/^2 coperti · /).textContent!;
      expect(meta).toMatch(/^2 coperti · .+ · \d\d:\d\d · Apertura in coda$/);
      expect(meta).not.toContain("Coperto");
      await waitFor(() => expect(item(SOUP_ITEM.id)).not.toBeNull());
      expect(screen.queryByText("Connessione assente.")).toBeNull();
      // ...and the banner says what offline means.
      expect(screen.getByText(/^Sei offline\./)).toBeTruthy();
      fireEvent.click(screen.getByRole("tab", { name: /^Primi/ }));
      fireEvent.click(item(SOUP_ITEM.id));
      const ops = await queued(2);
      expect(ops.map((o) => o.kind)).toEqual(["open_table", "add_line"]);
    });

    it("a read answered from the worker's copy shows the offline banner with the time", async () => {
      viewReply = ok(ORDER_VIEW, "2026-11-02T19:31:00.000Z");
      await open();
      expect(screen.getByText(/^Sei offline\./)).toBeTruthy();
      expect(screen.getByText("Dati delle 20:31")).toBeTruthy();
    });

    it("online and live there is no offline banner", async () => {
      await open();
      expect(screen.queryByText(/^Sei offline\./)).toBeNull();
    });
  });

  describe("sending a course", () => {
    const sendStew = () =>
      fireEvent.click(screen.getByRole("button", { name: "Invia in cucina: Secondi, 1 piatto" }));

    it("enqueues one fire with exactly the ids of the group, and the line says 'In coda per la cucina' - never 'In cucina'", async () => {
      await open();
      sendStew();
      const [op] = await queued(1);
      expect(op).toMatchObject({
        kind: "fire",
        payload: { sessionId: OIDS.session, lineIds: [LINE_STEW.id] },
      });
      await waitFor(() =>
        expect(within(row(LINE_STEW.id)).getByText("In coda per la cucina")).toBeTruthy(),
      );
      expect(within(row(LINE_STEW.id)).queryByText("In cucina")).toBeNull();
      // The soup is a draft of another course and stays editable; the stew has no second send button.
      expect(within(row(LINE_SOUP.id)).getByRole("button", { name: /^Modifica/ })).toBeTruthy();
      expect(
        screen.queryByRole("button", { name: "Invia in cucina: Secondi, 1 piatto" }),
      ).toBeNull();
      expect(writes()).toHaveLength(0);
    });

    it("pressing again after the first press queues nothing more", async () => {
      await open();
      sendStew();
      await queued(1);
      await waitFor(() =>
        expect(
          screen.queryByRole("button", { name: "Invia in cucina: Secondi, 1 piatto" }),
        ).toBeNull(),
      );
      expect(await pending()).toHaveLength(1);
    });

    it("the segue button queues the segue line alone", async () => {
      await open();
      fireEvent.click(
        screen.getByRole("button", { name: "Invia in cucina: Primi a seguire, 1 piatto" }),
      );
      const [op] = await queued(1);
      expect(op!.payload).toEqual({ sessionId: OIDS.session, lineIds: [LINE_SOUP.id] });
    });

    it("more than 50 drafts in one course are several fire ops of at most 50 ids, in order, none lost", async () => {
      const manyIds = Array.from(
        { length: 51 },
        (_, i) => `30000000-0000-4000-8000-${String(i).padStart(12, "0")}`,
      );
      viewReply = ok({ ...ORDER_VIEW, lines: manyIds.map((id) => ({ ...LINE_STEW, id })) });
      await open();
      fireEvent.click(await screen.findByRole("button", { name: /^Invia in cucina: Secondi, 51/ }));
      const ops = await queued(2);
      expect(ops.map((o) => (o.payload.lineIds as string[]).length)).toEqual([50, 1]);
      expect(ops.flatMap((o) => o.payload.lineIds as string[])).toEqual(manyIds);
    });

    it("the fire is queued behind the adds it depends on: a new dish sent at once goes add, then fire", async () => {
      await open();
      fireEvent.click(screen.getByRole("tab", { name: /^Secondi/ }));
      fireEvent.click(item(STEW_ITEM.id));
      await queued(1);
      await waitFor(() =>
        expect(
          screen.getByRole("button", { name: "Invia in cucina: Secondi, 2 piatti" }),
        ).toBeTruthy(),
      );
      fireEvent.click(screen.getByRole("button", { name: "Invia in cucina: Secondi, 2 piatti" }));
      const ops = await queued(2);
      expect(ops.map((o) => o.kind)).toEqual(["add_line", "fire"]);
      const added = (ops[0]!.payload as { lineId: string }).lineId;
      expect(ops[1]!.payload.lineIds as string[]).toContain(added);
    });

    it("the markup has no cost, margin or food cost", async () => {
      await open();
      sendStew();
      await queued(1);
      expect(document.body.textContent).not.toMatch(/Costo|Margine|Food cost/);
    });
  });

  describe("voiding a sent line", () => {
    const FIRED_STEW = { ...LINE_STEW, state: "fired" as const };
    const openDialog = async () => {
      viewReply = ok({ ...ORDER_VIEW, lines: [FIRED_STEW, LINE_SOUP] });
      await open();
      // P2b-6: a sent line sits behind its course's fold row; the fold is asserted, then opened.
      const fold = screen.getByRole("button", { name: "Secondi · 1 inviato" });
      expect(fold.getAttribute("aria-expanded")).toBe("false");
      expect(row(LINE_STEW.id)).toBeNull();
      fireEvent.click(fold);
      expect(fold.getAttribute("aria-expanded")).toBe("true");
      fireEvent.click(within(row(LINE_STEW.id)).getByRole("button", { name: /^Storna/ }));
    };
    const choose = (reason: string) =>
      fireEvent.change(screen.getByRole("combobox", { name: /^Motivo/ }), {
        target: { value: reason },
      });

    it("opens the dialog in place and queues {lineId, reason}; the line says 'Storno in coda'", async () => {
      await openDialog();
      expect(within(row(LINE_STEW.id)).getByRole("combobox", { name: /^Motivo/ })).toBeTruthy();
      choose("kitchen_error");
      fireEvent.click(screen.getByRole("button", { name: "Storna piatto" }));
      const [op] = await queued(1);
      expect(op).toMatchObject({
        kind: "void_line",
        payload: { lineId: LINE_STEW.id, reason: "kitchen_error" },
      });
      expect(Date.parse(op!.clientTs)).toBeGreaterThan(Date.parse(FIRED_STEW.clientUpdatedAt));
      await waitFor(() =>
        expect(within(row(LINE_STEW.id)).getByText("Storno in coda")).toBeTruthy(),
      );
      expect(screen.queryByRole("combobox", { name: /^Motivo/ })).toBeNull();
      expect(writes()).toHaveLength(0);
    });

    it("'Annulla' closes the dialog and queues nothing", async () => {
      await openDialog();
      fireEvent.click(screen.getByRole("button", { name: "Annulla" }));
      expect(screen.queryByRole("combobox", { name: /^Motivo/ })).toBeNull();
      expect(await pending()).toHaveLength(0);
    });
  });
});

describe("Comanda page: what the server decided later", () => {
  async function settledConflict(
    over: Partial<Parameters<typeof addDraft>> | null = null,
    session = OIDS.session,
  ) {
    void over;
    const draft = {
      ...addDraft(5, "s1", DEMO),
      kind: "edit_line" as const,
      payload: { lineId: LINE_STEW.id, qty: 9 },
      scope: { sessionId: session, lineId: LINE_STEW.id },
    };
    const op = await bridge.runtime!.outbox.enqueue(draft);
    await bridge.runtime!.outbox.settle([
      {
        opId: op.opId,
        status: "conflict",
        settledAt: 1,
        conflict: { reason: "fired", line: { ...LINE_STEW, state: "fired" } },
      },
    ]);
    return op;
  }

  it("a conflict from the replay shows as a notice naming the dish, with 'Ho capito' that marks it seen", async () => {
    await open();
    const op = await settledConflict();
    const alert = await waitFor(() => {
      const found = document.querySelector(`[data-op-id="${op.opId}"]`);
      expect(found).not.toBeNull();
      return found as HTMLElement;
    });
    expect(alert.textContent).toContain(
      "«Spezzatino con polenta (demo)» era già in cucina: la tua modifica non è stata applicata.",
    );
    fireEvent.click(within(alert).getByRole("button", { name: "Ho capito" }));
    await waitFor(() => expect(document.querySelector(`[data-op-id="${op.opId}"]`)).toBeNull());
    expect((await bridge.runtime!.outbox.outcomes())[0]!.seen).toBe(true);
  });

  it("a table this phone opened but a colleague had already opened: the dead comanda still shows the notice (no view, no page body)", async () => {
    // The session never existed on the server: the read says 404, and the open_table came back as table_already_open.
    viewReply = {
      ok: false,
      status: 404,
      error: { code: "not_found", message: "Sessione non trovata." },
    };
    const outbox = bridge.runtime!.outbox;
    const open = await outbox.enqueue({
      ...addDraft(1, "s1", DEMO),
      kind: "open_table",
      payload: { tableId: OIDS.table, sessionId: OIDS.session, covers: 2 },
      scope: { sessionId: OIDS.session },
      label: { tableName: "Tavolo 1 (demo)" },
    });
    const add = await outbox.enqueue({
      ...addDraft(2, "s1", DEMO),
      scope: { sessionId: OIDS.session, lineId: LINE_STEW.id },
      label: { tableName: "Tavolo 1 (demo)", dishName: "Acqua (demo)" },
    });
    await outbox.settle([
      {
        opId: open.opId,
        status: "conflict",
        settledAt: 1,
        conflict: { reason: "table_already_open", sessionId: OIDS.session },
      },
    ]);
    await outbox.pruneDead(() => ({
      rewrites: [],
      drops: [{ opId: add.opId, reason: "session_not_created", settledAt: 2 }],
    }));
    render(createElement(OrderPage));
    const alert = await screen.findByText(/era già aperto da un collega/);
    expect(alert.textContent).toBe(
      "Tavolo 1 (demo) era già aperto da un collega. Questi piatti non sono stati registrati: Acqua (demo). Inseriscili sul tavolo aperto.",
    );
    expect(alert.closest("[role=alert]")).not.toBeNull();
    fireEvent.click(
      within(alert.closest("[role=alert]") as HTMLElement).getByRole("button", {
        name: "Ho capito",
      }),
    );
    await waitFor(() => expect(screen.queryByText(/era già aperto da un collega/)).toBeNull());
  });

  it("waiter B whose older edit lost (stale) is told who changed the line, with the memory outbox a phone with blocked storage uses", async () => {
    expect(bridge.runtime!.outbox.memoryOnly).toBe(true); // the test runtime IS the memory fallback
    const op = await bridge.runtime!.outbox.enqueue({
      ...addDraft(5, "s1", DEMO),
      kind: "edit_line",
      payload: { lineId: LINE_STEW.id, qty: 3 },
      scope: { sessionId: OIDS.session, lineId: LINE_STEW.id },
      label: { tableName: "Tavolo 1 (demo)", dishName: STEW },
    });
    await bridge.runtime!.outbox.settle([
      {
        opId: op.opId,
        status: "conflict",
        settledAt: 1,
        conflict: {
          reason: "stale",
          line: {
            ...LINE_STEW,
            updatedAt: "2026-11-02T19:31:00.000Z",
            updatedBy: { id: DUE.id, displayName: DUE.displayName },
          },
        },
      },
    ]);
    await open();
    const alert = await waitFor(() => {
      const found = document.querySelector(`[data-op-id="${op.opId}"]`);
      expect(found).not.toBeNull();
      return found as HTMLElement;
    });
    expect(alert.getAttribute("role")).toBe("alert");
    expect(alert.textContent).toMatch(
      new RegExp(
        `^«${STEW.replace(/[()]/g, "\\$&")}»: Questa riga è stata cambiata da Cameriere Due Demo alle \\d{2}:\\d{2}: ecco la versione attuale\\.Ho capito$`,
      ),
    );
  });

  it("notices of another table do not show on this comanda", async () => {
    await open();
    const other = await settledConflict(null, "5e000000-0000-4000-8000-0000000000ff");
    await act(async () => {
      await bridge.runtime!.refresh();
    });
    expect(document.querySelector(`[data-op-id="${other.opId}"]`)).toBeNull();
  });

  it("a colleague's later change after my applied edit shows 'ha cambiato ... dopo di te'", async () => {
    viewReply = ok({
      ...ORDER_VIEW,
      lines: [
        {
          ...LINE_STEW,
          clientUpdatedAt: "2099-01-01T10:00:00.000Z",
          updatedAt: "2026-11-02T19:31:00.000Z",
          updatedBy: { id: DUE.id, displayName: DUE.displayName },
        },
        LINE_SOUP,
      ],
    });
    const op = await bridge.runtime!.outbox.enqueue({
      ...addDraft(5, "s1", DEMO),
      kind: "edit_line",
      payload: { lineId: LINE_STEW.id, qty: 3 },
      scope: { sessionId: OIDS.session, lineId: LINE_STEW.id },
    });
    await bridge.runtime!.outbox.settle([{ opId: op.opId, status: "applied", settledAt: 1 }]);
    await open();
    await waitFor(() =>
      expect(document.body.textContent).toContain(
        "Cameriere Due Demo ha cambiato «Spezzatino con polenta (demo)» dopo di te, alle 20:31.",
      ),
    );
  });
});

describe("Comanda page: no direct writes (fetch spy)", () => {
  it("a whole service of taps, edits, removals, sends and voids calls no write endpoint", async () => {
    viewReply = ok({
      ...ORDER_VIEW,
      lines: [{ ...LINE_STEW, state: "fired" as const }, LINE_SOUP],
    });
    await open();
    fireEvent.click(screen.getByRole("tab", { name: /^Primi/ }));
    fireEvent.click(item(SOUP_ITEM.id));
    fireEvent.click(await screen.findByRole("button", { name: /^Invia in cucina: Primi/ }));
    fireEvent.click(screen.getByRole("button", { name: "Secondi · 1 inviato" }));
    fireEvent.click(within(row(LINE_STEW.id)).getByRole("button", { name: /^Storna/ }));
    fireEvent.change(screen.getByRole("combobox", { name: /^Motivo/ }), {
      target: { value: "comp" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Storna piatto" }));
    await queued(3);
    const forbidden = calls.filter(
      (c) =>
        c.init?.method ||
        /\/(fire|void|remove|open)$/.test(c.path) ||
        c.path.startsWith("/api/order-lines") ||
        c.path.startsWith("/api/tables/"),
    );
    expect(forbidden).toEqual([]);
    expect(STEW).toContain("(demo)");
  });
});

describe("Comanda page: the Conto tab (M21)", () => {
  const openBill = async () => {
    await open();
    fireEvent.click(screen.getByRole("tab", { name: "Conto" }));
    await screen.findByText("Totale (IVA inclusa)");
  };
  const total = () =>
    (screen.getByText("Totale (IVA inclusa)").parentElement as HTMLElement).textContent ?? "";
  const money = (text: string) => new RegExp(text.replace(/ /g, "\\s+").replace(/\./g, "\\."));

  it("offers 'Comanda' and 'Conto' as tabs, 'Comanda' selected and the bill not read yet", async () => {
    await open();
    expect(screen.getByRole("tab", { name: "Comanda" }).getAttribute("aria-selected")).toBe("true");
    expect(screen.getByRole("tab", { name: "Conto" }).getAttribute("aria-selected")).toBe("false");
    expect(reads(BILL_PATH)).toHaveLength(0);
  });

  // P2b-3 (W-a extended): the selected view tab takes the ink fill, never the action green, and the ids the panel refers to are kept.
  it("fills the selected view tab with ink, never the action green, and keeps the tab ids", async () => {
    await open();
    const order = screen.getByRole("tab", { name: "Comanda" });
    const bill = screen.getByRole("tab", { name: "Conto" });
    expect(order.id).toBe("view-order");
    expect(bill.id).toBe("view-bill");
    expect(order.className).toContain("bg-ink");
    expect(order.className).not.toContain("bg-accent");
    expect(bill.className).not.toContain("bg-ink ");
    expect(bill.className).not.toContain("bg-accent");
    fireEvent.click(bill);
    await screen.findByText("Totale (IVA inclusa)");
    expect(screen.getByRole("tab", { name: "Conto" }).className).toContain("bg-ink");
    expect(screen.getByRole("tab", { name: "Conto" }).className).not.toContain("bg-accent");
    expect(screen.getByRole("tab", { name: "Comanda" }).className).not.toContain("bg-accent");
  });

  it("'Conto' reads /bill and shows the total from the server", async () => {
    await openBill();
    expect(reads(BILL_PATH)).toHaveLength(1);
    expect(total()).toMatch(money("100,00 €"));
    expect(document.querySelectorAll("[data-line-id]").length).toBeGreaterThan(0);
  });

  it("?vista=conto opens on the bill", async () => {
    query = "&vista=conto";
    render(createElement(OrderPage));
    await screen.findByText("Totale (IVA inclusa)");
    expect(screen.getByRole("tab", { name: "Conto" }).getAttribute("aria-selected")).toBe("true");
  });

  it("a closed table opens on the bill with the receipt summary", async () => {
    viewReply = ok({
      ...ORDER_VIEW,
      session: { ...ORDER_VIEW.session, closed: true, status: "closed" },
    });
    billReply = () => ok({ ...BILL_CLOSED, sessionId: OIDS.session });
    render(createElement(OrderPage));
    expect(await screen.findByText("Tavolo chiuso · Scontrino 0012-0034 · Carta")).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Chiudi tavolo" })).toBeNull();
  });

  it("the way back from the unsent warning is the order tab", async () => {
    billReply = () => ok({ ...BILL_HERE, unsentLineIds: [LINE_STEW.id] });
    await openBill();
    fireEvent.click(screen.getByRole("button", { name: "Torna alla comanda" }));
    expect(screen.getByRole("tab", { name: "Comanda" }).getAttribute("aria-selected")).toBe("true");
  });

  it("offline, the bill says it needs a connection and nothing is computed locally", async () => {
    await open();
    billReply = () => ({ ok: false, status: 0, error: { code: "network", message: "offline" } });
    fireEvent.click(screen.getByRole("tab", { name: "Conto" }));
    expect(await screen.findByText("Serve la connessione per vedere il conto.")).toBeTruthy();
    expect(screen.queryByText("Totale (IVA inclusa)")).toBeNull();
    // The bill panel has no figure (the header's coperto is the server's, P2b-10, and sits outside the panel).
    expect(screen.getByRole("tabpanel").textContent).not.toMatch(/\d,\d\d\s€/);
    // As strict as before P2b-10 on the whole page: the only euro figure anywhere is the header's server coperto, exactly once.
    const page = document.body.textContent ?? "";
    expect(page.match(/Coperto \d+(?:\.\d{3})*,\d\d\s€/g) ?? []).toHaveLength(
      page.includes("Coperto") ? 1 : 0,
    );
    expect(page.replace(/Coperto \d+(?:\.\d{3})*,\d\d\s€/, "")).not.toMatch(/\d,\d\d\s€/);
  });

  it("a failed bill read by network keeps the last good bill, with the offline note and the close disabled", async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    let down = false;
    billReply = () =>
      down
        ? { ok: false, status: 0, error: { code: "network", message: "offline" } }
        : ok(BILL_HERE);
    await openBill();
    down = true;
    await act(async () => {
      await vi.advanceTimersByTimeAsync(15_000);
    });
    expect(await screen.findByText("Serve la connessione per vedere il conto.")).toBeTruthy();
    expect(total()).toMatch(money("100,00 €"));
    expect(
      (screen.getByRole("button", { name: "Chiudi tavolo" }) as HTMLButtonElement).disabled,
    ).toBe(true);
  });

  describe("splitting", () => {
    it("by covers: the stepper asks for ?parts=n and shows the server's parts", async () => {
      billReply = (path) =>
        ok(
          path.includes("parts=")
            ? { ...BILL_BY_COVERS, sessionId: OIDS.session, covers: 4 }
            : BILL_HERE,
        );
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Dividi il conto" }));
      await screen.findByRole("heading", { name: "Dividi il conto" });
      expect(screen.getByLabelText("Numero di quote").textContent).toBe("4");
      fireEvent.click(screen.getByRole("button", { name: "Meno quote" }));
      await waitFor(() => expect(reads(`${BILL_PATH}?parts=3`)).toHaveLength(1));
      const first = await waitFor(() => {
        const row = document.querySelector('[data-part-index="1"]') as HTMLElement;
        expect(row).not.toBeNull();
        return row;
      });
      expect(first.textContent).toMatch(money("Quota 1 · 33,34 €"));
    });

    it("by dishes: 'Calcola' posts the ids the waiter assigned, and shows the server's bills", async () => {
      billReply = (path) =>
        path === SPLIT_PATH
          ? ok({ ...BILL_BY_ITEMS, sessionId: OIDS.session, covers: 4 })
          : ok(BILL_HERE);
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Dividi il conto" }));
      fireEvent.click(await screen.findByRole("button", { name: "Per piatti" }));
      const lineId = BILL.lines[1]!.id;
      fireEvent.click(document.querySelector(`[data-line-id="${lineId}"] button`) as HTMLElement);
      fireEvent.click(screen.getByRole("button", { name: "Calcola" }));
      await waitFor(() => expect(writes().filter((c) => c.path === SPLIT_PATH)).toHaveLength(1));
      const posted = writes().find((c) => c.path === SPLIT_PATH)!;
      expect(posted.init?.method).toBe("POST");
      expect(posted.init?.body).toEqual(splitBodyFrom(assignLine(initialSplitForm(4), lineId, 0)));
      const part = await waitFor(() => {
        const row = document.querySelector('[data-part-index="1"]') as HTMLElement;
        expect(row).not.toBeNull();
        return row;
      });
      expect(part.textContent).toMatch(money("Conto 1 · 43,42 €"));
    });

    it("a poll that brings a new bill token drops the parts computed on the old bill", async () => {
      vi.useFakeTimers({ shouldAdvanceTime: true });
      let current: typeof BILL_HERE = BILL_HERE;
      billReply = (path) =>
        path === SPLIT_PATH
          ? ok({ ...BILL_BY_ITEMS, sessionId: OIDS.session, covers: 4 })
          : ok(current);
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Dividi il conto" }));
      fireEvent.click(await screen.findByRole("button", { name: "Per piatti" }));
      fireEvent.click(screen.getByRole("button", { name: "Calcola" }));
      await waitFor(() => expect(document.querySelector('[data-part-index="1"]')).not.toBeNull());
      // A colleague adds a dish: the bill is 103,00 under a new token.
      current = { ...BILL_HERE, billToken: "f".repeat(32), total: 103 };
      await act(async () => {
        await vi.advanceTimersByTimeAsync(15_000);
      });
      await waitFor(() => expect(total()).toMatch(money("103,00 €")));
      expect(document.querySelector('[data-part-index="1"]')).toBeNull();
      expect(screen.getByText("Il conto è cambiato: ricalcola le quote.")).toBeTruthy();
    });

    it("a slow split answer does not overwrite a newer bill read by the poll", async () => {
      vi.useFakeTimers({ shouldAdvanceTime: true });
      let release: (value: Result) => void = () => undefined;
      const slow = new Promise<Result>((resolve) => (release = resolve));
      let current: typeof BILL_HERE = BILL_HERE;
      billReply = (path) => (path === SPLIT_PATH ? (slow as unknown as Result) : ok(current));
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Dividi il conto" }));
      fireEvent.click(await screen.findByRole("button", { name: "Per piatti" }));
      fireEvent.click(screen.getByRole("button", { name: "Calcola" }));
      await waitFor(() => expect(writes().filter((c) => c.path === SPLIT_PATH)).toHaveLength(1));
      current = { ...BILL_HERE, billToken: "f".repeat(32), total: 103 };
      await act(async () => {
        await vi.advanceTimersByTimeAsync(15_000);
      });
      await waitFor(() => expect(total()).toMatch(money("103,00 €")));
      // The split, computed on the old bill, answers late.
      await act(async () => {
        release(ok({ ...BILL_BY_ITEMS, sessionId: OIDS.session, covers: 4 }));
      });
      expect(total()).toMatch(money("103,00 €"));
    });

    it("a refused split says why in words", async () => {
      billReply = (path) =>
        path === SPLIT_PATH
          ? {
              ok: false,
              status: 422,
              error: {
                code: "split_invalid",
                message: "x",
                details: { reason: "covers_mismatch" },
              },
            }
          : ok(BILL_HERE);
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Dividi il conto" }));
      fireEvent.click(await screen.findByRole("button", { name: "Per piatti" }));
      fireEvent.click(screen.getByRole("button", { name: "Calcola" }));
      expect((await screen.findByRole("alert")).textContent).toBe(
        "I coperti dei conti devono essere 4",
      );
    });
  });

  describe("closing", () => {
    const fill = async (number?: string) => {
      fireEvent.click(screen.getByRole("button", { name: "Chiudi tavolo" }));
      await screen.findByRole("radio", { name: "Scontrino" });
      fireEvent.click(screen.getByRole("radio", { name: "Scontrino" }));
      fireEvent.click(screen.getByRole("radio", { name: "Carta" }));
      if (number !== undefined)
        fireEvent.change(screen.getByLabelText(/^Numero/), { target: { value: number } });
    };
    const noChoiceRadios = () => {
      for (const name of ["Scontrino", "Fattura", "Contanti", "Carta", "Altro"]) {
        expect(screen.queryByRole("radio", { name }), name).toBeNull();
      }
      expect(screen.queryByRole("radio")).toBeNull();
    };

    it("with /api/me in the error state the sheet is not shown: the settings message is, and no option exists (Rule B)", async () => {
      meReply = Promise.resolve({
        ok: false,
        status: 500,
        error: { code: "internal", message: "x" },
      });
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Chiudi tavolo" }));
      expect(
        (await screen.findByText(/^Impostazioni del locale non disponibili/)).textContent,
      ).toBe(
        "Impostazioni del locale non disponibili: non posso mostrare i tipi di documento e di pagamento. Riprova tra poco.",
      );
      noChoiceRadios();
      expect(document.querySelector("[data-close-sheet]")).toBeNull();
    });

    it("while /api/me is still loading the settings message is not shown: a loading line is", async () => {
      meReply = new Promise(() => {});
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Chiudi tavolo" }));
      expect(await screen.findByText("Caricamento…")).toBeTruthy();
      expect(screen.queryByText(/^Impostazioni del locale non disponibili/)).toBeNull();
      noChoiceRadios();
    });

    const closeCalls = () => writes().filter((c) => c.path === CLOSE_PATH);
    /** A button of the close sheet, found inside its own section (the bill's own "Chiudi tavolo" is outside it). */
    const closeButton = (name: string) =>
      within(document.querySelector("[data-close-sheet]") as HTMLElement).getByRole("button", {
        name,
      }) as HTMLButtonElement;
    const postedToken = (n: number) =>
      (closeCalls()[n]!.init?.body as { billToken: string }).billToken;

    it("posts the type, the number (null when empty), the payment and the token of the last read", async () => {
      billReply = (path) =>
        path === CLOSE_PATH
          ? ok({ changed: true, bill: { ...BILL_CLOSED, sessionId: OIDS.session } })
          : ok(BILL_HERE);
      await openBill();
      await fill();
      fireEvent.click(closeButton("Chiudi senza numero"));
      await waitFor(() => expect(closeCalls()).toHaveLength(1));
      expect(closeCalls()[0]!.init?.body).toEqual({
        receiptType: "scontrino",
        receiptNumber: null,
        paymentType: "card",
        billToken: TOKEN,
      });
      expect(await screen.findByText("Tavolo chiuso · Scontrino 0012-0034 · Carta")).toBeTruthy();
    });

    it("with a number the button says 'Chiudi tavolo' and the number is sent trimmed", async () => {
      billReply = (path) =>
        path === CLOSE_PATH
          ? ok({ changed: true, bill: { ...BILL_CLOSED, sessionId: OIDS.session } })
          : ok(BILL_HERE);
      await openBill();
      await fill(" 0012-0034 ");
      fireEvent.click(closeButton("Chiudi tavolo"));
      await waitFor(() => expect(closeCalls()).toHaveLength(1));
      expect((closeCalls()[0]!.init?.body as { receiptNumber: string }).receiptNumber).toBe(
        "0012-0034",
      );
    });

    it("a poll that changes the bill while the sheet is open holds the close until the waiter confirms the new total", async () => {
      vi.useFakeTimers({ shouldAdvanceTime: true });
      const NEW_TOKEN = "e".repeat(32);
      let current: typeof BILL_HERE = BILL_HERE;
      billReply = (path) =>
        path === CLOSE_PATH
          ? ok({ changed: true, bill: { ...BILL_CLOSED, sessionId: OIDS.session } })
          : ok(current);
      await openBill();
      await fill("1");
      current = { ...BILL_HERE, billToken: NEW_TOKEN, total: 103 };
      await act(async () => {
        await vi.advanceTimersByTimeAsync(15_000);
      });
      const notice = await screen.findByText(/Il conto è cambiato: il nuovo totale è/);
      expect(notice.textContent).toMatch(money("103,00 €"));
      const submit = () => closeButton("Chiudi tavolo");
      expect(submit().disabled).toBe(true);
      expect(closeCalls()).toHaveLength(0);
      fireEvent.click(screen.getByRole("button", { name: "Confermo il nuovo totale" }));
      expect(submit().disabled).toBe(false);
      fireEvent.click(submit());
      await waitFor(() => expect(closeCalls()).toHaveLength(1));
      expect(postedToken(0)).toBe(NEW_TOKEN);
    });

    it("a second change after a confirmation holds the close again, shows the newest total and sends the newest token", async () => {
      vi.useFakeTimers({ shouldAdvanceTime: true });
      const TOKEN_B = "b".repeat(32);
      const TOKEN_C = "c".repeat(32);
      let current: typeof BILL_HERE = BILL_HERE;
      billReply = (path) =>
        path === CLOSE_PATH
          ? ok({ changed: true, bill: { ...BILL_CLOSED, sessionId: OIDS.session } })
          : ok(current);
      const poll = async () => {
        await act(async () => {
          await vi.advanceTimersByTimeAsync(15_000);
        });
      };
      await openBill();
      await fill("1");
      current = { ...BILL_HERE, billToken: TOKEN_B, total: 103 };
      await poll();
      await screen.findByText(/Il conto è cambiato: il nuovo totale è/);
      fireEvent.click(screen.getByRole("button", { name: "Confermo il nuovo totale" }));
      expect(closeButton("Chiudi tavolo").disabled).toBe(false);
      // A third phone adds a dish: 107,50 under a third token.
      current = { ...BILL_HERE, billToken: TOKEN_C, total: 107.5 };
      await poll();
      const notice = await screen.findByText(/Il conto è cambiato: il nuovo totale è/);
      expect(notice.textContent).toMatch(money("107,50 €"));
      expect(closeButton("Chiudi tavolo").disabled).toBe(true);
      expect(closeCalls()).toHaveLength(0);
      fireEvent.click(screen.getByRole("button", { name: "Confermo il nuovo totale" }));
      expect(closeButton("Chiudi tavolo").disabled).toBe(false);
      fireEvent.click(closeButton("Chiudi tavolo"));
      await waitFor(() => expect(closeCalls()).toHaveLength(1));
      expect(postedToken(0)).toBe(TOKEN_C);
    });

    it("a bill_changed refusal followed by a re-read with a new token holds the close until it is confirmed, then sends the new token", async () => {
      vi.useFakeTimers({ shouldAdvanceTime: true });
      const TOKEN_B = "b".repeat(32);
      const TOKEN_C = "d".repeat(32);
      let current: typeof BILL_HERE = BILL_HERE;
      let refused = false;
      billReply = (path) => {
        if (path !== CLOSE_PATH) return ok(current);
        if (!refused) {
          refused = true;
          // Between the confirmation and the tap another phone changed the bill again.
          current = { ...BILL_HERE, billToken: TOKEN_C, total: 107.5 };
          return {
            ok: false,
            status: 409,
            error: {
              code: "bill_changed",
              message: "Il conto è cambiato: controlla il nuovo totale.",
            },
          };
        }
        return ok({ changed: true, bill: { ...BILL_CLOSED, sessionId: OIDS.session } });
      };
      await openBill();
      await fill("1");
      // A first change, confirmed by the waiter.
      current = { ...BILL_HERE, billToken: TOKEN_B, total: 103 };
      await act(async () => {
        await vi.advanceTimersByTimeAsync(15_000);
      });
      fireEvent.click(await screen.findByRole("button", { name: "Confermo il nuovo totale" }));
      fireEvent.click(closeButton("Chiudi tavolo"));
      await waitFor(() => expect(closeCalls()).toHaveLength(1));
      expect(postedToken(0)).toBe(TOKEN_B);
      // The refusal is followed by a re-read that brings the third token: the close is held again.
      const notice = await screen.findByText(/Il conto è cambiato: il nuovo totale è/);
      expect(notice.textContent).toMatch(money("107,50 €"));
      expect(closeButton("Chiudi tavolo").disabled).toBe(true);
      fireEvent.click(screen.getByRole("button", { name: "Confermo il nuovo totale" }));
      // Confirming clears the refusal message.
      expect(screen.queryByText("Il conto è cambiato: controlla il nuovo totale.")).toBeNull();
      expect(closeButton("Chiudi tavolo").disabled).toBe(false);
      fireEvent.click(closeButton("Chiudi tavolo"));
      await waitFor(() => expect(closeCalls()).toHaveLength(2));
      expect(postedToken(1)).toBe(TOKEN_C);
    });

    it("bill_changed says so and reads the bill once more", async () => {
      billReply = (path) =>
        path === CLOSE_PATH
          ? {
              ok: false,
              status: 409,
              error: {
                code: "bill_changed",
                message: "Il conto è cambiato: controlla il nuovo totale.",
              },
            }
          : ok(BILL_HERE);
      await openBill();
      await fill("1");
      const before = reads(BILL_PATH).length;
      fireEvent.click(closeButton("Chiudi tavolo"));
      expect((await screen.findByRole("alert")).textContent).toBe(
        "Il conto è cambiato: controlla il nuovo totale.",
      );
      await waitFor(() => expect(reads(BILL_PATH).length).toBe(before + 1));
    });

    it("unsent_lines shows the warning after a fresh read", async () => {
      let unsent = false;
      billReply = (path) => {
        if (path === CLOSE_PATH) {
          unsent = true;
          return {
            ok: false,
            status: 409,
            error: {
              code: "unsent_lines",
              message:
                "Ci sono piatti non inviati in cucina: inviali o rimuovili prima di chiudere.",
              details: { lineIds: [LINE_STEW.id] },
            },
          };
        }
        return ok(unsent ? { ...BILL_HERE, unsentLineIds: [LINE_STEW.id] } : BILL_HERE);
      };
      await openBill();
      await fill("1");
      fireEvent.click(closeButton("Chiudi tavolo"));
      expect(
        await screen.findByText(
          "1 piatto non è stato inviato in cucina: invialo o rimuovilo prima di chiudere.",
        ),
      ).toBeTruthy();
    });

    it("session_closed says so and reads the order and the bill again", async () => {
      billReply = (path) =>
        path === CLOSE_PATH
          ? {
              ok: false,
              status: 409,
              error: { code: "session_closed", message: "Il tavolo è già stato chiuso." },
            }
          : ok(BILL_HERE);
      await openBill();
      await fill("1");
      const orders = reads(LINES).length;
      fireEvent.click(closeButton("Chiudi tavolo"));
      expect((await screen.findByRole("alert")).textContent).toBe("Il tavolo è già stato chiuso.");
      await waitFor(() => expect(reads(LINES).length).toBe(orders + 1));
    });

    it("operations of this table still queued on the phone disable the close, and say how many", async () => {
      await open();
      await bridge.runtime!.outbox.enqueue(addDraft(1, "s1"));
      await bridge.runtime!.outbox.enqueue(addDraft(2, "s1"));
      await bridge.runtime!.outbox.enqueue(addDraft(3, "s1"));
      fireEvent.click(screen.getByRole("tab", { name: "Conto" }));
      await screen.findByText("Totale (IVA inclusa)");
      await fill("1");
      expect(
        await screen.findByText(
          "Ci sono 3 operazioni di questo tavolo ancora in coda su questo telefono: attendi l'invio.",
        ),
      ).toBeTruthy();
      expect(closeButton("Chiudi tavolo").disabled).toBe(true);
    });

    it("operations of another table do not", async () => {
      await open();
      await bridge.runtime!.outbox.enqueue(addDraft(1, "s2"));
      fireEvent.click(screen.getByRole("tab", { name: "Conto" }));
      await screen.findByText("Totale (IVA inclusa)");
      await fill("1");
      expect(closeButton("Chiudi tavolo").disabled).toBe(false);
    });

    // Founder, 2026-11-18: "Scontrino should be default when closing tables." The document defaults to the tenant's first; the payment
    // never defaults.
    it("the close sheet preselects the tenant's first document (Scontrino here) and no payment", async () => {
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Chiudi tavolo" }));
      expect(
        (await screen.findByRole("radio", { name: "Scontrino" })) as HTMLInputElement,
      ).toHaveProperty("checked", true);
      for (const name of ["Fattura", "Contanti", "Carta", "Altro"]) {
        expect((await screen.findByRole("radio", { name })) as HTMLInputElement).toHaveProperty(
          "checked",
          false,
        );
      }
    });

    const meWithReceipts = (receiptTypes: string[]) =>
      Promise.resolve(
        ok({
          user: { id: DEMO.id, displayName: DEMO.displayName, role: "waiter" },
          tenant: { id: "b0000000-0000-4000-8000-000000000001", name: "Osteria Demo" },
          settings: { ...ME_SETTINGS, receiptTypes },
        }),
      );

    it("a tenant that lists Fattura first gets Fattura preselected", async () => {
      meReply = meWithReceipts(["fattura", "scontrino"]);
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Chiudi tavolo" }));
      expect(
        (await screen.findByRole("radio", { name: "Fattura" })) as HTMLInputElement,
      ).toHaveProperty("checked", true);
      expect((screen.getByRole("radio", { name: "Scontrino" }) as HTMLInputElement).checked).toBe(
        false,
      );
    });

    it("choosing only the payment posts the preselected document (the tenant's first: Fattura here)", async () => {
      meReply = meWithReceipts(["fattura", "scontrino"]);
      billReply = (path) =>
        path === CLOSE_PATH
          ? ok({ changed: true, bill: { ...BILL_CLOSED, sessionId: OIDS.session } })
          : ok(BILL_HERE);
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Chiudi tavolo" }));
      fireEvent.click(await screen.findByRole("radio", { name: "Carta" }));
      fireEvent.click(closeButton("Chiudi senza numero"));
      await waitFor(() => expect(closeCalls()).toHaveLength(1));
      expect(closeCalls()[0]!.init?.body).toMatchObject({
        receiptType: "fattura",
        paymentType: "card",
      });
    });

    // VenueSettings requires at least one document (src/lib/venue/settings.ts), so an empty list is a settings failure: the settings
    // message, never a guessed document.
    it("a tenant with no documents gets none guessed: the settings message, no radio (Rule B)", async () => {
      meReply = meWithReceipts([]);
      await openBill();
      fireEvent.click(screen.getByRole("button", { name: "Chiudi tavolo" }));
      expect(await screen.findByText(/^Impostazioni del locale non disponibili/)).toBeTruthy();
      noChoiceRadios();
      expect(closeCalls()).toHaveLength(0);
    });
  });

  it("the bill's markup has no cost, margin, GP or food cost", async () => {
    await openBill();
    expect(document.body.textContent).not.toMatch(/Costo|Margine|Food cost|\bGP\b/);
  });
});

/** Holds the next queueFire until the returned function is called. */
const holdNextFire = () => {
  let release!: () => void;
  const gate = new Promise<void>((resolve) => (release = resolve));
  const fire = bridge.runtime!.queue.queueFire.bind(bridge.runtime!.queue);
  vi.spyOn(bridge.runtime!.queue, "queueFire").mockImplementationOnce(async (input) => {
    await gate;
    return fire(input);
  });
  return async () => {
    await act(async () => release());
  };
};

// QW12 (docs/plans/2026-11-13-ux-quick-wins.md): leaving the table with dishes not sent opens the leave sheet; the guard comes from the shell's
// provider, so the page is rendered inside one here.
describe("Comanda page: leaving with dishes not sent (QW12)", () => {
  const openGuarded = async () => {
    render(createElement(LeaveGuardProvider, null, createElement(OrderPage)));
    await screen.findByRole("heading", { name: "Tavolo 1 (demo)" });
    await waitFor(() => expect(item(SOUP_ITEM.id)).not.toBeNull());
  };
  const back = () => screen.getByRole("link", { name: "← Tavoli" });
  /** Clicks "← Tavoli" and says whether the link's own navigation went ahead. */
  const tapBack = () => fireEvent.click(back());

  it("with one draft ready to go, '← Tavoli' opens the sheet and does not navigate", async () => {
    await openGuarded();
    const event = createEvent.click(back(), { bubbles: true, cancelable: true });
    fireEvent(back(), event);
    expect(event.defaultPrevented).toBe(true);
    expect(push).not.toHaveBeenCalled();
    // The soup is held "a seguire": only the stew counts.
    expect(screen.getByRole("dialog", { name: "1 piatto non inviato" })).toBeTruthy();
    expect(
      within(screen.getByRole("dialog")).getByRole("button", { name: "Invia secondi · 1" }),
    ).toBeTruthy();
  });

  it("'Invia secondi · 1' queues one fire with that id and then goes to /tavoli", async () => {
    await openGuarded();
    tapBack();
    fireEvent.click(
      within(screen.getByRole("dialog")).getByRole("button", { name: "Invia secondi · 1" }),
    );
    const [op] = await queued(1);
    expect(op).toMatchObject({
      kind: "fire",
      payload: { sessionId: OIDS.session, lineIds: [LINE_STEW.id] },
    });
    await waitFor(() => expect(push).toHaveBeenCalledWith("/tavoli"));
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("'Esci comunque' goes to /tavoli at once and sends nothing", async () => {
    await openGuarded();
    tapBack();
    fireEvent.click(screen.getByRole("button", { name: "Esci comunque" }));
    expect(push).toHaveBeenCalledWith("/tavoli");
    expect(await pending()).toHaveLength(0);
  });

  it("'Resta al tavolo' closes the sheet and nothing changes; a second tap on '← Tavoli' asks again", async () => {
    await openGuarded();
    tapBack();
    fireEvent.click(screen.getByRole("button", { name: "Resta al tavolo" }));
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(push).not.toHaveBeenCalled();
    expect(await pending()).toHaveLength(0);
    tapBack();
    expect(screen.getByRole("dialog", { name: "1 piatto non inviato" })).toBeTruthy();
  });

  it("with another course still unsent, sending one keeps the sheet open with the rest, and does not leave", async () => {
    viewReply = ok({ ...ORDER_VIEW, lines: [LINE_STEW, { ...LINE_SOUP, segue: false }] });
    await openGuarded();
    tapBack();
    expect(screen.getByRole("dialog", { name: "2 piatti non inviati" })).toBeTruthy();
    fireEvent.click(
      within(screen.getByRole("dialog")).getByRole("button", { name: "Invia primi · 1" }),
    );
    await queued(1);
    await screen.findByRole("dialog", { name: "1 piatto non inviato" });
    expect(
      within(screen.getByRole("dialog")).queryByRole("button", { name: "Invia primi · 1" }),
    ).toBeNull();
    expect(push).not.toHaveBeenCalled();
    fireEvent.click(
      within(screen.getByRole("dialog")).getByRole("button", { name: "Invia secondi · 1" }),
    );
    await waitFor(() => expect(push).toHaveBeenCalledWith("/tavoli"));
  });

  it("with nothing unsent, '← Tavoli' goes at once: no sheet, the click is not stopped", async () => {
    viewReply = ok({
      ...ORDER_VIEW,
      lines: [{ ...LINE_STEW, state: "fired" as const }, LINE_SOUP],
    });
    await openGuarded();
    const event = createEvent.click(back(), { bubbles: true, cancelable: true });
    fireEvent(back(), event);
    expect(event.defaultPrevented).toBe(false);
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("a ctrl-click on '← Tavoli' (a new tab) is never intercepted", async () => {
    await openGuarded();
    const event = createEvent.click(back(), { bubbles: true, cancelable: true, ctrlKey: true });
    fireEvent(back(), event);
    expect(event.defaultPrevented).toBe(false);
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  describe("a failed or repeated 'Invia' in the sheet", () => {
    const failNextFire = () =>
      vi.spyOn(bridge.runtime!.queue, "queueFire").mockRejectedValueOnce(new Error("storage"));

    it("on the Conto tab, a failed send is said inside the sheet and the waiter stays", async () => {
      await openGuarded();
      fireEvent.click(screen.getByRole("tab", { name: "Conto" }));
      await screen.findByText("Totale (IVA inclusa)");
      failNextFire();
      tapBack();
      fireEvent.click(
        within(screen.getByRole("dialog")).getByRole("button", { name: "Invia secondi · 1" }),
      );
      const dialog = await screen.findByRole("dialog", { name: "1 piatto non inviato" });
      expect((await within(dialog).findByRole("alert")).textContent).toBe(
        "Qualcosa è andato storto. Riprova tra poco.",
      );
      expect(push).not.toHaveBeenCalled();
      // Nothing was queued, and the buttons are usable again.
      expect(await pending()).toHaveLength(0);
      expect(
        (
          within(screen.getByRole("dialog")).getByRole("button", {
            name: "Invia secondi · 1",
          }) as HTMLButtonElement
        ).disabled,
      ).toBe(false);
    });

    it("a later successful send clears the message and leaves", async () => {
      await openGuarded();
      failNextFire();
      tapBack();
      fireEvent.click(
        within(screen.getByRole("dialog")).getByRole("button", { name: "Invia secondi · 1" }),
      );
      await within(await screen.findByRole("dialog")).findByRole("alert");
      fireEvent.click(
        within(screen.getByRole("dialog")).getByRole("button", { name: "Invia secondi · 1" }),
      );
      await waitFor(() => expect(push).toHaveBeenCalledWith("/tavoli"));
    });

    it("the message is gone when the sheet is opened again", async () => {
      await openGuarded();
      failNextFire();
      tapBack();
      fireEvent.click(
        within(screen.getByRole("dialog")).getByRole("button", { name: "Invia secondi · 1" }),
      );
      await within(await screen.findByRole("dialog")).findByRole("alert");
      fireEvent.click(screen.getByRole("button", { name: "Resta al tavolo" }));
      tapBack();
      expect(within(screen.getByRole("dialog")).queryByRole("alert")).toBeNull();
    });

    it("a double tap on 'Invia' queues one fire, not two", async () => {
      await openGuarded();
      const fire = vi.spyOn(bridge.runtime!.queue, "queueFire");
      tapBack();
      const button = within(screen.getByRole("dialog")).getByRole("button", {
        name: "Invia secondi · 1",
      });
      fireEvent.click(button);
      fireEvent.click(button);
      await waitFor(() => expect(push).toHaveBeenCalledWith("/tavoli"));
      expect(fire).toHaveBeenCalledTimes(1);
      expect(await pending()).toHaveLength(1);
    });

    it("'Resta al tavolo' tapped while the send is in flight keeps the waiter at the table", async () => {
      await openGuarded();
      const release = holdNextFire();
      tapBack();
      fireEvent.click(
        within(screen.getByRole("dialog")).getByRole("button", { name: "Invia secondi · 1" }),
      );
      fireEvent.click(screen.getByRole("button", { name: "Resta al tavolo" }));
      await release();
      await queued(1);
      expect(push).not.toHaveBeenCalled();
      expect(screen.queryByRole("dialog")).toBeNull();
    });

    it("'Esci comunque' tapped while the send is in flight leaves once, not twice", async () => {
      await openGuarded();
      const release = holdNextFire();
      tapBack();
      fireEvent.click(
        within(screen.getByRole("dialog")).getByRole("button", { name: "Invia secondi · 1" }),
      );
      fireEvent.click(screen.getByRole("button", { name: "Esci comunque" }));
      expect(push).toHaveBeenCalledTimes(1);
      await release();
      await queued(1);
      expect(push).toHaveBeenCalledTimes(1);
    });
  });

  it("when a colleague sends the last dish while the sheet is open, the sheet goes, and no stale one comes back", async () => {
    await openGuarded();
    tapBack();
    expect(screen.getByRole("dialog", { name: "1 piatto non inviato" })).toBeTruthy();
    // The stew is fired by someone else: nothing is left unsent.
    viewReply = ok({
      ...ORDER_VIEW,
      lines: [{ ...LINE_STEW, state: "fired" as const }, LINE_SOUP],
    });
    await act(async () => {
      document.dispatchEvent(new Event("visibilitychange"));
    });
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    // A new unsent dish appears later: the person did not ask to leave again, so no sheet pops up by itself.
    viewReply = ok(ORDER_VIEW);
    await act(async () => {
      document.dispatchEvent(new Event("visibilitychange"));
    });
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Comanda · 2 righe · 1 da inviare" })).toBeTruthy(),
    );
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(push).not.toHaveBeenCalled();
  });

  it("'Resta al tavolo' puts the focus back on '← Tavoli'", async () => {
    await openGuarded();
    back().focus();
    tapBack();
    fireEvent.click(screen.getByRole("button", { name: "Resta al tavolo" }));
    expect(document.activeElement).toBe(back());
  });

  // The header band's own exits, on the real page inside the real shell: they ask the guard like '← Tavoli' does.
  describe("the header's exits, inside the shell", () => {
    const replace = vi.fn();
    const realLocation = window.location;
    beforeEach(() => {
      replace.mockClear();
      Object.defineProperty(window, "location", { value: { replace }, configurable: true });
    });
    afterEach(() => {
      Object.defineProperty(window, "location", { value: realLocation, configurable: true });
    });
    const openInShell = async () => {
      render(
        createElement(
          LeaveGuardProvider,
          null,
          createElement(
            AppShellView,
            {
              pathname: "/tavoli/comanda",
              state: {
                status: "ok",
                me: {
                  user: { id: DEMO.id, displayName: DEMO.displayName, role: "waiter" },
                  tenant: { id: "b0000000-0000-4000-8000-000000000001", name: "Osteria Demo" },
                  settings: ME_SETTINGS,
                },
              },
            },
            createElement(OrderPage),
          ),
        ),
      );
      await waitFor(() => expect(item(SOUP_ITEM.id)).not.toBeNull());
    };
    const band = () => within(screen.getByRole("banner"));
    // «Esci» is at the bottom of the ☰ drawer since the menu drawer (founder 2026-12-03), which the band opens first.
    const esciButton = () => {
      fireEvent.click(band().getByRole("button", { name: "Apri il menu" }));
      return within(screen.getByRole("dialog", { name: "Menu" })).getByRole("button", {
        name: "Esci",
      });
    };
    const logoutCalls = () => writes().filter((c) => c.path === "/api/auth/logout");

    it("'Esci' opens the sheet and signs nobody out; 'Esci comunque' then signs out", async () => {
      await openInShell();
      fireEvent.click(esciButton());
      expect(screen.getByRole("dialog", { name: "1 piatto non inviato" })).toBeTruthy();
      expect(logoutCalls()).toHaveLength(0);
      fireEvent.click(screen.getByRole("button", { name: "Esci comunque" }));
      await waitFor(() => expect(logoutCalls()).toHaveLength(1));
      await waitFor(() => expect(replace).toHaveBeenCalledWith("/"));
    });

    it("the wordmark opens the sheet and goes nowhere; 'Esci comunque' then goes Home", async () => {
      await openInShell();
      const mark = band().getByRole("link", { name: "Osteria Dei Rossi, Home" });
      const event = createEvent.click(mark, { bubbles: true, cancelable: true });
      fireEvent(mark, event);
      expect(event.defaultPrevented).toBe(true);
      expect(push).not.toHaveBeenCalled();
      expect(screen.getByRole("dialog", { name: "1 piatto non inviato" })).toBeTruthy();
      fireEvent.click(screen.getByRole("button", { name: "Esci comunque" }));
      expect(push).toHaveBeenCalledWith("/");
    });

    it("'Resta al tavolo' after 'Esci' returns the focus to the 'Esci' button", async () => {
      await openInShell();
      const esci = esciButton();
      esci.focus();
      fireEvent.click(esci);
      fireEvent.click(screen.getByRole("button", { name: "Resta al tavolo" }));
      expect(document.activeElement).toBe(esci);
    });
  });

  // The guard is only registered when the sheet can be shown: the loading, failed and forbidden screens render no sheet, so an exit
  // there must never be swallowed.
  describe("where the sheet cannot be shown", () => {
    const openBare = async () => {
      render(createElement(LeaveGuardProvider, null, createElement(OrderPage)));
      await screen.findByRole("heading", { name: "Tavolo 1 (demo)" });
    };
    const tapAndSeeIfStopped = () => {
      const event = createEvent.click(back(), { bubbles: true, cancelable: true });
      fireEvent(back(), event);
      return event.defaultPrevented;
    };

    it("with the menu still loading, '← Tavoli' goes at once, and no sheet pops up when the menu arrives", async () => {
      let release: (result: Result) => void = () => {};
      menuHold = new Promise((resolve) => (release = resolve));
      await openBare();
      expect(screen.getByText("Caricamento…")).toBeTruthy();
      expect(tapAndSeeIfStopped()).toBe(false);
      expect(screen.queryByRole("dialog")).toBeNull();
      await act(async () => release(ok(MENU)));
      await waitFor(() => expect(item(SOUP_ITEM.id)).not.toBeNull());
      expect(screen.queryByRole("dialog")).toBeNull();
    });

    it("with the menu failed, '← Tavoli' goes at once and no sheet appears", async () => {
      menuReply = {
        ok: false,
        status: 500,
        error: { code: "internal", message: "Qualcosa non ha funzionato." },
      };
      await openBare();
      await waitFor(() => expect(reads("/api/menu")).toHaveLength(1));
      expect(item(SOUP_ITEM.id)).toBeNull();
      expect(tapAndSeeIfStopped()).toBe(false);
      expect(screen.queryByRole("dialog")).toBeNull();
    });

    it("when the table is forbidden, '← Tavoli' goes at once and no sheet appears", async () => {
      await openGuarded();
      // The order was read (a draft is unsent); then the poll is refused.
      viewReply = { ok: false, status: 403, error: { code: "forbidden", message: "x" } };
      await act(async () => {
        document.dispatchEvent(new Event("visibilitychange"));
      });
      await waitFor(() => expect(screen.queryByRole("button", { name: /^Comanda/ })).toBeNull());
      expect(tapAndSeeIfStopped()).toBe(false);
      expect(screen.queryByRole("dialog")).toBeNull();
    });
  });

  it("the bar says how many are unsent, and the sheet's count follows the outbox", async () => {
    await openGuarded();
    expect(screen.getByRole("button", { name: "Comanda · 2 righe · 1 da inviare" })).toBeTruthy();
  });
});

// W1 (docs/plans/2026-11-14-ux-p3-sala.md): the sticky bar's primary sends a course from the comanda itself.
describe("Comanda page: the sticky bar (W1)", () => {
  const bar = () => document.querySelector('[data-slot="sticky-action-bar"]') as HTMLElement;
  const primary = () => within(bar()).getByRole("button", { name: "Invia secondi · 1" });
  const summary = () => within(bar()).getByRole("button", { name: /^Comanda/ });
  it("(6) 'Invia secondi · 1' queues one fire with that line's id", async () => {
    await open();
    fireEvent.click(primary());
    const [op] = await queued(1);
    expect(op).toMatchObject({
      kind: "fire",
      payload: { sessionId: OIDS.session, lineIds: [LINE_STEW.id] },
    });
  });

  it("(7) a double tap queues one fire", async () => {
    await open();
    const release = holdNextFire();
    const fire = vi.mocked(bridge.runtime!.queue.queueFire);
    const button = primary();
    // Both taps land before React re-renders, so only the ref guard (not the disabled button) can stop the second.
    act(() => {
      button.click();
      button.click();
    });
    expect(within(bar()).getByRole("button", { name: "Invio…" })).toHaveProperty("disabled", true);
    await release();
    await queued(1);
    expect(fire).toHaveBeenCalledTimes(1);
  });

  it("(8) a rejected queueFire is said, and the button is enabled again", async () => {
    await open();
    vi.spyOn(bridge.runtime!.queue, "queueFire").mockRejectedValueOnce(new Error("storage"));
    fireEvent.click(primary());
    expect(await screen.findByText("Qualcosa è andato storto. Riprova tra poco.")).toBeTruthy();
    await waitFor(() => expect(primary()).toHaveProperty("disabled", false));
  });

  it("(9) after the send the bar has no primary and focus is on the summary", async () => {
    await open();
    primary().focus();
    fireEvent.click(primary());
    await queued(1);
    await waitFor(() => expect(within(bar()).queryByRole("button", { name: /^Invi/ })).toBeNull());
    expect(document.activeElement).toBe(summary());
  });

  it("(10) offline, on a table only this phone knows, the primary is enabled", async () => {
    viewReply = {
      ok: false,
      status: 0,
      error: { code: "network", message: "Connessione assente." },
    };
    await bridge.runtime!.queue.queueOpenTable({
      tableId: OIDS.table,
      tableName: "Tavolo 3 (demo)",
      sessionId: OIDS.session,
      covers: 2,
    });
    render(createElement(OrderPage));
    await screen.findByRole("heading", { name: "Tavolo 3 (demo)" });
    await waitFor(() => expect(item(SOUP_ITEM.id)).not.toBeNull());
    fireEvent.click(item(SOUP_ITEM.id));
    const send = await within(bar()).findByRole("button", { name: /^Invia/ });
    expect(send).toHaveProperty("disabled", false);
  });
});

// P2b-5 (Direct comanda, D13): lines first, menu second, one primary.
describe("Comanda page: lines first (P2b-5)", () => {
  const follows = (a: Element, b: Element) =>
    Boolean(a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING);

  it("shows the lines on arrival, above the course tabs, which are above the menu", async () => {
    await open();
    const title = screen.getByRole("heading", { level: 2, name: "Comanda" });
    const courseTabs = screen.getByRole("tablist", { name: "Portate" });
    expect(follows(title, row(LINE_STEW.id))).toBe(true);
    expect(follows(row(LINE_STEW.id), courseTabs)).toBe(true);
    expect(follows(courseTabs, item(SOUP_ITEM.id))).toBe(true);
  });

  it("with drafts to send, the bar's 'Invia' is the only bg-accent in the order view", async () => {
    viewReply = ok({
      ...ORDER_VIEW,
      lines: [{ ...LINE_STEW, state: "draft" as const }, LINE_SOUP],
    });
    await open();
    expect(screen.getAllByRole("button", { name: /^Invia/ }).length).toBeGreaterThanOrEqual(2);
    const green = document.body.querySelectorAll(".bg-accent");
    expect(green).toHaveLength(1);
    expect(green[0]!.closest('[data-slot="sticky-action-bar"]')).not.toBeNull();
  });
});

// P2b-4 (D15): the table's actions live in the comanda's header. Each write is the existing PATCH, then ONE more read of the order: no timer
// is advanced, so a poll cannot be the one that answers.
describe("Comanda page: the header's table actions (P2b-4)", () => {
  const PATCH_PATH = `/api/table-sessions/${OIDS.session}`;
  const patches = () => calls.filter((c) => c.path === PATCH_PATH && c.init?.method === "PATCH");

  it("'Conto richiesto' is one PATCH of billRequested, then one more read of the order", async () => {
    await open();
    const before = reads(LINES).length;
    fireEvent.click(screen.getByRole("button", { name: "Conto richiesto" }));
    await waitFor(() => expect(patches()).toHaveLength(1));
    expect(patches()[0]!.init!.body).toEqual({ billRequested: true });
    await waitFor(() => expect(reads(LINES)).toHaveLength(before + 1));
    expect(
      (screen.getByRole("button", { name: "Conto richiesto" }) as HTMLButtonElement).disabled,
    ).toBe(false);
  });

  it("'Salva coperti' is one PATCH of covers, then one more read of the order", async () => {
    await open();
    const before = reads(LINES).length;
    fireEvent.click(screen.getByRole("button", { name: "Tavolo: altre azioni" }));
    fireEvent.change(screen.getByLabelText("Coperti"), { target: { value: "6" } });
    fireEvent.click(screen.getByRole("button", { name: "Salva coperti" }));
    await waitFor(() => expect(patches()).toHaveLength(1));
    expect(patches()[0]!.init!.body).toEqual({ covers: 6 });
    await waitFor(() => expect(reads(LINES)).toHaveLength(before + 1));
    await waitFor(() =>
      expect(
        screen.getByRole("button", { name: "Tavolo: altre azioni" }).getAttribute("aria-expanded"),
      ).toBe("false"),
    );
  });

  it("a refused PATCH is said under the header, with no further read of the order", async () => {
    patchReply = {
      ok: false,
      status: 409,
      error: { code: "session_closed", message: "Il tavolo è già chiuso." },
    };
    await open();
    const before = reads(LINES).length;
    fireEvent.click(screen.getByRole("button", { name: "Conto richiesto" }));
    expect((await screen.findByRole("alert")).textContent).toBe("Il tavolo è già chiuso.");
    expect(reads(LINES)).toHaveLength(before);
  });

  it("offline, 'Conto richiesto' is off and 'Tavolo ▾' opens a card whose covers controls are off, 'Serve la connessione' said once (P2c-4)", async () => {
    Object.defineProperty(navigator, "onLine", { configurable: true, value: false });
    try {
      await open();
      expect(
        (screen.getByRole("button", { name: "Conto richiesto" }) as HTMLButtonElement).disabled,
      ).toBe(true);
      const more = screen.getByRole("button", { name: "Tavolo: altre azioni" });
      expect((more as HTMLButtonElement).disabled).toBe(false);
      expect(screen.getAllByText("Serve la connessione")).toHaveLength(1);
      fireEvent.click(more);
      expect(
        (screen.getByRole("button", { name: "Salva coperti" }) as HTMLButtonElement).disabled,
      ).toBe(true);
      expect((screen.getByLabelText("Coperti") as HTMLInputElement).disabled).toBe(true);
      expect(screen.getAllByText("Serve la connessione")).toHaveLength(1);
    } finally {
      Object.defineProperty(navigator, "onLine", { configurable: true, value: true });
    }
  });

  it("a closed table has neither header control", async () => {
    viewReply = ok({
      ...ORDER_VIEW,
      session: { ...ORDER_VIEW.session, closed: true, status: "closed" },
    });
    billReply = () => ok({ ...BILL_CLOSED, sessionId: OIDS.session });
    render(createElement(OrderPage));
    await screen.findByText("Tavolo chiuso · Scontrino 0012-0034 · Carta");
    expect(screen.queryByRole("button", { name: "Conto richiesto" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Tavolo: altre azioni" })).toBeNull();
  });
});
