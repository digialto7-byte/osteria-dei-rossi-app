// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { KITCHEN_TICKETS } from "../helpers/kitchen-data";

// Comanda printing PR 2: the job reads /api/kitchen/tickets/print; an automatic job that finds nothing goes quietly, a «Ristampa» says why.
const apiJson = vi.fn();
vi.mock("@/lib/api/client", () => ({ apiJson: (...args: unknown[]) => apiJson(...args) }));
const { ComandaPrintJob } = await import("@/components/print/comanda-print-job");

window.matchMedia = vi.fn().mockImplementation((query: string) => ({
  matches: false,
  media: query,
  addEventListener: () => undefined,
  removeEventListener: () => undefined,
})) as unknown as typeof window.matchMedia;

afterEach(() => {
  cleanup();
  apiJson.mockReset();
  vi.restoreAllMocks();
});

const show = (mode: "auto" | "reprint", onClose = vi.fn()) => {
  render(
    createElement(ComandaPrintJob, {
      job: { id: 1, lineIds: ["l1", "l2"], mode },
      scalePct: 100,
      onClose,
    }),
  );
  return onClose;
};

describe("ComandaPrintJob", () => {
  it("reads the tickets of the lines and shows the comanda", async () => {
    apiJson.mockResolvedValueOnce({
      ok: true,
      status: 200,
      data: { tickets: [KITCHEN_TICKETS.tickets[0]] },
    });
    show("reprint");
    await waitFor(() =>
      expect(screen.getByRole("dialog").textContent).toContain("Comanda pronta: Tavolo 1 (demo)"),
    );
    expect(apiJson).toHaveBeenCalledWith("/api/kitchen/tickets/print?lines=l1,l2");
  });

  it("auto with no ticket (dishes held for a later uscita): closes without a word", async () => {
    apiJson.mockResolvedValueOnce({ ok: true, status: 200, data: { tickets: [] } });
    const onClose = show("auto");
    await waitFor(() => expect(onClose).toHaveBeenCalledTimes(1));
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("auto with a failed read: closes without a word (the kitchen screen has the send)", async () => {
    apiJson.mockResolvedValueOnce({
      ok: false,
      status: 0,
      error: { code: "network", message: "Rete" },
    });
    const onClose = show("auto");
    await waitFor(() => expect(onClose).toHaveBeenCalledTimes(1));
  });

  it("a «Ristampa» refused says why and can be closed", async () => {
    apiJson.mockResolvedValueOnce({
      ok: false,
      status: 403,
      error: { code: "forbidden", message: "Puoi ristampare solo le comande che hai inviato tu." },
    });
    const onClose = show("reprint");
    await waitFor(() =>
      expect(screen.getByText("Puoi ristampare solo le comande che hai inviato tu.")).toBeTruthy(),
    );
    fireEvent.click(screen.getByRole("button", { name: "Chiudi" }));
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it("a «Ristampa» with nothing to print says so", async () => {
    apiJson.mockResolvedValueOnce({ ok: true, status: 200, data: { tickets: [] } });
    show("reprint");
    await waitFor(() => expect(screen.getByText(/Nessuna comanda da stampare/)).toBeTruthy());
  });

  it("auto: the bar goes by itself after 30 s", async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    try {
      vi.spyOn(window, "print").mockImplementation(() => undefined);
      apiJson.mockResolvedValueOnce({
        ok: true,
        status: 200,
        data: { tickets: [KITCHEN_TICKETS.tickets[0]] },
      });
      const onClose = show("auto");
      await waitFor(() => expect(screen.getByRole("dialog")).toBeTruthy());
      expect(onClose).not.toHaveBeenCalled();
      await vi.advanceTimersByTimeAsync(30_000);
      expect(onClose).toHaveBeenCalledTimes(1);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("ComandaPrintJob keyed per job (review: a new job never shows the old one)", () => {
  it("a second «Ristampa» that is refused shows its error, not the first job's tickets", async () => {
    apiJson
      .mockResolvedValueOnce({
        ok: true,
        status: 200,
        data: { tickets: [KITCHEN_TICKETS.tickets[0]] },
      })
      .mockResolvedValueOnce({
        ok: false,
        status: 403,
        error: { code: "forbidden", message: "Non tua." },
      });
    const job = (id: number) =>
      createElement(ComandaPrintJob, {
        key: id,
        job: { id, lineIds: [`l${id}`], mode: "reprint" as const },
        scalePct: 100,
        onClose: () => undefined,
      });
    const { rerender } = render(job(1));
    await waitFor(() => expect(screen.getByRole("dialog").textContent).toContain("Comanda pronta"));
    rerender(job(2));
    await waitFor(() => expect(screen.getByText("Non tua.")).toBeTruthy());
    expect(screen.queryByText(/Comanda pronta/)).toBeNull();
  });

  it("a second automatic job prints again by itself", async () => {
    const print = vi
      .spyOn(window, "print")
      .mockImplementation(() => window.dispatchEvent(new Event("beforeprint")));
    apiJson.mockResolvedValue({
      ok: true,
      status: 200,
      data: { tickets: [KITCHEN_TICKETS.tickets[0]] },
    });
    const job = (id: number) =>
      createElement(ComandaPrintJob, {
        key: id,
        job: { id, lineIds: [`l${id}`], mode: "auto" as const },
        scalePct: 100,
        onClose: () => undefined,
      });
    const { rerender } = render(job(1));
    await waitFor(() => expect(print).toHaveBeenCalledTimes(1));
    rerender(job(2));
    await waitFor(() => expect(print).toHaveBeenCalledTimes(2));
  });
});
