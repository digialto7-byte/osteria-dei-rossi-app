// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";

// Label printing PR 1: the settings hook reads GET /api/settings/print; a failed or malformed read is an error, never a silent default size.
const apiJson = vi.fn();
vi.mock("@/lib/api/client", () => ({ apiJson: (...args: unknown[]) => apiJson(...args) }));
const { usePrintSettings } = await import("@/components/print/use-print-settings");

function Probe() {
  const { settings, error, reload } = usePrintSettings();
  return createElement(
    "div",
    null,
    createElement(
      "span",
      { "data-testid": "out" },
      settings ? `${settings.labelLengthMm}/${settings.printScalePct}` : (error ?? "…"),
    ),
    createElement("button", { onClick: reload }, "reload"),
  );
}

afterEach(() => {
  cleanup();
  apiJson.mockReset();
});

describe("usePrintSettings", () => {
  it("reads the settings once and again on reload", async () => {
    apiJson
      .mockResolvedValueOnce({
        ok: true,
        status: 200,
        data: { labelLengthMm: 40, printScalePct: 100, comandaPrint: false },
      })
      .mockResolvedValueOnce({
        ok: true,
        status: 200,
        data: { labelLengthMm: 50, printScalePct: 95, comandaPrint: false },
      });
    render(createElement(Probe));
    await waitFor(() => expect(screen.getByTestId("out").textContent).toBe("40/100"));
    expect(apiJson).toHaveBeenCalledWith("/api/settings/print");
    fireEvent.click(screen.getByRole("button", { name: "reload" }));
    await waitFor(() => expect(screen.getByTestId("out").textContent).toBe("50/95"));
  });

  it("a failed read shows its message", async () => {
    apiJson.mockResolvedValueOnce({
      ok: false,
      status: 0,
      error: { code: "network", message: "Rete assente" },
    });
    render(createElement(Probe));
    await waitFor(() => expect(screen.getByTestId("out").textContent).toBe("Rete assente"));
  });

  it("a malformed reply is an error, not a default size", async () => {
    apiJson.mockResolvedValueOnce({
      ok: true,
      status: 200,
      data: { labelLengthMm: 5, printScalePct: 100, comandaPrint: false },
    });
    render(createElement(Probe));
    await waitFor(() => expect(screen.getByTestId("out").textContent).not.toBe("…"));
    expect(screen.getByTestId("out").textContent).not.toMatch(/^\d+\/\d+$/);
  });
});
