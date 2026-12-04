import { beforeEach, describe, expect, it, vi } from "vitest";
import { PLATFORM_API_SCHEMAS } from "@/lib/platform/api";
import {
  OWNER_CLAIMS,
  dataRpcCalls,
  fakeSupabase,
  jsonRequest,
  routeContext,
  type FakeSupabase,
} from "../../../helpers/fake-supabase";

// SP5 PR 3 (docs/plans/2026-12-03-sp5-entitlements.md §5): the console's entitlement read and three writes. Each calls exactly one console function (which
// runs app.require_console first), parses its reply strictly, and maps the database's refusals to the listed errors.
let client: FakeSupabase;
const reportError = vi.fn();
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

const read = await import("@/app/api/platform/tenants/[id]/entitlements/route");
const plan = await import("@/app/api/platform/tenants/[id]/entitlements/plan/route");
const overrides = await import("@/app/api/platform/tenants/[id]/entitlements/overrides/route");
const mode = await import("@/app/api/platform/tenants/[id]/entitlements/mode/route");

const CONSOLE = {
  sub: "a7000000-0000-4000-8000-000000000001",
  role: "platform_staff",
  session_id: "c7000000-0000-4000-8000-000000000001",
  aal: "aal2",
};
const TENANT = "a0000000-0000-4000-8000-00000000000a";
const BASE = `http://127.0.0.1:3000/api/platform/tenants/${TENANT}/entitlements`;
const ex = PLATFORM_API_SCHEMAS;
const ok = (data: unknown) => [{ data, error: null }];
const fail = (code: string, message: string) => [{ data: null, error: { code, message } }];
const codeOf = async (response: Response) => (await response.json()).error.code as string;
const ctx = routeContext({ id: TENANT });

beforeEach(() => reportError.mockReset());

describe("GET …/entitlements", () => {
  it("calls platform_tenant_entitlements with the id and answers its reply", async () => {
    client = fakeSupabase({
      claims: CONSOLE,
      rpc: { platform_tenant_entitlements: ok(ex.tenantEntitlementsResponse.example) },
    });
    const response = await read.GET(new Request(BASE), ctx);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual(ex.tenantEntitlementsResponse.example);
    expect(dataRpcCalls(client, 0)).toEqual([
      ["platform_tenant_entitlements", { p_tenant: TENANT }],
    ]);
  });

  it("a reply with an unknown key (a cost) is a 500 and is not echoed", async () => {
    client = fakeSupabase({
      claims: CONSOLE,
      rpc: {
        platform_tenant_entitlements: ok({ ...ex.tenantEntitlementsResponse.example, cost: 12 }),
      },
    });
    const response = await read.GET(new Request(BASE), ctx);
    expect(response.status).toBe(500);
    expect(JSON.stringify(await response.json())).not.toContain("cost");
  });

  it("an unknown venue is 404 tenant_not_found; an uppercase id is 404 before any RPC", async () => {
    client = fakeSupabase({
      claims: CONSOLE,
      rpc: { platform_tenant_entitlements: fail("P0002", "tenant_not_found") },
    });
    expect(await codeOf(await read.GET(new Request(BASE), ctx))).toBe("tenant_not_found");
    client = fakeSupabase({ claims: CONSOLE });
    const upper = TENANT.toUpperCase();
    expect((await read.GET(new Request(BASE), routeContext({ id: upper }))).status).toBe(404);
    expect(dataRpcCalls(client, 0)).toEqual([]);
  });

  it("a venue token (an owner) is refused before any RPC", async () => {
    client = fakeSupabase({ claims: OWNER_CLAIMS });
    const response = await read.GET(new Request(BASE), ctx);
    expect(response.status).toBe(409);
    expect(await codeOf(response)).toBe("console_selection_required");
    expect(dataRpcCalls(client, 0)).toEqual([]);
  });
});

