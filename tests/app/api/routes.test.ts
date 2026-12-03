import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  jsonRequest,
  OWNER_CLAIMS,
  type FakeSupabase,
} from "../../helpers/fake-supabase";
import { ME_FEATURES, ME_SETTINGS } from "../../helpers/me-data";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const floor = vi.hoisted(() => ({ sleeps: [] as number[] }));
// The real helper with a fake clock that records each wait instead of sleeping: no wall clock in this suite.
vi.mock("@/server/auth/min-duration", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/server/auth/min-duration")>();
  const clock = {
    now: () => 0,
    sleep: async (ms: number) => {
      floor.sleeps.push(ms);
    },
  };
  return {
    ...actual,
    withMinDuration: (handler: Parameters<typeof actual.withMinDuration>[0]) =>
      actual.withMinDuration(handler, actual.AUTH_MIN_DURATION_MS, clock),
  };
});

const health = await import("@/app/api/health/route");
const me = await import("@/app/api/me/route");
const magicLink = await import("@/app/api/auth/magic-link/route");
const callback = await import("@/app/api/auth/callback/route");
const logout = await import("@/app/api/auth/logout/route");

const BASE = "http://localhost:3000";
const ME_ROW = {
  id: "a1000000-0000-4000-8000-00000000000a",
  display_name: "Titolare Demo",
  role: "owner",
  tenant: { id: OWNER_CLAIMS.tenant_id, name: "Osteria Demo", demo_data_since: null },
};

beforeEach(() => {
  floor.sleeps.length = 0;
  client = fakeSupabase({
    claims: OWNER_CLAIMS,
    meRow: ME_ROW,
    rpc: { tenant_settings: [{ data: ME_SETTINGS, error: null }] },
  });
});

describe("GET /api/health", () => {
  it("returns ok and no data", async () => {
    client = fakeSupabase({ claims: null });
    const response = await health.GET(new Request(`${BASE}/api/health`));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ status: "ok" });
  });
});

describe("GET /api/me", () => {
  it("returns the signed-in user, role and tenant", async () => {
    const response = await me.GET(new Request(`${BASE}/api/me`));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      user: { id: ME_ROW.id, displayName: "Titolare Demo", role: "owner" },
      tenant: { id: OWNER_CLAIMS.tenant_id, name: "Osteria Demo", isDemo: false },
      settings: ME_SETTINGS, // re-pinned on purpose by SP1 (step 9): /api/me gains `settings`
      features: ME_FEATURES, // re-pinned on purpose by SP5 (PR 1): /api/me gains `features`
    });
    expect(client.query.eq).toHaveBeenCalledWith("auth_id", OWNER_CLAIMS.sub);
  });

  it("reports isDemo true while the tenant carries demo data, and reads the marker with the tenant", async () => {
    client = fakeSupabase({
      claims: OWNER_CLAIMS,
      meRow: { ...ME_ROW, tenant: { ...ME_ROW.tenant, demo_data_since: "2026-10-28T10:00:00Z" } },
      rpc: { tenant_settings: [{ data: ME_SETTINGS, error: null }] },
    });
    const json = await (await me.GET(new Request(`${BASE}/api/me`))).json();
    expect(json.tenant).toEqual({ id: OWNER_CLAIMS.tenant_id, name: "Osteria Demo", isDemo: true });
    // The timestamp itself is not sent: the screens need only the yes or no.
    expect(JSON.stringify(json)).not.toContain("2026-10-28");
    expect(client.query.select).toHaveBeenCalledWith(expect.stringContaining("demo_data_since"));
  });

  it("returns 403 for an auth user without an app_user (no tenant claim)", async () => {
    client = fakeSupabase({ claims: { sub: "d0000000-0000-4000-8000-00000000000d" } });
    const response = await me.GET(new Request(`${BASE}/api/me`));
    expect(response.status).toBe(403);
    expect((await response.json()).error.code).toBe("no_tenant");
  });

  it("returns 403 when the app_user row is no longer visible (deactivated since the token)", async () => {
    client = fakeSupabase({ claims: OWNER_CLAIMS, meRow: null });
    const response = await me.GET(new Request(`${BASE}/api/me`));
    expect(response.status).toBe(403);
    expect((await response.json()).error.code).toBe("no_tenant");
  });

  it("returns 401 without a session", async () => {
    client = fakeSupabase({ claims: null });
    expect((await me.GET(new Request(`${BASE}/api/me`))).status).toBe(401);
  });

  it("is available to every role, waiter included", async () => {
    client = fakeSupabase({
      claims: { ...OWNER_CLAIMS, app_role: "waiter" },
      meRow: ME_ROW,
      rpc: { tenant_settings: [{ data: ME_SETTINGS, error: null }] },
    });
    expect((await me.GET(new Request(`${BASE}/api/me`))).status).toBe(200);
  });
});

