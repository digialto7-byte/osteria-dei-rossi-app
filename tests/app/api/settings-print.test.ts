import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  type FakeResult,
  type FakeSupabase,
} from "../../helpers/fake-supabase";

// Label printing PR 1 (plan 2026-12-13 §5): GET /api/settings/print, every role of a tenant, one print_settings call, never cached.
let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const route = await import("@/app/api/settings/print/route");
const URL_ = "http://localhost:3000/api/settings/print";
const ok = (data: unknown): FakeResult => ({ data, error: null });
const SETTINGS = { labelLengthMm: 40, printScalePct: 100, comandaPrint: false };

function as(role: string, result: FakeResult = ok(SETTINGS)) {
  client = fakeSupabase({ claims: claimsFor(role), rpc: { print_settings: [result] } });
}

beforeEach(() => as("owner"));

describe("GET /api/settings/print", () => {
  it.each(["owner", "admin", "chef", "waiter"])(
    "%s reads the settings (200, no-store)",
    async (role) => {
      as(role);
      const response = await route.GET(new Request(URL_));
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual(SETTINGS);
      expect(response.headers.get("cache-control")).toBe("no-store");
      expect(response.headers.has("x-offline-cache")).toBe(false);
      expect(client.rpc).toHaveBeenCalledWith("print_settings");
    },
  );

  it("a query string is a 400", async () => {
    expect((await route.GET(new Request(`${URL_}?x=1`))).status).toBe(400);
  });

  it("an extra key in the answer (a cost) is a 500, never passed on", async () => {
    as("owner", ok({ ...SETTINGS, unitCost: 1 }));
    const response = await route.GET(new Request(URL_));
    expect(response.status).toBe(500);
    expect(await response.text()).not.toContain("unitCost");
  });

  it("an out-of-range value from the database is refused too", async () => {
    as("owner", ok({ ...SETTINGS, labelLengthMm: 5 }));
    expect((await route.GET(new Request(URL_))).status).toBe(500);
  });

  it("an RPC error is a 500 that names no database text", async () => {
    as("owner", { data: null, error: { code: "42501", message: "secret detail" } });
    const response = await route.GET(new Request(URL_));
    expect(response.status).toBe(500);
    expect(await response.text()).not.toContain("secret detail");
  });
});
