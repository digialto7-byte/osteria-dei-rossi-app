import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  dataRpcCalls,
  fakeSupabase,
  OWNER_CLAIMS,
  type FakeSupabase,
} from "../../helpers/fake-supabase";

// MCP connector PR 2, step 9 (docs/plans/2026-11-29-mcp-connector.md §2.2 and §5.1): a token Supabase issued for an OAuth client is refused with
// 403 connector_token on every withApi route, before any RPC. It counts as a connector token if it has the hook's `connector` claim OR any
// `client_id` (fail closed: a token whose hook branch was skipped is still refused). Only /api/mcp, which does not use withApi, accepts one.
let client: FakeSupabase;
const reportError = vi.fn();
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

const { withApi } = await import("@/lib/api/with-api");

const handled: string[] = [];
const tenantRoute = withApi({ roles: ["owner", "admin"] }, async () => {
  handled.push("tenant");
  return Response.json({ ok: true });
});
const loginRoute = withApi({ authenticated: true }, async () => {
  handled.push("login");
  return Response.json({ ok: true });
});
const consoleAllowed = withApi({ authenticated: true, consoleSession: "allow" }, async () => {
  handled.push("logout");
  return Response.json({ ok: true });
});
const platformRoute = withApi({ platform: true }, async () => {
  handled.push("platform");
  return Response.json({ ok: true });
});
const publicRoute = withApi({ public: true }, async () => {
  handled.push("public");
  return Response.json({ ok: true });
});
const get = (route: (r: Request) => Promise<Response>) =>
  route(new Request("http://localhost:3000/api/x"));
const bodyOf = async (response: Response) =>
  (await response.json()).error as { code: string; message: string };

beforeEach(() => {
  handled.length = 0;
  reportError.mockReset();
});

describe("withApi refuses connector tokens (MCP plan step 9)", () => {
  const CASES = [
    [
      "the hook's connector claim",
      { ...OWNER_CLAIMS, connector: true, client_id: "client-claude" },
    ],
    [
      "a client_id without the connector claim (hook branch skipped: fail closed)",
      { ...OWNER_CLAIMS, client_id: "client-claude" },
    ],
    ["a connector claim without client_id", { ...OWNER_CLAIMS, connector: true }],
    ["a connector claim of any value", { ...OWNER_CLAIMS, connector: "false" }],
    ["an empty client_id", { ...OWNER_CLAIMS, client_id: "" }],
  ] as const;

  for (const [label, claims] of CASES) {
    it(`${label}: 403 connector_token on a tenant route, before any RPC`, async () => {
      client = fakeSupabase({ claims });
      const response = await get(tenantRoute);
      expect(response.status).toBe(403);
      expect(await bodyOf(response)).toEqual({
        code: "connector_token",
        message: "Questo accesso è riservato a Claude: apri Costì per usare l'app.",
      });
      expect(handled).toEqual([]);
      expect(dataRpcCalls(client, 0)).toEqual([]);
    });
  }

  it.each([
    ["a login route", loginRoute],
    ["a route that allows console mode (logout)", consoleAllowed],
    ["a console route", platformRoute],
  ])("is refused on %s too", async (_label, route) => {
    client = fakeSupabase({
      claims: { ...OWNER_CLAIMS, connector: true, client_id: "client-claude" },
    });
    const response = await get(route);
    expect(response.status).toBe(403);
    expect((await bodyOf(response)).code).toBe("connector_token");
    expect(handled).toEqual([]);
  });

  it("a browser session token (no client_id, no connector claim) still works", async () => {
    client = fakeSupabase({ claims: OWNER_CLAIMS });
    expect((await get(tenantRoute)).status).toBe(200);
    expect(handled).toEqual(["tenant"]);
  });

  it("a public route reads no claims, so it is unchanged", async () => {
    client = fakeSupabase({
      claims: { ...OWNER_CLAIMS, connector: true, client_id: "client-claude" },
    });
    expect((await get(publicRoute)).status).toBe(200);
    expect(client.auth.getClaims).not.toHaveBeenCalled();
  });
});
