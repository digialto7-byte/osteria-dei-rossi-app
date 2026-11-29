import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  jsonRequest,
  routeContext,
  type FakeResult,
  type FakeSupabase,
} from "../../../helpers/fake-supabase";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
const reportError = vi.fn();
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

const read = await import("@/app/api/connector/route");
const toggle = await import("@/app/api/connector/switch/route");
const revoke = await import("@/app/api/connector/grants/[id]/revoke/route");

const BASE = "http://localhost:3000/api/connector";
const GRANT_ID = "af000000-0000-4000-8000-000000000001";
const ok = (data: unknown): FakeResult => ({ data, error: null });
const failure = (code: string, message: string): FakeResult => ({
  data: null,
  error: { code, message },
});

const GRANT = {
  id: GRANT_ID,
  userName: "Titolare Demo",
  clientName: "Claude",
  mine: true,
  grantedAt: "2026-11-29T10:00:00+00:00",
  expiresAt: "2026-12-29T10:00:00+00:00",
  revokedAt: null,
  status: "active",
};

function as(role: string, rpc: Record<string, FakeResult[]> = {}) {
  client = fakeSupabase({
    claims: claimsFor(role),
    rpc: { connector_state: [ok({ enabled: true, grants: [GRANT] })], ...rpc },
  });
}

beforeEach(() => {
  reportError.mockClear();
  vi.stubEnv("APP_ORIGIN", "https://app.example.test");
  vi.stubEnv("CONNECTOR_OAUTH_CLIENT_ID", "0a000000-0000-4000-8000-0000000000c1");
  as("owner");
});
afterEach(() => vi.unstubAllEnvs());

describe("GET /api/connector", () => {
  it.each(["owner", "admin"])(
    "%s reads the switch, the grants and the help block's settings",
    async (role) => {
      as(role);
      const response = await read.GET(new Request(BASE));
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({
        enabled: true,
        grants: [GRANT],
        mcpUrl: "https://app.example.test/api/mcp",
        clientId: "0a000000-0000-4000-8000-0000000000c1",
      });
      expect(client.rpc).toHaveBeenCalledWith("connector_state");
      expect(client.from).not.toHaveBeenCalledWith("tenant_connector_event");
    },
  );

  it.each(["chef", "waiter"])("%s gets 403 before any read", async (role) => {
    as(role);
    expect((await read.GET(new Request(BASE))).status).toBe(403);
    expect(client.rpc).not.toHaveBeenCalledWith("connector_state");
  });

  it("a venue with no event is off (AT1)", async () => {
    as("owner", { connector_state: [ok({ enabled: false, grants: [] })] });
    expect(await (await read.GET(new Request(BASE))).json()).toMatchObject({ enabled: false });
  });

  it("an unset or bad APP_ORIGIN or client id is null, and the section still loads", async () => {
    vi.stubEnv("APP_ORIGIN", "not a url");
    vi.stubEnv("CONNECTOR_OAUTH_CLIENT_ID", "");
    const response = await read.GET(new Request(BASE));
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ mcpUrl: null, clientId: null });
    // The bad APP_ORIGIN is reported (names and reason codes only); the blank client id is simply unset.
    expect(reportError).toHaveBeenCalledTimes(1);
    expect(String(reportError.mock.calls[0]?.[0])).toMatch(/APP_ORIGIN/);
    expect(String(reportError.mock.calls[0]?.[0])).not.toContain("not a url");
  });

  it("a refusal from Postgres is a 403 with a fixed text", async () => {
    as("owner", { connector_state: [failure("42501", "insufficient_privilege")] });
    const response = await read.GET(new Request(BASE));
    expect(response.status).toBe(403);
    expect(await response.json()).toMatchObject({
      error: { code: "forbidden", message: "Operazione non consentita per il tuo ruolo." },
    });
  });

  it("an unexpected reply shape is a 500 and is reported without values", async () => {
    as("owner", { connector_state: [ok({ enabled: true, grants: [{ ...GRANT, phone: "000" }] })] });
    expect((await read.GET(new Request(BASE))).status).toBe(500);
    expect(String(reportError.mock.calls[0]?.[0])).not.toContain("000");
  });
});

