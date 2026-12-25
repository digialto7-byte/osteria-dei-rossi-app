import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  jsonRequest,
  type FakeResult,
  type FakeSupabase,
} from "../../../helpers/fake-supabase";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
const reportError = vi.fn();
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

// The OAuth consent API, as auth-js answers it; the origin the consent client was built with is recorded (ADR-050 addendum 2: hosted refuses others).
const oauth = {
  getAuthorizationDetails: vi.fn(),
  approveAuthorization: vi.fn(),
  denyAuthorization: vi.fn(),
};
const origins: string[] = [];
vi.mock("@/lib/supabase/consent", () => ({
  createSupabaseConsentClient: async (origin: string) => {
    origins.push(origin);
    return { auth: { oauth } };
  },
}));

const read = await import("@/app/api/connector/consent/route");
const approve = await import("@/app/api/connector/grants/route");
const deny = await import("@/app/api/connector/consent/deny/route");

const ORIGIN = "https://app.digialto.com";
const CLIENT = "0a000000-0000-4000-8000-0000000000c1";
const AUTH_ID = "a1000000-0000-4000-8000-000000000001";
const TENANT = "11111111-1111-4111-8111-111111111111";
const DETAILS = {
  authorization_id: AUTH_ID,
  redirect_uri: "https://claude.ai/api/mcp/auth_callback",
  client: { id: CLIENT, name: "Claude", uri: "", logo_uri: "" },
  user: { id: "bb000000-0000-4000-8000-000000000001", email: "owner@example.test" },
  scope: "openid",
};
const VENUES = [
  { tenantId: TENANT, name: "Osteria Demo A", role: "owner", eligible: true, reason: null },
  {
    tenantId: "22222222-2222-4222-8222-222222222222",
    name: "Osteria Demo B",
    role: "chef",
    eligible: false,
    reason: "role",
  },
];
const CALLBACK = "https://claude.ai/api/mcp/auth_callback?code=c&state=s";
const ok = (data: unknown): FakeResult => ({ data, error: null });
const URL_READ = `${ORIGIN}/api/connector/consent?authorization_id=${AUTH_ID}`;

function signedIn(rpc: Record<string, FakeResult[]> = {}) {
  client = fakeSupabase({
    claims: { ...claimsFor("owner"), aal: "aal2", tenant_id: undefined, app_role: undefined },
    rpc: { connector_eligible_tenants: [ok(VENUES)], connector_grant: [ok({ id: "g" })], ...rpc },
  });
}
const sameOrigin = { headers: { "content-type": "application/json", origin: ORIGIN } };

beforeEach(() => {
  vi.stubEnv("APP_ORIGIN", ORIGIN);
  vi.stubEnv("CONNECTOR_OAUTH_CLIENT_ID", CLIENT);
  origins.length = 0;
  reportError.mockClear();
  for (const fn of Object.values(oauth)) fn.mockReset();
  oauth.getAuthorizationDetails.mockResolvedValue({ data: DETAILS, error: null });
  oauth.approveAuthorization.mockResolvedValue({ data: { redirect_url: CALLBACK }, error: null });
  oauth.denyAuthorization.mockResolvedValue({
    data: { redirect_url: `${CALLBACK}&error=access_denied` },
    error: null,
  });
  signedIn();
});
afterEach(() => vi.unstubAllEnvs());

describe("GET /api/connector/consent", () => {
  it("reads the details server-side, with Origin = APP_ORIGIN, and the caller's venues", async () => {
    const response = await read.GET(new Request(URL_READ));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      authorizationId: AUTH_ID,
      clientName: "Claude",
      clientKnown: true,
      venues: VENUES,
    });
    expect(oauth.getAuthorizationDetails).toHaveBeenCalledWith(AUTH_ID);
    expect(origins).toEqual([ORIGIN]);
    expect(client.rpc).toHaveBeenCalledWith("connector_eligible_tenants");
  });

  it("an existing grant (C7): Supabase answers a redirect, and the page is skipped", async () => {
    oauth.getAuthorizationDetails.mockResolvedValue({
      data: { redirect_url: CALLBACK },
      error: null,
    });
    expect(await (await read.GET(new Request(URL_READ))).json()).toEqual({ redirectUrl: CALLBACK });
    expect(client.rpc).not.toHaveBeenCalledWith("connector_eligible_tenants");
  });

  it("a client other than the configured «Claude» is shown, but not allowable", async () => {
    oauth.getAuthorizationDetails.mockResolvedValue({
      data: { ...DETAILS, client: { ...DETAILS.client, id: "spike" } },
      error: null,
    });
    expect(await (await read.GET(new Request(URL_READ))).json()).toMatchObject({
      clientKnown: false,
    });
  });

  it("aal1: connector_eligible_tenants' mfa_required becomes 403 mfa_required (the page goes to the code step)", async () => {
    signedIn({
      connector_eligible_tenants: [
        { data: null, error: { code: "P0001", message: "mfa_required" } },
      ],
    });
    const response = await read.GET(new Request(URL_READ));
    expect(response.status).toBe(403);
    expect((await response.json()).error.code).toBe("mfa_required");
  });

  it("a bad or missing authorization_id is 400 before any call", async () => {
    for (const q of [
      "",
      "?authorization_id=",
      "?authorization_id=a%20b",
      `?authorization_id=${AUTH_ID}&x=1`,
    ]) {
      expect((await read.GET(new Request(`${ORIGIN}/api/connector/consent${q}`))).status).toBe(400);
    }
    expect(oauth.getAuthorizationDetails).not.toHaveBeenCalled();
  });

  it("an unknown or expired request is 404; the auth error's message is never sent", async () => {
    oauth.getAuthorizationDetails.mockResolvedValue({
      data: null,
      error: { name: "AuthApiError", status: 404, message: "secret text" },
    });
    const response = await read.GET(new Request(URL_READ));
    expect(response.status).toBe(404);
    expect(await response.text()).not.toContain("secret text");
  });

  it("without APP_ORIGIN nothing is called (500)", async () => {
    vi.stubEnv("APP_ORIGIN", "");
    expect((await read.GET(new Request(URL_READ))).status).toBe(500);
    expect(oauth.getAuthorizationDetails).not.toHaveBeenCalled();
  });

  it("signed out is 401", async () => {
    client = fakeSupabase({ claims: null });
    expect((await read.GET(new Request(URL_READ))).status).toBe(401);
  });
});

