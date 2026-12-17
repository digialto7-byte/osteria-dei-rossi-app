// @vitest-environment jsdom
import { createElement } from "react";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { PrintControls } from "@/components/print/print-controls";
import { PrintPage, PrintPreview, PrintSheet } from "@/components/print/print-sheet";
import { labelPage } from "@/lib/printing/sheet";

// Label printing PR 1 (plan 2026-12-13 §7, ADR-052): the «Stampa» button never fails silently, and the sheet is a child of body with its own
// @page. jsdom has no print sheet: print() is a stub here, and its events are fired by the test.

const IPHONE =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148";

function setDevice({ ua = "Mozilla/5.0 (X11; Linux x86_64)", standalone = false } = {}) {
  Object.defineProperty(window.navigator, "userAgent", { value: ua, configurable: true });
  Object.defineProperty(window.navigator, "standalone", { value: standalone, configurable: true });
  window.matchMedia = vi.fn().mockImplementation((query: string) => ({
    matches: standalone && query === "(display-mode: standalone)",
    media: query,
    addEventListener: () => undefined,
    removeEventListener: () => undefined,
  })) as unknown as typeof window.matchMedia;
}

beforeEach(() => {
  vi.useFakeTimers({ shouldAdvanceTime: true });
  setDevice();
});
afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.restoreAllMocks();
});

describe("PrintControls", () => {
  it("a print sheet that opens (beforeprint): no warning, no fallback", async () => {
    vi.spyOn(window, "print").mockImplementation(() => {
      window.dispatchEvent(new Event("beforeprint"));
    });
    const onOutcome = vi.fn();
    render(createElement(PrintControls, { label: "Stampa etichetta", onOutcome }));
    await waitFor(() =>
      expect(screen.getByTestId("print-mode").textContent).toBe("Questo dispositivo: browser"),
    );
    fireEvent.click(screen.getByRole("button", { name: "Stampa etichetta" }));
    await waitFor(() => expect(onOutcome).toHaveBeenCalledWith("opened"));
    expect(window.print).toHaveBeenCalledTimes(1);
    expect(screen.queryByTestId("print-fallback")).toBeNull();
    expect(screen.queryByRole("status")).toBeNull();
  });

  it("nothing happens (a no-op print): a warning, the button stays, the browser and the link are offered", async () => {
    vi.spyOn(window, "print").mockImplementation(() => undefined);
    const onOutcome = vi.fn();
    render(createElement(PrintControls, { label: "Stampa etichetta", onOutcome }));
    fireEvent.click(screen.getByRole("button", { name: "Stampa etichetta" }));
    await act(async () => {
      await vi.advanceTimersByTimeAsync(2000);
    });
    await waitFor(() => expect(onOutcome).toHaveBeenCalledWith("not_seen"));
    expect(screen.getByRole("status").textContent).toMatch(/non si è vista/);
    expect(screen.getByRole("button", { name: "Stampa etichetta" })).not.toHaveProperty(
      "disabled",
      true,
    );
    expect(screen.getByRole("button", { name: "Apri nel browser" })).toBeTruthy();
    expect(screen.getByRole("button", { name: "Copia link" })).toBeTruthy();
  });

  it("print() throws: an alert and the fallback", async () => {
    vi.spyOn(window, "print").mockImplementation(() => {
      throw new Error("blocked");
    });
    render(createElement(PrintControls, { label: "Stampa etichetta" }));
    fireEvent.click(screen.getByRole("button", { name: "Stampa etichetta" }));
    await waitFor(() =>
      expect(screen.getByRole("alert").textContent).toMatch(/non ha aperto la stampa/),
    );
    expect(screen.getByTestId("print-fallback")).toBeTruthy();
  });

  it("an iPhone Home-Screen app: the mode says so and the Safari way is offered before any tap", async () => {
    setDevice({ ua: IPHONE, standalone: true });
    render(createElement(PrintControls, { label: "Stampa di prova" }));
    await waitFor(() =>
      expect(screen.getByTestId("print-mode").textContent).toBe(
        "Questo dispositivo: app installata su iPhone o iPad",
      ),
    );
    expect(screen.getByTestId("print-fallback").textContent).toMatch(/Safari/);
  });

  it("«Apri nel browser» opens this address in a new browsing context; «Copia link» copies it", async () => {
    setDevice({ ua: IPHONE, standalone: true });
    const open = vi.spyOn(window, "open").mockImplementation(() => null);
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(window.navigator, "clipboard", {
      value: { writeText },
      configurable: true,
    });
    render(createElement(PrintControls, { label: "Stampa" }));
    await waitFor(() => screen.getByTestId("print-fallback"));
    fireEvent.click(screen.getByRole("button", { name: "Apri nel browser" }));
    expect(open).toHaveBeenCalledWith(window.location.href, "_blank", "noopener");
    fireEvent.click(screen.getByRole("button", { name: "Copia link" }));
    await waitFor(() =>
      expect(screen.getByText("Link copiato: incollalo in Safari.")).toBeTruthy(),
    );
    expect(writeText).toHaveBeenCalledWith(window.location.href);
  });

  it("a refused clipboard says nothing false", async () => {
    setDevice({ ua: IPHONE, standalone: true });
    Object.defineProperty(window.navigator, "clipboard", {
      value: { writeText: vi.fn().mockRejectedValue(new Error("denied")) },
      configurable: true,
    });
    render(createElement(PrintControls, { label: "Stampa" }));
    await waitFor(() => screen.getByTestId("print-fallback"));
    fireEvent.click(screen.getByRole("button", { name: "Copia link" }));
    await act(async () => {
      await vi.advanceTimersByTimeAsync(10);
    });
    expect(screen.queryByText("Link copiato: incollalo in Safari.")).toBeNull();
  });
});

describe("PrintSheet", () => {
  it("is a child of body with the scaled --pmm and its @page style", async () => {
    render(
      createElement(
        "main",
        null,
        createElement(
          PrintSheet,
          { size: labelPage(40, 90) },
          createElement(PrintPage, { widthMm: 62, lengthMm: 40 }, "LABEL"),
        ),
      ),
    );
    const sheet = await waitFor(() => {
      const el = document.body.querySelector(":scope > [data-print-sheet]");
      expect(el).not.toBeNull();
      return el as HTMLElement;
    });
    expect(sheet.style.getPropertyValue("--pmm")).toBe("0.9mm");
    expect(sheet.querySelector("style")!.textContent).toContain("@page{size:55.8mm 36mm;margin:0}");
    expect(sheet.textContent).toContain("LABEL");
  });

  it("the preview is at real size (--pmm 1mm) and named for screen readers", () => {
    render(createElement(PrintPreview, { label: "Anteprima" }, "X"));
    const preview = screen.getByRole("img", { name: "Anteprima" });
    expect(preview.style.getPropertyValue("--pmm")).toBe("1mm");
  });
});