describe("POST /api/connector/switch", () => {
  const post = (body: unknown) => toggle.POST(jsonRequest(`${BASE}/switch`, body));

  it.each([true, false])(
    "passes enabled=%s to set_connector_enabled and answers its reply",
    async (enabled) => {
      as("owner", { set_connector_enabled: [ok({ changed: true, enabled })] });
      const response = await post({ enabled });
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({ changed: true, enabled });
      expect(client.rpc).toHaveBeenCalledWith("set_connector_enabled", { p_enabled: enabled });
    },
  );

  it.each([[{}], [{ enabled: "yes" }], [{ enabled: true, tenantId: "x" }]])(
    "refuses the body %j with 400 before any RPC",
    async (body) => {
      as("owner", { set_connector_enabled: [ok({ changed: true, enabled: true })] });
      expect((await post(body)).status).toBe(400);
      expect(client.rpc).not.toHaveBeenCalledWith("set_connector_enabled", expect.anything());
    },
  );

  it.each(["chef", "waiter"])("%s gets 403 before any RPC", async (role) => {
    as(role);
    expect((await post({ enabled: true })).status).toBe(403);
    expect(client.rpc).not.toHaveBeenCalledWith("set_connector_enabled", expect.anything());
  });

  it("the admin at aal1 refused by Postgres gets 403", async () => {
    as("admin", { set_connector_enabled: [failure("42501", "insufficient_privilege")] });
    expect((await post({ enabled: true })).status).toBe(403);
  });
});

describe("POST /api/connector/grants/:id/revoke", () => {
  const post = (id: string = GRANT_ID, body: unknown = {}) =>
    revoke.POST(jsonRequest(`${BASE}/grants/${id}/revoke`, body), routeContext({ id }));

  it("revokes one's own grant in Postgres and then Supabase's grant for that client", async () => {
    as("owner", {
      connector_revoke: [ok({ changed: true, self: true, clientId: "client-claude" })],
    });
    const response = await post();
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ changed: true });
    expect(client.rpc).toHaveBeenCalledWith("connector_revoke", { p_grant: GRANT_ID });
    expect(client.auth.oauth.revokeGrant).toHaveBeenCalledWith({ clientId: "client-claude" });
  });

  it("revoking someone else's grant does not touch the caller's own Supabase grant", async () => {
    as("admin", {
      connector_revoke: [ok({ changed: true, self: false, clientId: "client-claude" })],
    });
    expect(await (await post()).json()).toEqual({ changed: true });
    expect(client.auth.oauth.revokeGrant).not.toHaveBeenCalled();
  });

  it("an already revoked grant changes nothing and calls Supabase for nothing", async () => {
    as("owner", { connector_revoke: [ok({ changed: false })] });
    expect(await (await post()).json()).toEqual({ changed: false });
    expect(client.auth.oauth.revokeGrant).not.toHaveBeenCalled();
  });

  it("a failing Supabase revocation does not change the reply (Postgres already refuses the grant)", async () => {
    as("owner", {
      connector_revoke: [ok({ changed: true, self: true, clientId: "client-claude" })],
    });
    client.auth.oauth.revokeGrant.mockRejectedValueOnce(new Error("oauth server off"));
    const response = await post();
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ changed: true });
  });

  it("a Supabase revocation answered with { error } is reported by name, and the reply does not change", async () => {
    as("owner", {
      connector_revoke: [ok({ changed: true, self: true, clientId: "client-claude" })],
    });
    client.auth.oauth.revokeGrant.mockResolvedValueOnce({
      data: null,
      error: { name: "AuthApiError", message: "secret" },
    });
    expect(await (await post()).json()).toEqual({ changed: true });
    expect(reportError).toHaveBeenCalledTimes(1);
    expect(String(reportError.mock.calls[0]?.[0])).toContain("AuthApiError");
    expect(String(reportError.mock.calls[0]?.[0])).not.toContain("secret");
  });

  it("another venue's grant is a 404", async () => {
    as("owner", { connector_revoke: [failure("P0002", "not_found")] });
    const response = await post();
    expect(response.status).toBe(404);
    expect(await response.json()).toMatchObject({
      error: { code: "not_found", message: "Collegamento non trovato." },
    });
  });

  it("a bad id (404, as every id route) or a body with keys (400) is refused before any RPC", async () => {
    as("owner", { connector_revoke: [ok({ changed: false })] });
    expect((await post("not-a-uuid")).status).toBe(404);
    expect((await post(GRANT_ID, { by: "owner" })).status).toBe(400);
    expect(client.rpc).not.toHaveBeenCalledWith("connector_revoke", expect.anything());
  });

  it.each(["chef", "waiter"])("%s gets 403 before any RPC", async (role) => {
    as(role);
    expect((await post()).status).toBe(403);
    expect(client.rpc).not.toHaveBeenCalledWith("connector_revoke", expect.anything());
  });
});
