// @vitest-environment jsdom
import { createElement } from "react";
import {
  act,
  cleanup,
  fireEvent,
  render,
  renderHook,
  screen,
  waitFor,
} from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ComandaPrint } from "@/components/print/comanda-print";
import { ComandaTicket } from "@/components/print/comanda-ticket";
import { useComandaAutoPrint } from "@/components/print/use-comanda-autoprint";
import { TicketCard } from "@/app/(owner)/cucina/ticket-card";
import type { OutcomeRecord } from "@/lib/sync/types";
import { KIDS, KITCHEN_TICKETS } from "../helpers/kitchen-data";

// Comanda printing PR 2 (plan 2026-12-13 §6, ADR-052). jsdom has no print sheet: print() is a stub, and layout heights are 0.
const [stew, soup] = KITCHEN_TICKETS.tickets;

function setDevice() {
  window.matchMedia = vi.fn().mockImplementation((query: string) => ({
    matches: false,
    media: query,
    addEventListener: () => undefined,
    removeEventListener: () => undefined,
  })) as unknown as typeof window.matchMedia;
}

beforeEach(setDevice);
afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

describe("ComandaTicket", () => {
  it("prints the kitchen's heading and every line in its words: quantity, note, sharing, void", () => {
    render(createElement(ComandaTicket, { ticket: stew! }));
    const ticket = screen.getByTestId("comanda-ticket");
    expect(ticket.textContent).toContain("Tavolo 1 (demo)");
    expect(ticket.textContent).toContain("1ª uscita · 4 coperti");
    expect(ticket.textContent).toContain("20:31 · Cameriere Demo");
    expect(ticket.querySelector(`[data-line-id="${KIDS.line1}"]`)!.textContent).toContain(
      "2 × Spezzatino con polenta (demo)",
    );
    expect(ticket.querySelector(`[data-line-id="${KIDS.line1}"]`)!.textContent).toContain(
      "senza cipolla",
    );
    expect(ticket.querySelector(`[data-line-id="${KIDS.line2}"]`)!.textContent).toContain(
      "Da dividere",
    );
    expect(ticket.textContent).not.toMatch(/€|RISTAMPA/);
  });

  it("a voided dish is struck through with its reason", () => {
    const voided = stew!.lines.find((line) => line.voided);
    render(createElement(ComandaTicket, { ticket: stew! }));
    const row = screen
      .getByTestId("comanda-ticket")
      .querySelector(`[data-line-id="${voided!.id}"]`)!;
    expect((row.querySelector("p") as HTMLElement).style.textDecoration).toBe("line-through");
    expect(row.textContent).toMatch(/Stornato · /);
  });

  it("an addition and a reprint say so", () => {
    render(
      createElement(ComandaTicket, {
        ticket: { ...soup!, addition: true },
        reprintLabel: "RISTAMPA",
      }),
    );
    const text = screen.getByTestId("comanda-ticket").textContent!;
    expect(text).toContain("AGGIUNTA");
    expect(text.startsWith("RISTAMPA")).toBe(true);
  });
});

describe("ComandaPrint", () => {
  it("puts one 62 mm page per ticket in the print sheet, with the scaled @page, and a bar with the button", async () => {
    vi.spyOn(window, "print").mockImplementation(() =>
      window.dispatchEvent(new Event("beforeprint")),
    );
    render(
      createElement(ComandaPrint, {
        tickets: [stew!, soup!],
        scalePct: 100,
        onClose: () => undefined,
      }),
    );
    const sheet = await waitFor(() => {
      const el = document.body.querySelector(":scope > [data-print-sheet]");
      expect(el).not.toBeNull();
      return el as HTMLElement;
    });
    // jsdom has no layout: the measured height is 0, so the page is the 30 mm minimum.
    expect(sheet.querySelector("style")!.textContent).toContain("@page{size:62mm 30mm;margin:0}");
    expect(sheet.querySelectorAll("[data-print-page]")).toHaveLength(2);
    expect(screen.getByRole("dialog", { name: "Stampa della comanda" }).textContent).toContain(
      "2 comande pronte",
    );
    expect(window.print).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Stampa comanda" }));
    await waitFor(() => expect(window.print).toHaveBeenCalledTimes(1));
  });

  it("auto: opens the print sheet once by itself; «Chiudi» closes", async () => {
    vi.spyOn(window, "print").mockImplementation(() =>
      window.dispatchEvent(new Event("beforeprint")),
    );
    const onClose = vi.fn();
    render(createElement(ComandaPrint, { tickets: [stew!], scalePct: 100, auto: true, onClose }));
    await waitFor(() => expect(window.print).toHaveBeenCalledTimes(1));
    expect(screen.getByRole("dialog").textContent).toContain("Comanda pronta: Tavolo 1 (demo)");
    fireEvent.click(screen.getByRole("button", { name: "Chiudi" }));
    expect(onClose).toHaveBeenCalledTimes(1);
    expect(window.print).toHaveBeenCalledTimes(1);
  });

  it("the measure box renders the same styled ticket as the paper (font, line height, padding)", async () => {
    render(
      createElement(ComandaPrint, { tickets: [stew!], scalePct: 100, onClose: () => undefined }),
    );
    const sheet = await waitFor(
      () => document.body.querySelector(":scope > [data-print-sheet]") as HTMLElement,
    );
    const measured = screen
      .getByTestId("comanda-measure")
      .querySelector("[data-testid=comanda-ticket]") as HTMLElement;
    const printed = sheet.querySelector("[data-testid=comanda-ticket]") as HTMLElement;
    expect(measured.getAttribute("style")).toBe(printed.getAttribute("style"));
    expect(printed.style.fontFamily).toContain("system-ui");
    expect(printed.style.lineHeight).toBe("1.2");
  });

  it("a reprint is marked RISTAMPA on the paper", async () => {
    render(
      createElement(ComandaPrint, {
        tickets: [stew!],
        scalePct: 100,
        reprint: true,
        onClose: () => undefined,
      }),
    );
    const sheet = await waitFor(
      () => document.body.querySelector(":scope > [data-print-sheet]") as HTMLElement,
    );
    expect(sheet.textContent).toContain("RISTAMPA");
  });
});