describe("POST /api/auth/magic-link", () => {
  it("sends a link that returns to the callback, never creating users", async () => {
    const response = await magicLink.POST(
      jsonRequest(`${BASE}/api/auth/magic-link`, { email: "owner@example.test", next: "/fatture" }),
    );
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ status: "sent" });
    expect(client.auth.signInWithOtp).toHaveBeenCalledWith({
      email: "owner@example.test",
      options: {
        shouldCreateUser: false,
        emailRedirectTo: `${BASE}/api/auth/callback?next=%2Ffatture`,
      },
    });
  });

  it("does not reveal whether the address exists", async () => {
    client.auth.signInWithOtp.mockResolvedValue({
      data: {},
      error: { status: 422, code: "otp_disabled", message: "Signups not allowed for otp" },
    });
    const response = await magicLink.POST(
      jsonRequest(`${BASE}/api/auth/magic-link`, { email: "stranger@example.test" }),
    );
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ status: "sent" });
  });

  it("logs an unexpected rejection by code only, still answering 202", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    client.auth.signInWithOtp.mockResolvedValue({
      data: {},
      error: {
        status: 400,
        code: "email_address_invalid",
        message: "owner@example.test is invalid",
      },
    });
    const response = await magicLink.POST(
      jsonRequest(`${BASE}/api/auth/magic-link`, { email: "owner@example.test" }),
    );
    expect(response.status).toBe(202);
    expect(warn).toHaveBeenCalledOnce();
    expect(String(warn.mock.calls[0]?.[0])).toContain("email_address_invalid");
    expect(String(warn.mock.calls[0]?.[0])).not.toContain("owner@example.test");
    warn.mockRestore();
  });

  it("does not log the expected answer for an unknown address", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    client.auth.signInWithOtp.mockResolvedValue({
      data: {},
      error: { status: 422, code: "otp_disabled", message: "Signups not allowed for otp" },
    });
    await magicLink.POST(jsonRequest(`${BASE}/api/auth/magic-link`, { email: "x@example.test" }));
    expect(warn).not.toHaveBeenCalled();
    warn.mockRestore();
  });

  it("drops an off-site next before building the link", async () => {
    await magicLink.POST(
      jsonRequest(`${BASE}/api/auth/magic-link`, {
        email: "owner@example.test",
        next: "https://evil.example",
      }),
    );
    expect(client.auth.signInWithOtp.mock.calls[0]?.[0].options.emailRedirectTo).toBe(
      `${BASE}/api/auth/callback?next=%2F`,
    );
  });

  it("passes a per-request rate limit through as 429", async () => {
    client.auth.signInWithOtp.mockResolvedValue({
      data: {},
      error: { status: 429, code: "over_request_rate_limit", message: "rate limited" },
    });
    const response = await magicLink.POST(
      jsonRequest(`${BASE}/api/auth/magic-link`, { email: "owner@example.test" }),
    );
    expect(response.status).toBe(429);
    expect((await response.json()).error.code).toBe("rate_limited");
  });

  it("answers an e-mail send limit like an unknown address (202 sent), reporting status and code only", async () => {
    const { reportError } = await import("@/lib/observability/report");
    const report = vi.mocked(reportError);
    report.mockClear();
    client.auth.signInWithOtp.mockResolvedValue({
      data: {},
      error: { status: 429, code: "over_email_send_rate_limit", message: "rate limited" },
    });
    const response = await magicLink.POST(
      jsonRequest(`${BASE}/api/auth/magic-link`, { email: "owner@example.test" }),
    );
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ status: "sent" });
    expect(report).toHaveBeenCalledTimes(1);
    expect(String(report.mock.calls[0]?.[0])).toContain("over_email_send_rate_limit");
    expect(String(report.mock.calls[0]?.[0])).not.toContain("owner@example.test");
  });

  it("reports an auth-server failure as 502 instead of pretending the mail went out", async () => {
    client.auth.signInWithOtp.mockResolvedValue({
      data: {},
      error: { status: 500, code: "unexpected_failure", message: "smtp down" },
    });
    const response = await magicLink.POST(
      jsonRequest(`${BASE}/api/auth/magic-link`, { email: "owner@example.test" }),
    );
    expect(response.status).toBe(502);
    expect((await response.json()).error.code).toBe("upstream_error");
  });

  it("rejects an invalid email and unknown fields", async () => {
    const bad = await magicLink.POST(jsonRequest(`${BASE}/api/auth/magic-link`, { email: "nope" }));
    expect(bad.status).toBe(400);
    const extra = await magicLink.POST(
      jsonRequest(`${BASE}/api/auth/magic-link`, { email: "owner@example.test", role: "admin" }),
    );
    expect(extra.status).toBe(400);
    expect(client.auth.signInWithOtp).not.toHaveBeenCalled();
  });
});

