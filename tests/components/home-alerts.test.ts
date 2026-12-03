// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { HomeAlertsView } from "@/components/home/home-alerts";
import type { AlertItem } from "@/server/alerts/list";

afterEach(cleanup);

// M25b step 13 (plan §3.1.7): the Home strip of open alerts. Pure view: the page owns the reads. Fixture values are fake.
const alert = (n: number, over: Partial<AlertItem> = {}): AlertItem => ({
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
  ...over,
});
function show(props: Partial<Parameters<typeof HomeAlertsView>[0]> = {}) {
  const onAcknowledge = vi.fn();
  const view = render(
    createElement(HomeAlertsView, {
      status: "ok",
      alerts: [alert(1), alert(2), alert(3)],
      busyId: null,
      error: null,
      onAcknowledge,
      ...props,
    }),
  );
  return { ...view, onAcknowledge };
}

// Re-pinned on purpose (Home «Notifiche», founder 2026-12-03): the strip became the «Notifiche» box: no badge, no empty state (nothing renders
// without an open alert), at most five rows, «Vedi tutte» to /avvisi.
describe("HomeAlertsView", () => {
  it("is a section headed Notifiche, with one /avvisi row per alert", () => {
    const { container } = show();
    const section = container.querySelector("section")!;
    expect(within(section).getByRole("heading", { level: 2, name: "Notifiche" })).toBeTruthy();
    expect(section.querySelectorAll("li")).toHaveLength(3);
    expect(within(section).getAllByRole("button", { name: "Ho visto" })).toHaveLength(3);
  });

  it("gives each alert with a target its «Apri» link, and the link to all with Vedi tutte", () => {
    show({ alerts: [alert(1, { href: "/magazzino" }), alert(2)] });
    expect(screen.getAllByRole("link", { name: "Apri" })).toHaveLength(1);
    expect(screen.getByRole("link", { name: "Apri" }).getAttribute("href")).toBe("/magazzino");
    expect(screen.getByRole("link", { name: "Vedi tutte" }).getAttribute("href")).toBe("/avvisi");
  });

  it("renders the five rows it is given, and no sixth", () => {
    const { container } = show({ alerts: [1, 2, 3, 4, 5].map((n) => alert(n)) });
    expect(container.querySelectorAll("li")).toHaveLength(5);
  });

  it.each(["ok", "loading", "idle"] as const)(
    "renders nothing at all with no open alert (status %s): no heading, no empty state, no link",
    (status) => {
      const { container } = show({ status, alerts: [] });
      expect(container.innerHTML).toBe("");
    },
  );

  it("renders nothing while loading even if stale rows are passed", () => {
    const { container } = show({ status: "loading", alerts: [alert(1)] });
    expect(container.innerHTML).toBe("");
  });

  it("says so when the read failed (not the same as no alerts), and still links to /avvisi", () => {
    show({ status: "error", alerts: [], error: "Gli avvisi non sono disponibili." });
    expect(screen.getByRole("alert").textContent).toBe("Gli avvisi non sono disponibili.");
    expect(screen.getByRole("link", { name: "Vedi tutte" }).getAttribute("href")).toBe("/avvisi");
  });

  it("reports the id of the alert whose Ho visto was pressed", () => {
    const { onAcknowledge } = show();
    fireEvent.click(screen.getAllByRole("button", { name: "Ho visto" })[1]!);
    expect(onAcknowledge).toHaveBeenCalledWith(alert(2).id);
  });

  it("disables only the busy row's button", () => {
    show({ busyId: alert(1).id });
    const buttons = screen.getAllByRole("button", { name: "Ho visto" }) as HTMLButtonElement[];
    expect(buttons.map((b) => b.disabled)).toEqual([true, false, false]);
  });

  it("shows the acknowledgement error above the rows", () => {
    show({ error: "Non riuscito." });
    expect(screen.getByRole("alert").textContent).toBe("Non riuscito.");
  });

  it("shows no euro sign", () => {
    const { container } = show();
    expect(container.textContent).not.toContain("€");
  });
});
