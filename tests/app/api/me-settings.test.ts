import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  OWNER_CLAIMS,
  type FakeResult,
  type FakeSupabase,
} from "../../helpers/fake-supabase";
import { ME_FEATURES } from "../../helpers/me-data";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
const reportError = vi.fn();
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

const me = await import("@/app/api/me/route");

const ok = (data: unknown): FakeResult => ({ data, error: null });
const ME_ROW = {
  id: "a1000000-0000-4000-8000-00000000000a",
  display_name: "Titolare Demo",
  role: "owner",
  tenant: { id: OWNER_CLAIMS.tenant_id, name: "Osteria Demo", demo_data_since: null },
};
const SETTINGS = {
  timeZone: "Europe/Rome",
  locale: "it",
  currency: "EUR",
  receiptTypes: ["scontrino", "fattura"],
  paymentTypes: ["cash", "card", "other"],
};
const call = () => me.GET(new Request("http://localhost:3000/api/me"));
function as(role: string, rpc: FakeResult, row: unknown = { ...ME_ROW, role }) {
  client = fakeSupabase({ claims: claimsFor(role), meRow: row, rpc: { tenant_settings: [rpc] } });
}

beforeEach(() => {
  reportError.mockClear();
  as("owner", ok(SETTINGS));
});

describe("GET /api/me with settings (SP1 step 9)", () => {
  it("answers today's keys plus `settings` from the tenant_settings RPC", async () => {
    const response = await call();
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      user: { id: ME_ROW.id, displayName: "Titolare Demo", role: "owner" },
      tenant: { id: OWNER_CLAIMS.tenant_id, name: "Osteria Demo", isDemo: false },
      settings: SETTINGS,
      features: ME_FEATURES, // re-pinned on purpose by SP5 (PR 1): /api/me gains `features` from my_features
    });
    // re-pinned on purpose by SP5 (PR 1; was 1): tenant_settings, then my_features.
    expect(client.rpc).toHaveBeenCalledTimes(2);
    expect(client.rpc).toHaveBeenCalledWith("tenant_settings");
    expect(client.rpc).toHaveBeenCalledWith("my_features");
  });

  it.each(["owner", "admin", "waiter"])("stays offline-cacheable for %s", async (role) => {
    as(role, ok(SETTINGS));
    expect((await call()).headers.get("x-offline-cache")).toBe("1");
  });

  it("stays out of the offline cache for the chef", async () => {
    as("chef", ok(SETTINGS));
    const response = await call();
    expect(response.status).toBe(200);
    expect(response.headers.has("x-offline-cache")).toBe(false);
  });

  it("an RPC error is a 500, reported with the code only", async () => {
    as("owner", { data: null, error: { code: "XX000", message: "secret detail Osteria Demo" } });
    const response = await call();
    expect(response.status).toBe(500);
    expect(await response.text()).not.toContain("secret");
    expect(reportError).toHaveBeenCalledTimes(1);
    expect(String((reportError.mock.calls[0]![0] as Error).message)).toBe(
      "tenant_settings failed: XX000",
    );
  });

  it.each([
    ["no settings at all", null],
    ["an injected vatRates", { ...SETTINGS, vatRates: [0, 4, 10, 22] }],
    ["another currency", { ...SETTINGS, currency: "USD" }],
    ["an unknown zone", { ...SETTINGS, timeZone: "Not/AZone" }],
    ["an empty list", { ...SETTINGS, paymentTypes: [] }],
  ])("the strict output refuses %s with a 500, never a default", async (_name, bad) => {
    as("waiter", ok(bad));
    const response = await call();
    expect(response.status).toBe(500);
    expect(JSON.stringify(await response.json())).not.toContain("vatRates");
    expect(reportError).toHaveBeenCalledTimes(1);
  });

  it("SP5 test 6: a waiter's features are keys only, and the reply carries no money key", async () => {
    as("waiter", ok(SETTINGS));
    const json = await (await call()).json();
    expect(json.features).toEqual(ME_FEATURES);
    for (const key of json.features as unknown[]) expect(key).toMatch(/^[a-z][a-z0-9_.:-]*$/);
    // M0 test 10's rule on the payload's keys (the feature names are values, e.g. "costing", not cost fields).
    const keys: string[] = [];
    const walk = (v: unknown): void => {
      if (Array.isArray(v)) v.forEach(walk);
      else if (v && typeof v === "object")
        for (const [k, inner] of Object.entries(v)) {
          keys.push(k);
          walk(inner);
        }
    };
    walk(json);
    expect(keys.filter((k) => /cost|price|margin|amount|limit|total/i.test(k))).toEqual([]);
  });

  it("passes the features a tenant has, e.g. without costing", async () => {
    client = fakeSupabase({
      claims: claimsFor("owner"),
      meRow: ME_ROW,
      rpc: { tenant_settings: [ok(SETTINGS)], my_features: [ok(["core", "exports", "orders"])] },
    });
    expect((await (await call()).json()).features).toEqual(["core", "exports", "orders"]);
  });

  it.each([
    ["an object instead of a key", [{ key: "costing", monthlyLimit: 50 }]],
    ["a key that is not a key", ["Costing Plus"]],
    ["no list", null],
  ])("the strict output refuses %s with a 500", async (_name, bad) => {
    client = fakeSupabase({
      claims: claimsFor("owner"),
      meRow: ME_ROW,
      rpc: { tenant_settings: [ok(SETTINGS)], my_features: [ok(bad)] },
    });
    expect((await call()).status).toBe(500);
  });

  it("a my_features error is a 500 reported with the code only", async () => {
    client = fakeSupabase({
      claims: claimsFor("owner"),
      meRow: ME_ROW,
      rpc: {
        tenant_settings: [ok(SETTINGS)],
        my_features: [{ data: null, error: { code: "42501", message: "secret Osteria" } }],
      },
    });
    const response = await call();
    expect(response.status).toBe(500);
    expect(await response.text()).not.toContain("secret");
    expect(String((reportError.mock.calls[0]![0] as Error).message)).toBe(
      "my_features failed: 42501",
    );
  });

  it("does not read the settings for a user without a membership (403 first)", async () => {
    as("owner", ok(SETTINGS), null);
    expect((await call()).status).toBe(403);
    expect(client.rpc).not.toHaveBeenCalled();
  });
});
