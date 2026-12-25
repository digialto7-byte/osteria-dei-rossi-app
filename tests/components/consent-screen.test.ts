// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { t } from "@/lib/i18n";

// The consent page of the Claude connector: «Consenti» sends the version of the text the page shows. Without it every new grant would silently be of
// version 1 and the invoice tools would ask for a new consent for ever (docs/plans/2026-12-24-mcp-invoice-writes.md, New consent).
const TENANT = "11111111-1111-4111-8111-111111111111";
const apiJson = vi.fn(async (path: string, _init?: unknown) =>
  path.startsWith("/api/connector/consent?")
    ? {
        ok: true,
        status: 200,
        data: {
          authorizationId: "a-1",
          clientName: "Claude",
          clientKnown: true,
          venues: [
            { tenantId: TENANT, name: "Osteria Demo", role: "owner", eligible: true, reason: null },
          ],
        },
      }
    : { ok: false, status: 409, error: { code: "conflict", message: "no" } },
);
vi.mock("@/lib/api/client", () => ({
  apiJson: (path: string, init?: unknown) => apiJson(path, init),
}));

const { ConsentScreen } = await import("@/app/(public)/oauth/consent/consent-screen");
afterEach(cleanup);

describe("ConsentScreen", () => {
  it("names the invoice powers and sends version 2 of the text with «Consenti»", async () => {
    render(createElement(ConsentScreen, { authorizationId: "a-1" }));
    fireEvent.click(await screen.findByRole("button", { name: t("connector.consent.allow") }));
    expect(screen.getByText(/approvare fatture/)).toBeTruthy();
    await waitFor(() =>
      expect(apiJson).toHaveBeenCalledWith("/api/connector/grants", {
        method: "POST",
        body: { authorization_id: "a-1", tenant_id: TENANT, consent_version: 2 },
      }),
    );
  });
});
