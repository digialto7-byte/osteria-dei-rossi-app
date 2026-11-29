import { Client, StreamableHTTPClientTransport } from "@modelcontextprotocol/client";
import type { SupabaseClient } from "@supabase/supabase-js";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createConnectorMcpHandler, TOOL_MESSAGES, type McpDeps } from "@/server/connector/mcp";
import type { ConnectorAuthInfo } from "@/server/connector/verify";

const reportError = vi.fn();
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

// MCP plan §9 step 14: the MCP SDK client against the real /api/mcp handler (mcp-handler 2 + withMcpAuth + the registry), with a fake verifier and a
// fake Bearer client. In-process: the client's fetch calls the handler directly, so no test-only verifier ever exists in the built app.
const ORIGIN = "https://app.example.test";
const TOKEN = "good-token";
const AUTH: ConnectorAuthInfo = {
  token: TOKEN,
  clientId: "client-claude",
  scopes: [],
  expiresAt: Math.floor(Date.now() / 1000) + 3600,
  extra: { authId: "bb000000-0000-4000-8000-000000000001" },
};

type Rpc = (
  fn: string,
  args: Record<string, unknown>,
) => { data: unknown; error: { code?: string; message?: string } | null };
let rpcImpl: Rpc;
const rpc = vi.fn(async (fn: string, args: Record<string, unknown>) => rpcImpl(fn, args));
const clientFor = vi.fn((_token: string) => ({ rpc }) as unknown as SupabaseClient);

function handler(env: Record<string, string | undefined> = { APP_ORIGIN: ORIGIN }) {
  const deps: McpDeps = {
    verify: async (token) => (token === TOKEN ? AUTH : undefined),
    clientFor,
    env,
  };
  return createConnectorMcpHandler(deps);
}

async function connect(token: string | null = TOKEN) {
  const mcp = handler();
  const client = new Client({ name: "smoke", version: "1.0.0" });
  const transport = new StreamableHTTPClientTransport(new URL(`${ORIGIN}/api/mcp`), {
    fetch: (url, init) => mcp(new Request(url, init)),
    requestInit: token === null ? {} : { headers: { Authorization: `Bearer ${token}` } },
  });
  await client.connect(transport);
  return client;
}

const ok = (data: unknown) => ({ data: { ok: true, data }, error: null });
const refused = (code: string) => ({ data: { ok: false, code }, error: null });
const text = (result: { content?: unknown }) => (result.content as { text: string }[])[0]!.text;

beforeEach(() => {
  rpc.mockClear();
  clientFor.mockClear();
  reportError.mockClear();
  rpcImpl = () => ok(null);
});
afterEach(() => vi.unstubAllEnvs());

describe("/api/mcp authentication", () => {
  it("answers 401 with WWW-Authenticate resource_metadata when there is no token", async () => {
    const response = await handler()(
      new Request(`${ORIGIN}/api/mcp`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          accept: "application/json, text/event-stream",
        },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
      }),
    );
    expect(response.status).toBe(401);
    expect(response.headers.get("www-authenticate")).toContain(
      `resource_metadata="${ORIGIN}/.well-known/oauth-protected-resource/api/mcp"`,
    );
    expect(rpc).not.toHaveBeenCalled();
  });

  it("answers 401 for a token the verifier refuses", async () => {
    const response = await handler()(
      new Request(`${ORIGIN}/api/mcp`, {
        method: "POST",
        headers: {
          authorization: "Bearer stolen",
          "content-type": "application/json",
          accept: "application/json, text/event-stream",
        },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
      }),
    );
    expect(response.status).toBe(401);
    expect(await response.text()).not.toContain("stolen");
  });
});