describe("GET /api/auth/callback", () => {
  async function redirectFor(query: string) {
    const response = await callback.GET(new Request(`${BASE}/api/auth/callback?${query}`));
    return { status: response.status, location: response.headers.get("location") };
  }

  // M0 acceptance test 12 with a role that is offered nothing: the same-origin next is followed as it is.
  it("exchanges the PKCE code and follows a same-origin next (a chef)", async () => {
    client = fakeSupabase({ claims: claimsFor("chef") });
    expect(await redirectFor("code=abc&next=%2Fcucina")).toEqual({
      status: 303,
      location: `${BASE}/cucina`,
    });
    expect(client.auth.exchangeCodeForSession).toHaveBeenCalledWith("abc");
  });

  it.each(["next=https://evil.example", "next=//evil.example", "next=%2F%2Fevil.example"])(
    "redirects %s to / for a chef (only same-origin relative paths are followed)",
    async (next) => {
      client = fakeSupabase({ claims: claimsFor("chef") });
      expect(await redirectFor(`code=abc&${next}`)).toEqual({ status: 303, location: `${BASE}/` });
    },
  );

  // The default fake session is an owner, so the same-origin next is carried inside the /password offer (fix/link-signin-password-offer, as the e-mail code).
  it("exchanges the PKCE code and carries a same-origin next inside an owner's password offer", async () => {
    expect(await redirectFor("code=abc&next=%2Ffatture")).toEqual({
      status: 303,
      location: `${BASE}/password?dopo=%2Ffatture`,
    });
    expect(client.auth.exchangeCodeForSession).toHaveBeenCalledWith("abc");
  });

  it.each(["next=https://evil.example", "next=//evil.example", "next=%2F%2Fevil.example"])(
    "carries %s as / inside an owner's password offer (only same-origin relative paths are followed)",
    async (next) => {
      expect(await redirectFor(`code=abc&${next}`)).toEqual({
        status: 303,
        location: `${BASE}/password?dopo=%2F`,
      });
    },
  );

  it("refuses token_hash links, which are not bound to the requesting browser (login CSRF)", async () => {
    expect((await redirectFor("token_hash=h1&type=magiclink")).location).toBe(
      `${BASE}/login?errore=link`,
    );
    expect(client.auth.verifyOtp).not.toHaveBeenCalled();
  });

  it("sends an expired or invalid link back to the login page", async () => {
    client.auth.exchangeCodeForSession.mockResolvedValue({
      data: {},
      error: { status: 400, message: "invalid" },
    });
    expect(await redirectFor("code=old&next=%2Ffatture")).toEqual({
      status: 303,
      location: `${BASE}/login?errore=link`,
    });
  });

  it("sends a link without code or token back to the login page", async () => {
    expect((await redirectFor("next=%2F")).location).toBe(`${BASE}/login?errore=link`);
  });
});

describe("POST /api/auth/logout", () => {
  it("signs out and returns 204", async () => {
    const response = await logout.POST(jsonRequest(`${BASE}/api/auth/logout`, {}));
    expect(response.status).toBe(204);
    // Local scope: leaving on one phone must not sign the owner out everywhere else.
    expect(client.auth.signOut).toHaveBeenCalledWith({ scope: "local" });
  });

  it("requires a session", async () => {
    client = fakeSupabase({ claims: null });
    const response = await logout.POST(jsonRequest(`${BASE}/api/auth/logout`, {}));
    expect(response.status).toBe(401);
  });

  it("works for a signed-in user without a tenant, so they can still leave", async () => {
    client = fakeSupabase({ claims: { sub: "d0000000-0000-4000-8000-00000000000d" } });
    const response = await logout.POST(jsonRequest(`${BASE}/api/auth/logout`, {}));
    expect(response.status).toBe(204);
  });

  it("requires a JSON request (CSRF guard)", async () => {
    const response = await logout.POST(new Request(`${BASE}/api/auth/logout`, { method: "POST" }));
    expect(response.status).toBe(415);
    expect(client.auth.signOut).not.toHaveBeenCalled();
  });
});

describe("POST /api/auth/magic-link response time", () => {
  const send = (body: unknown) => magicLink.POST(jsonRequest(`${BASE}/api/auth/magic-link`, body));

  it("pads a known address and an unknown one by the same floor", async () => {
    await send({ email: "owner@example.test" });
    client.auth.signInWithOtp.mockResolvedValueOnce({
      data: {},
      error: { status: 422, code: "otp_disabled", message: "Signups not allowed for otp" },
    });
    await send({ email: "stranger@example.test" });
    expect(floor.sleeps).toEqual([800, 800]);
  });

  it("does not pad a malformed body or a per-request rate limit", async () => {
    expect((await send({ email: "nope" })).status).toBe(400);
    client.auth.signInWithOtp.mockResolvedValueOnce({
      data: {},
      error: { status: 429, code: "over_request_rate_limit", message: "rate" },
    });
    expect((await send({ email: "owner@example.test" })).status).toBe(429);
    expect(floor.sleeps).toEqual([]);
  });

  it("pads an e-mail send limit like any other answer about an address", async () => {
    client.auth.signInWithOtp.mockResolvedValueOnce({
      data: {},
      error: { status: 429, code: "over_email_send_rate_limit", message: "rate" },
    });
    expect((await send({ email: "owner@example.test" })).status).toBe(202);
    expect(floor.sleeps).toEqual([800]);
  });
});