describe("TicketCard «Ristampa»", () => {
  const base = {
    ticket: stew!,
    pending: new Set<string>(),
    blocked: false,
    onTapLine: () => undefined,
    onClose: () => undefined,
  };

  it("hands the card's ticket to onReprint", () => {
    const onReprint = vi.fn();
    render(createElement(TicketCard, { ...base, onReprint }));
    fireEvent.click(
      screen.getByRole("button", { name: "Ristampa la comanda di Tavolo 1 (demo), 1ª uscita" }),
    );
    expect(onReprint).toHaveBeenCalledWith(stew);
  });

  it("without onReprint there is no button", () => {
    render(createElement(TicketCard, base));
    expect(screen.queryByRole("button", { name: /Ristampa/ })).toBeNull();
  });
});

describe("useComandaAutoPrint", () => {
  const outcome = (
    opId: string,
    status: OutcomeRecord["status"],
    settledAt: number,
  ): OutcomeRecord => ({
    opId,
    seq: 1,
    kind: "fire",
    userId: "u",
    scope: { sessionId: "s" },
    label: {},
    clientTs: "2026-12-17T10:00:00Z",
    status,
    settledAt,
    seen: false,
  });
  let now = 1_000_000;
  beforeEach(() => {
    now = 1_000_000;
    vi.spyOn(Date, "now").mockImplementation(() => now);
    Object.defineProperty(window.navigator, "onLine", { value: true, configurable: true });
  });

  const hook = (enabled = true) =>
    renderHook(({ outcomes }) => useComandaAutoPrint(enabled, outcomes), {
      initialProps: { outcomes: [] as OutcomeRecord[] },
    });

  it("an applied send of this tab within 20 s becomes an automatic job with its lines", () => {
    const { result, rerender } = hook();
    act(() => result.current.remember(["op1"], ["l1", "l2"]));
    rerender({ outcomes: [outcome("op1", "applied", now + 2_000)] });
    expect(result.current.job).toMatchObject({ lineIds: ["l1", "l2"], mode: "auto" });
  });

  it("an outcome already in before the queue call returned still prints", () => {
    const { result, rerender } = hook();
    rerender({ outcomes: [outcome("op1", "applied", now + 500)] });
    act(() => result.current.remember(["op1"], ["l1"]));
    expect(result.current.job).toMatchObject({ lineIds: ["l1"], mode: "auto" });
  });

  it("applied after 20 s (a replay): nothing", () => {
    const { result, rerender } = hook();
    act(() => result.current.remember(["op1"], ["l1"]));
    rerender({ outcomes: [outcome("op1", "applied", now + 25_000)] });
    expect(result.current.job).toBeNull();
  });

  it("a send queued offline: never remembered, so nothing when it is replayed", () => {
    Object.defineProperty(window.navigator, "onLine", { value: false, configurable: true });
    const { result, rerender } = hook();
    act(() => result.current.remember(["op1"], ["l1"]));
    rerender({ outcomes: [outcome("op1", "applied", now + 1_000)] });
    expect(result.current.job).toBeNull();
  });

  it("the venue switch off: nothing", () => {
    const { result, rerender } = hook(false);
    act(() => result.current.remember(["op1"], ["l1"]));
    rerender({ outcomes: [outcome("op1", "applied", now + 1_000)] });
    expect(result.current.job).toBeNull();
  });

  it("a send this tab did not queue (another phone, an older op): nothing", () => {
    const { result, rerender } = hook();
    rerender({ outcomes: [outcome("other", "applied", now + 1_000)] });
    expect(result.current.job).toBeNull();
  });

  it("a page in the background when the send settles: nothing", () => {
    const hidden = vi.spyOn(document, "visibilityState", "get").mockReturnValue("hidden");
    const { result, rerender } = hook();
    act(() => result.current.remember(["op1"], ["l1"]));
    rerender({ outcomes: [outcome("op1", "applied", now + 1_000)] });
    expect(result.current.job).toBeNull();
    hidden.mockRestore();
  });

  it("each job has a new id", () => {
    const { result, rerender } = hook();
    act(() => result.current.remember(["op1"], ["l1"]));
    rerender({ outcomes: [outcome("op1", "applied", now + 1_000)] });
    const first = result.current.job!.id;
    act(() => result.current.remember(["op2"], ["l2"]));
    rerender({
      outcomes: [outcome("op1", "applied", now + 1_000), outcome("op2", "applied", now + 1_500)],
    });
    expect(result.current.job!.id).not.toBe(first);
  });

  it("a rejected send: nothing, and it is forgotten", () => {
    const { result, rerender } = hook();
    act(() => result.current.remember(["op1"], ["l1"]));
    rerender({ outcomes: [outcome("op1", "rejected", now + 1_000)] });
    rerender({ outcomes: [outcome("op1", "applied", now + 2_000)] });
    expect(result.current.job).toBeNull();
  });
});