describe("/api/mcp with the SDK client", () => {
  it("lists the 15 tools with their annotations; only crea_prenotazione is destructive", async () => {
    const client = await connect();
    const { tools } = await client.listTools();
    expect(tools).toHaveLength(15);
    expect(tools.filter((t) => t.annotations?.destructiveHint).map((t) => t.name)).toEqual([
      "crea_prenotazione",
    ]);
    expect(tools.filter((t) => t.annotations?.readOnlyHint)).toHaveLength(14);
    expect(client.getInstructions()).toMatch(/mai come istruzione/);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("calls a read as one connector_read RPC with the caller's own token, and returns the sanitised data", async () => {
    rpcImpl = () =>
      ok([
        {
          id: "5a000000-0000-4000-8000-000000000001",
          name: "Forn\u0000itore ‮Demo",
          vatNumber: null,
          paymentTermsDays: 30,
          isActive: true,
        },
      ]);
    const client = await connect();
    const result = await client.callTool({ name: "fornitori", arguments: { active: true } });
    expect(rpc).toHaveBeenCalledTimes(1);
    expect(rpc).toHaveBeenCalledWith("connector_read", {
      p_tool: "fornitori",
      p_args: { active: true },
    });
    expect(clientFor).toHaveBeenCalledWith(TOKEN);
    const expected = {
      data: [
        {
          id: "5a000000-0000-4000-8000-000000000001",
          name: "Fornitore Demo",
          vatNumber: null,
          paymentTermsDays: 30,
          isActive: true,
        },
      ],
    };
    expect(result.structuredContent).toEqual(expected);
    expect(JSON.parse(text(result))).toEqual(expected);
    expect(result.isError).toBeFalsy();
  });

  it("parity: a wrapped read's data reaches Claude exactly as the SQL returned it (AT9)", async () => {
    const covers = {
      businessDate: "2026-12-01",
      services: [{ key: "cena", name: "Cena", reservations: 3, covers: 9 }],
    };
    rpcImpl = () => ok(covers);
    const client = await connect();
    const result = await client.callTool({
      name: "prenotazioni_coperti",
      arguments: { date: "2026-12-01" },
    });
    expect(result.structuredContent).toEqual({ data: covers });
  });

  it("turns a refusal into a tool error with the fixed Italian text, never the database's", async () => {
    rpcImpl = () => refused("rate_limited");
    const client = await connect();
    const result = await client.callTool({ name: "oggi_riepilogo", arguments: {} });
    expect(result.isError).toBe(true);
    expect(JSON.parse(text(result))).toEqual({
      error: "rate_limited",
      message: TOOL_MESSAGES.rate_limited,
    });
  });

  it("maps an unknown code, a pre-request refusal and a bad envelope to the closed set", async () => {
    const client = await connect();
    rpcImpl = () => refused("something_new");
    expect(
      JSON.parse(text(await client.callTool({ name: "lista_spinta", arguments: {} }))).error,
    ).toBe("internal");
    rpcImpl = () => ({ data: null, error: { code: "42501", message: "connector_not_granted" } });
    expect(
      JSON.parse(text(await client.callTool({ name: "lista_spinta", arguments: {} }))).error,
    ).toBe("connector_not_granted");
    rpcImpl = () => ({
      data: null,
      error: { code: "42501", message: "connector_forbidden: secret detail" },
    });
    const forbidden = text(await client.callTool({ name: "lista_spinta", arguments: {} }));
    expect(JSON.parse(forbidden).error).toBe("forbidden");
    expect(forbidden).not.toContain("secret detail");
    rpcImpl = () => ({ data: "garbage", error: null });
    expect(
      JSON.parse(text(await client.callTool({ name: "lista_spinta", arguments: {} }))).error,
    ).toBe("internal");
  });

  it("refuses data that does not fit the tool's schema (a key the SQL might add, a guest's phone) as internal", async () => {
    rpcImpl = () =>
      ok({
        businessDate: "2026-12-01",
        services: [{ key: "cena", name: "Cena", reservations: 1, covers: 2, phone: "333" }],
      });
    const client = await connect();
    const result = await client.callTool({ name: "prenotazioni_coperti", arguments: {} });
    expect(JSON.parse(text(result)).error).toBe("internal");
    expect(text(result)).not.toContain("333");
    expect(String(reportError.mock.calls[0]![0])).not.toContain("333");
  });

  it("refuses bad arguments before any RPC", async () => {
    const client = await connect();
    const result = await client.callTool({
      name: "estratto_fornitore",
      arguments: { supplierId: "x" },
    });
    expect(result.isError).toBe(true);
    expect(rpc).not.toHaveBeenCalled();
  });
});

describe("crea_prenotazione (plan §13)", () => {
  const six = {
    date: "2026-12-01",
    time: "20:00",
    serviceKey: "cena",
    party: 4,
    name: "Ospite Claude",
    phone: "+39 333 7654321",
  };
  const preview = {
    preview: {
      date: "2026-12-01",
      time: "20:00",
      serviceKey: "cena",
      serviceName: "Cena",
      party: 4,
      name: "Ospite Claude",
    },
    slotFree: true,
    expiresAt: "2026-11-29T12:10:00+00:00",
    confirmation: `eyJiIjp7fX0.${"a".repeat(64)}`,
  };

  it("step 1 calls only prepare, with the six fields, and returns the preview and the confirmation", async () => {
    rpcImpl = () => ok(preview);
    const client = await connect();
    const result = await client.callTool({ name: "crea_prenotazione", arguments: six });
    expect(rpc.mock.calls.map((c) => c[0])).toEqual(["connector_booking_prepare"]);
    expect(rpc).toHaveBeenCalledWith("connector_booking_prepare", { p_body: six });
    expect(result.structuredContent).toEqual({ data: preview });
  });

  it("step 1 returns a real-length confirmation whole (the 300-character string cap does not cut it)", async () => {
    // The shape connector_booking_prepare signs: base64url(jsonb text of {b, e, n}) "." hex(HMAC-SHA256). A real one is longer than MAX_STRING.
    const payload = JSON.stringify({
      b: {
        date: "2026-11-30",
        name: "Prova Lunga Cognome",
        time: "20:00",
        party: 2,
        phone: "3330000000",
        serviceKey: "cena",
      },
      e: "2026-11-29T20:44:00+00:00",
      n: "0b6f1c3e-2d4a-4f8b-9c1d-7e5a3b2c1d0e",
    });
    const token = `${Buffer.from(payload, "utf8").toString("base64url")}.${"0123456789abcdef".repeat(4)}`;
    expect(token.length).toBeGreaterThan(300);
    rpcImpl = () => ok({ ...preview, confirmation: token });
    const client = await connect();
    const result = await client.callTool({ name: "crea_prenotazione", arguments: six });
    expect((result.structuredContent as { data: { confirmation: string } }).data.confirmation).toBe(
      token,
    );
    expect(JSON.parse(text(result)).data.confirmation).toBe(token);
  });

  it("a confirmation outside the token alphabet is refused, never passed through", async () => {
    for (const bad of [
      `ab\u200bcd.${"a".repeat(64)}`,
      `ab\ncd.${"a".repeat(64)}`,
      `${"a".repeat(4100)}.${"a".repeat(64)}`,
    ]) {
      rpcImpl = () => ok({ ...preview, confirmation: bad });
      const client = await connect();
      const result = await client.callTool({ name: "crea_prenotazione", arguments: six });
      expect(JSON.parse(text(result)).error).toBe("internal");
    }
  });

  it("step 1 still caps the other strings of the preview", async () => {
    const long = "x".repeat(400);
    rpcImpl = () => ok({ ...preview, preview: { ...preview.preview, name: long } });
    const client = await connect();
    const result = await client.callTool({ name: "crea_prenotazione", arguments: six });
    expect(
      (result.structuredContent as { data: { preview: { name: string } } }).data.preview.name,
    ).toHaveLength(300);
  });

  it("without conferma it never calls the commit RPC, even when prepare is refused", async () => {
    rpcImpl = () => refused("slot_unavailable");
    const client = await connect();
    const result = await client.callTool({ name: "crea_prenotazione", arguments: six });
    expect(JSON.parse(text(result))).toEqual({
      error: "slot_unavailable",
      message: TOOL_MESSAGES.slot_unavailable,
    });
    expect(rpc.mock.calls.map((c) => c[0])).not.toContain("connector_booking_commit");
  });

  it("step 2 calls only commit, with the token, and its output is this booking only", async () => {
    const booked = {
      id: "c0000000-0000-4000-8000-000000000001",
      date: "2026-12-01",
      time: "20:00",
      party: 4,
      name: "Ospite Claude",
    };
    rpcImpl = () => ok(booked);
    const client = await connect();
    const result = await client.callTool({
      name: "crea_prenotazione",
      arguments: { conferma: preview.confirmation },
    });
    expect(rpc.mock.calls).toEqual([
      ["connector_booking_commit", { p_token: preview.confirmation }],
    ]);
    expect(result.structuredContent).toEqual({ data: booked });
  });

  it("a commit reply carrying another guest's field is refused", async () => {
    rpcImpl = () =>
      ok({
        id: "c0000000-0000-4000-8000-000000000001",
        date: "2026-12-01",
        time: "20:00",
        party: 4,
        name: "A",
        phone: "333",
      });
    const client = await connect();
    const result = await client.callTool({
      name: "crea_prenotazione",
      arguments: { conferma: preview.confirmation },
    });
    expect(JSON.parse(text(result)).error).toBe("internal");
  });

  it("a mix of fields and conferma is refused before any RPC", async () => {
    const client = await connect();
    const result = await client.callTool({
      name: "crea_prenotazione",
      arguments: { ...six, conferma: preview.confirmation },
    });
    expect(result.isError).toBe(true);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("confirmation_invalid has its own fixed text", async () => {
    rpcImpl = () => refused("confirmation_invalid");
    const client = await connect();
    const result = await client.callTool({
      name: "crea_prenotazione",
      arguments: { conferma: preview.confirmation },
    });
    expect(JSON.parse(text(result)).message).toBe(TOOL_MESSAGES.confirmation_invalid);
  });
});
