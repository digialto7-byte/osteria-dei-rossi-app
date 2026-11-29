import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { ConnectorSection } from "@/components/connector/connector-section";
import type { ConnectorState } from "@/server/connector/output";

const STATE: ConnectorState = {
  enabled: true,
  mcpUrl: "https://app.example.test/api/mcp",
  clientId: "0a000000-0000-4000-8000-0000000000c1",
  grants: [
    {
      id: "af000000-0000-4000-8000-000000000001",
      userName: "Titolare Demo",
      clientName: "Claude",
      mine: true,
      grantedAt: "2026-11-29T10:00:00+00:00",
      expiresAt: "2026-12-29T10:00:00+00:00",
      revokedAt: null,
      status: "active",
    },
    {
      id: "af000000-0000-4000-8000-000000000002",
      userName: "Admin Demo",
      clientName: "Claude",
      mine: false,
      grantedAt: "2026-11-01T10:00:00+00:00",
      expiresAt: "2026-12-01T10:00:00+00:00",
      revokedAt: "2026-11-02T10:00:00+00:00",
      status: "revoked",
    },
  ],
};

const render = (state: Partial<ConnectorState> = {}, busy = false, error: string | null = null) =>
  renderToStaticMarkup(
    createElement(ConnectorSection, {
      state: { ...STATE, ...state },
      busy,
      error,
      onToggle: () => {},
      onRevoke: () => {},
    }),
  );

describe("ConnectorSection", () => {
  it("shows the switch as a checkbox in its state, and what Claude reads and never sees", () => {
    expect(render()).toMatch(
      /<input type="checkbox"[^>]*checked=""[^>]*name="connectorEnabled"|<input type="checkbox"[^>]*name="connectorEnabled"[^>]*checked=""/,
    );
    expect(render({ enabled: false })).not.toMatch(/checked=""/);
    expect(render()).toContain("Collegamento a Claude attivo");
    expect(render()).toContain("Cosa non vede mai: nomi e contatti degli ospiti");
  });

  it("lists the grants, marks one's own, and offers «Revoca» on active grants only", () => {
    const html = render();
    expect(html).toContain("Titolare Demo (tu)");
    expect(html).toContain("Admin Demo");
    expect(html.match(/>Revoca</g)).toHaveLength(1);
    expect(html).toContain('aria-label="Revoca il collegamento di Titolare Demo"');
    expect(html).toContain("Revocato");
    expect(html).toMatch(/Claude · dal 29\/11\/2026, 11:00 · scade il 29\/12\/2026, 11:00/);
  });

  it("says so when there is no grant", () => {
    expect(render({ grants: [] })).toContain("Nessun collegamento.");
  });

  it("shows the MCP URL and the client id in the help block, or that they are not configured", () => {
    expect(render()).toContain("Indirizzo (URL): https://app.example.test/api/mcp");
    expect(render()).toContain("incolla: 0a000000-0000-4000-8000-0000000000c1");
    expect(
      render({ mcpUrl: null, clientId: null }).match(
        /Non ancora configurato: chiedi a DigiAlto\./g,
      ),
    ).toHaveLength(2);
  });

  it("disables the switch and the buttons while busy, and shows the error", () => {
    const html = render({}, true, "Non riesco a cambiare il collegamento.");
    expect(html).toMatch(/<input type="checkbox"[^>]*disabled=""/);
    expect(html).toMatch(/<button[^>]*disabled=""[^>]*>Revoca</);
    expect(html).toContain("Non riesco a cambiare il collegamento.");
  });
});
