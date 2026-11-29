import { describe, expect, it, vi } from "vitest";
import { verifyConnectorToken, type VerifiedJwt, type VerifyDeps } from "@/server/connector/verify";

vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

// MCP plan §2.2 "audience binding" and §7: only a token of our issuer, for `authenticated`, of OUR pre-registered client, marked by the hook, unexpired.
const NOW = Date.UTC(2026, 10, 29, 12, 0, 0);
const CLIENT = "0a000000-0000-4000-8000-0000000000c1";
const ENV = {
  NEXT_PUBLIC_SUPABASE_URL: "https://demo.supabase.co",
  NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY: "sb_publishable_fake",
  CONNECTOR_OAUTH_CLIENT_ID: CLIENT,
};
const GOOD = {
  sub: "bb000000-0000-4000-8000-000000000001",
  iss: "https://demo.supabase.co/auth/v1",
  aud: "authenticated",
  exp: NOW / 1000 + 3600,
  role: "authenticated",
  aal: "aal1",
  client_id: CLIENT,
  connector: true,
  session_id: "cf000000-0000-4000-8000-000000000001",
};

function deps(
  jwt: VerifiedJwt | null,
  env: Record<string, string | undefined> = ENV,
): VerifyDeps & { seen: string[] } {
  const seen: string[] = [];
  return {
    seen,
    env,
    now: () => NOW,
    verifySignature: async (token) => {
      seen.push(token);
      return jwt;
    },
  };
}
const es256 = (claims: Record<string, unknown>): VerifiedJwt => ({
  header: { alg: "ES256" },
  claims,
});

describe("verifyConnectorToken", () => {
  it("accepts a connector token of our client and keeps the token, the client and the login only", async () => {
    expect(await verifyConnectorToken("tok", deps(es256(GOOD)))).toEqual({
      token: "tok",
      clientId: CLIENT,
      scopes: [],
      expiresAt: GOOD.exp,
      extra: { authId: GOOD.sub },
    });
  });

  it("accepts an audience list that contains authenticated", async () => {
    expect(
      await verifyConnectorToken("tok", deps(es256({ ...GOOD, aud: ["x", "authenticated"] }))),
    ).toBeDefined();
  });

  it.each([
    ["a wrong issuer", { iss: "https://other.supabase.co/auth/v1" }],
    ["a wrong audience", { aud: "anon" }],
    ["another OAuth client", { client_id: "spike-client" }],
    ["no connector claim (the hook branch skipped)", { connector: undefined }],
    ["a connector claim that is not true", { connector: "true" }],
    ["an expired token", { exp: NOW / 1000 - 1 }],
    ["a token expiring now", { exp: NOW / 1000 }],
    ["a role other than authenticated", { role: "service_role" }],
    ["a subject that is not a uuid", { sub: "x" }],
  ])("refuses %s", async (_label, change) => {
    expect(await verifyConnectorToken("tok", deps(es256({ ...GOOD, ...change })))).toBeUndefined();
  });

  it("refuses a browser session token (no client_id)", async () => {
    const { client_id: _c, connector: _k, ...browser } = GOOD;
    expect(
      await verifyConnectorToken("tok", deps(es256({ ...browser, tenant_id: "x" }))),
    ).toBeUndefined();
  });

  it("refuses a token not signed with ES256 (the project's ECC P-256 key)", async () => {
    expect(
      await verifyConnectorToken("tok", deps({ header: { alg: "HS256" }, claims: GOOD })),
    ).toBeUndefined();
    expect(await verifyConnectorToken("tok", deps({ header: {}, claims: GOOD }))).toBeUndefined();
  });

  it("refuses a bad signature or a malformed token", async () => {
    expect(await verifyConnectorToken("not-a-jwt", deps(null))).toBeUndefined();
  });

  it("refuses everything, before any signature check, when CONNECTOR_OAUTH_CLIENT_ID is unset or blank", async () => {
    for (const value of [undefined, ""]) {
      const d = deps(es256(GOOD), { ...ENV, CONNECTOR_OAUTH_CLIENT_ID: value });
      expect(await verifyConnectorToken("tok", d)).toBeUndefined();
      expect(d.seen).toEqual([]);
    }
  });

  it("refuses no token, an empty one or an oversized one without checking a signature", async () => {
    const d = deps(es256(GOOD));
    expect(await verifyConnectorToken(undefined, d)).toBeUndefined();
    expect(await verifyConnectorToken("", d)).toBeUndefined();
    expect(await verifyConnectorToken("x".repeat(8193), d)).toBeUndefined();
    expect(d.seen).toEqual([]);
  });
});
