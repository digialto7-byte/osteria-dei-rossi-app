import { describe, expect, it } from "vitest";
import { firedLine, ticketHeading } from "@/lib/kitchen/kitchen-view";
import {
  AUTO_PRINT_WINDOW_MS,
  comandaPrintUrl,
  comandaView,
  shouldAutoPrint,
} from "@/lib/printing/comanda-view";
import { KITCHEN_TICKETS } from "../../helpers/kitchen-data";

// Comanda printing PR 2 (plan 2026-12-13 §6): the paper says what the kitchen screen says, and prints by itself only after an applied send of this tab.
const [stew] = KITCHEN_TICKETS.tickets;

describe("comandaView", () => {
  it("uses the kitchen screen's own words for the heading and every line (no second formula)", () => {
    const view = comandaView(stew!);
    const heading = ticketHeading(stew!);
    expect([view.table, view.covers, view.uscita, view.addition, view.sent]).toEqual([
      heading.table,
      heading.covers,
      heading.course,
      heading.segueBadge,
      heading.sent,
    ]);
    stew!.lines.forEach((line, index) => {
      const { id, sharedText, ...rest } = view.lines[index]!;
      expect(id).toBe(line.id);
      expect(rest).toEqual(firedLine(line));
      expect(sharedText).toBe(line.isShared ? "Da dividere" : null);
    });
  });

  it("an addition says so", () => {
    expect(comandaView({ ...stew!, addition: true }).addition).toBe("Aggiunta");
  });

  it("no euro value anywhere", () => {
    expect(JSON.stringify(comandaView(stew!))).not.toMatch(/€|price|cost/i);
  });
});

describe("shouldAutoPrint", () => {
  const base = {
    enabled: true,
    status: "applied",
    queuedAt: 1_000,
    settledAt: 3_000,
    visible: true,
  };

  it("an applied send of this tab, in time and in view: prints", () => {
    expect(shouldAutoPrint(base)).toBe(true);
    expect(shouldAutoPrint({ ...base, settledAt: base.queuedAt + AUTO_PRINT_WINDOW_MS })).toBe(
      true,
    );
  });

  it("the venue switch off: never", () => {
    expect(shouldAutoPrint({ ...base, enabled: false })).toBe(false);
  });

  it.each(["conflict", "rejected", "duplicate", "dropped"])(
    "a %s send: never (the server did not apply it now)",
    (status) => {
      expect(shouldAutoPrint({ ...base, status })).toBe(false);
    },
  );

  it("applied later than 20 s (a sync replay after being offline): nothing by itself", () => {
    expect(shouldAutoPrint({ ...base, settledAt: base.queuedAt + AUTO_PRINT_WINDOW_MS + 1 })).toBe(
      false,
    );
  });

  it("a page in the background: nothing", () => {
    expect(shouldAutoPrint({ ...base, visible: false })).toBe(false);
  });

  it("a clock that went backwards: nothing", () => {
    expect(shouldAutoPrint({ ...base, settledAt: base.queuedAt - 1 })).toBe(false);
  });
});

describe("comandaPrintUrl", () => {
  it("lists the distinct ids, at most 50", () => {
    expect(comandaPrintUrl(["a", "b", "a"])).toBe("/api/kitchen/tickets/print?lines=a,b");
    const many = Array.from({ length: 60 }, (_, i) => `id${i}`);
    expect(comandaPrintUrl(many).split("=")[1]!.split(",")).toHaveLength(50);
  });
});