describe("POST …/entitlements/plan", () => {
  it("calls platform_set_plan with the plan key", async () => {
    client = fakeSupabase({
      claims: CONSOLE,
      rpc: { platform_set_plan: ok(ex.setPlanResponse.example) },
    });
    const response = await plan.POST(jsonRequest(`${BASE}/plan`, { planKey: "tier-1" }), ctx);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual(ex.setPlanResponse.example);
    expect(dataRpcCalls(client, 0)).toEqual([
      ["platform_set_plan", { p_tenant: TENANT, p_plan: "tier-1" }],
    ]);
  });

  it("an unknown plan (the database's 22023) is 400 invalid_request; a malformed key is 400 before any RPC", async () => {
    client = fakeSupabase({
      claims: CONSOLE,
      rpc: { platform_set_plan: fail("22023", "plan_unknown") },
    });
    expect(
      await codeOf(await plan.POST(jsonRequest(`${BASE}/plan`, { planKey: "tier-9" }), ctx)),
    ).toBe("invalid_request");
    client = fakeSupabase({ claims: CONSOLE });
    expect((await plan.POST(jsonRequest(`${BASE}/plan`, { planKey: "Tier 1" }), ctx)).status).toBe(
      400,
    );
    expect(dataRpcCalls(client, 0)).toEqual([]);
  });
});

describe("POST …/entitlements/overrides", () => {
  const body = {
    featureKey: "stock",
    enabled: false,
    reasonCode: "unpaid",
    expiresAt: "2026-12-31T23:00:00.000Z",
  };

  it("calls platform_set_feature_override with the five arguments", async () => {
    client = fakeSupabase({
      claims: CONSOLE,
      rpc: {
        platform_set_feature_override: ok({
          featureKey: "stock",
          enabled: false,
          expiresAt: body.expiresAt,
        }),
      },
    });
    const response = await overrides.POST(jsonRequest(`${BASE}/overrides`, body), ctx);
    expect(response.status).toBe(200);
    expect(dataRpcCalls(client, 0)).toEqual([
      [
        "platform_set_feature_override",
        {
          p_tenant: TENANT,
          p_feature: "stock",
          p_enabled: false,
          p_reason: "unpaid",
          p_expires_at: body.expiresAt,
        },
      ],
    ]);
  });

  it("a free-text reason, a missing expiresAt or an extra key is 400 before any RPC", async () => {
    for (const bad of [
      { ...body, reasonCode: "Non pagato!" },
      { featureKey: "stock", enabled: false, reasonCode: "unpaid" },
      { ...body, monthlyLimit: 10 },
      { ...body, featureKey: "Stock" },
    ]) {
      client = fakeSupabase({ claims: CONSOLE });
      expect((await overrides.POST(jsonRequest(`${BASE}/overrides`, bad), ctx)).status).toBe(400);
      expect(dataRpcCalls(client, 0)).toEqual([]);
    }
  });

  it("core, a past expiry or an unknown key (the database's 22023) is 400 invalid_request", async () => {
    for (const message of ["feature_not_switchable", "expires_at_past", "feature_unknown"]) {
      client = fakeSupabase({
        claims: CONSOLE,
        rpc: { platform_set_feature_override: fail("22023", message) },
      });
      expect(await codeOf(await overrides.POST(jsonRequest(`${BASE}/overrides`, body), ctx))).toBe(
        "invalid_request",
      );
    }
  });
});

describe("POST …/entitlements/mode", () => {
  it("enforce with confirm calls platform_set_entitlement_mode", async () => {
    client = fakeSupabase({
      claims: CONSOLE,
      rpc: { platform_set_entitlement_mode: ok(ex.setModeResponse.example) },
    });
    const response = await mode.POST(
      jsonRequest(`${BASE}/mode`, { mode: "enforce", confirm: true }),
      ctx,
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual(ex.setModeResponse.example);
    expect(dataRpcCalls(client, 0)).toEqual([
      ["platform_set_entitlement_mode", { p_tenant: TENANT, p_mode: "enforce" }],
    ]);
  });

  it("enforce without confirm is 400 before any RPC; observe needs none", async () => {
    client = fakeSupabase({ claims: CONSOLE });
    expect((await mode.POST(jsonRequest(`${BASE}/mode`, { mode: "enforce" }), ctx)).status).toBe(
      400,
    );
    expect(dataRpcCalls(client, 0)).toEqual([]);
    client = fakeSupabase({
      claims: CONSOLE,
      rpc: { platform_set_entitlement_mode: ok({ changed: true, mode: "observe" }) },
    });
    expect((await mode.POST(jsonRequest(`${BASE}/mode`, { mode: "observe" }), ctx)).status).toBe(
      200,
    );
  });

  it("an unknown mode is 400 before any RPC", async () => {
    client = fakeSupabase({ claims: CONSOLE });
    expect((await mode.POST(jsonRequest(`${BASE}/mode`, { mode: "off" }), ctx)).status).toBe(400);
    expect(dataRpcCalls(client, 0)).toEqual([]);
  });
});