describe("POST /api/connector/grants («Consenti»)", () => {
  const body = { authorization_id: AUTH_ID, tenant_id: TENANT };

  it("writes the grant with the client from Supabase's details, then approves, and answers the redirect", async () => {
    const response = await approve.POST(
      jsonRequest(`${ORIGIN}/api/connector/grants`, body, sameOrigin),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ redirectUrl: CALLBACK });
    expect(client.rpc).toHaveBeenCalledWith("connector_grant", {
      p_tenant: TENANT,
      p_client_id: CLIENT,
      p_client_name: "Claude",
      p_consent_version: 1,
    });
    expect(oauth.approveAuthorization).toHaveBeenCalledWith(AUTH_ID, { skipBrowserRedirect: true });
    expect(origins.every((o) => o === ORIGIN)).toBe(true);
  });

  it("passes on the version of the text the page showed; a page that does not say showed version 1", async () => {
    await approve.POST(
      jsonRequest(`${ORIGIN}/api/connector/grants`, { ...body, consent_version: 2 }, sameOrigin),
    );
    expect(client.rpc).toHaveBeenCalledWith(
      "connector_grant",
      expect.objectContaining({ p_consent_version: 2 }),
    );
    for (const consent_version of [0, 3, "2"])
      expect(
        (
          await approve.POST(
            jsonRequest(`${ORIGIN}/api/connector/grants`, { ...body, consent_version }, sameOrigin),
          )
        ).status,
      ).toBe(400);
  });

  it("refuses an unknown client before writing a grant", async () => {
    oauth.getAuthorizationDetails.mockResolvedValue({
      data: { ...DETAILS, client: { ...DETAILS.client, id: "spike" } },
      error: null,
    });
    expect(
      (await approve.POST(jsonRequest(`${ORIGIN}/api/connector/grants`, body, sameOrigin))).status,
    ).toBe(403);
    expect(client.rpc).not.toHaveBeenCalledWith("connector_grant", expect.anything());
    expect(oauth.approveAuthorization).not.toHaveBeenCalled();
  });

  it.each([
    [{ code: "P0001", message: "connector_disabled" }, 409, "connector_disabled"],
    [{ code: "42501", message: "insufficient_privilege" }, 403, "forbidden"],
    [{ code: "P0001", message: "mfa_required" }, 403, "mfa_required"],
    [{ code: "P0001", message: "rate_limited" }, 429, "rate_limited"],
  ])("a refused grant (%o) is %i %s and nothing is approved", async (error, status, code) => {
    signedIn({ connector_grant: [{ data: null, error }] });
    const response = await approve.POST(
      jsonRequest(`${ORIGIN}/api/connector/grants`, body, sameOrigin),
    );
    expect(response.status).toBe(status);
    expect((await response.json()).error.code).toBe(code);
    expect(oauth.approveAuthorization).not.toHaveBeenCalled();
  });

  it("an extra key or a bad tenant is 400", async () => {
    for (const b of [
      { ...body, client_id: "x" },
      { ...body, tenant_id: "x" },
    ]) {
      expect(
        (await approve.POST(jsonRequest(`${ORIGIN}/api/connector/grants`, b, sameOrigin))).status,
      ).toBe(400);
    }
  });

  it("a redirect that is not https is refused, never followed", async () => {
    oauth.approveAuthorization.mockResolvedValue({
      data: { redirect_url: "javascript:alert(1)" },
      error: null,
    });
    expect(
      (await approve.POST(jsonRequest(`${ORIGIN}/api/connector/grants`, body, sameOrigin))).status,
    ).toBe(502);
  });
});

describe("POST /api/connector/consent/deny («Rifiuta»)", () => {
  it("denies server-side and answers the redirect", async () => {
    const response = await deny.POST(
      jsonRequest(
        `${ORIGIN}/api/connector/consent/deny`,
        { authorization_id: AUTH_ID },
        sameOrigin,
      ),
    );
    expect(response.status).toBe(200);
    expect((await response.json()).redirectUrl).toContain("error=access_denied");
    expect(oauth.denyAuthorization).toHaveBeenCalledWith(AUTH_ID, { skipBrowserRedirect: true });
    expect(origins).toEqual([ORIGIN]);
  });
});
