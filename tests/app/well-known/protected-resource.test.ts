import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { vi } from "vitest";

const root = await import("@/app/.well-known/oauth-protected-resource/route");
const pathForm = await import("@/app/.well-known/oauth-protected-resource/api/mcp/route");
const mcp = await import("@/app/api/mcp/route");

// MCP plan §3: RFC 9728 metadata pointing at the Supabase issuer, resource exactly <APP_ORIGIN>/api/mcp, GET and OPTIONS (CORS).
beforeEach(() => {
  vi.stubEnv("APP_ORIGIN", "https://app.digialto.com");
  vi.stubEnv("NEXT_PUBLIC_SUPABASE_URL", "https://demo.supabase.co");
  vi.stubEnv("NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY", "sb_publishable_fake");
});
afterEach(() => vi.unstubAllEnvs());

describe("/.well-known/oauth-protected-resource", () => {
  it.each([
    [
      "the path form",
      pathForm,
      "https://app.digialto.com/.well-known/oauth-protected-resource/api/mcp",
    ],
    ["the root form", root, "https://app.digialto.com/.well-known/oauth-protected-resource"],
  ])("%s names the issuer and the exact resource", async (_label, mod, url) => {
    const response = mod.GET(new Request(url));
    expect(response.status).toBe(200);
    const body = await response.json();
    expect(body.resource).toBe("https://app.digialto.com/api/mcp");
    expect(body.authorization_servers).toEqual(["https://demo.supabase.co/auth/v1"]);
    expect(response.headers.get("access-control-allow-origin")).toBe("*");
  });

  it("answers the CORS preflight", async () => {
    const response = pathForm.OPTIONS();
    expect(response.status).toBeLessThan(300);
    expect(response.headers.get("access-control-allow-methods")).toContain("GET");
  });
});

describe("/api/mcp route module", () => {
  it("DELETE is 405 (stateless: there is no session to end)", () => {
    expect(mcp.DELETE().status).toBe(405);
  });

  it("an unauthenticated POST is 401 with WWW-Authenticate", async () => {
    const response = await mcp.POST(
      new Request("https://app.digialto.com/api/mcp", {
        method: "POST",
        headers: {
          "content-type": "application/json",
          accept: "application/json, text/event-stream",
        },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
      }),
    );
    expect(response.status).toBe(401);
    expect(response.headers.get("www-authenticate")).toMatch(/^Bearer /);
  });
});
