import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  type FakeResult,
  type FakeSupabase,
} from "../../helpers/fake-supabase";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
const reportError = vi.fn();
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

const { withApi } = await import("@/lib/api/with-api");
const { z } = await import("zod");

const ok = (data: unknown): FakeResult => ({ data, error: null });
const DISABLED: FakeResult = {
  data: null,
  error: { code: "P0001", message: "feature_disabled", details: "costing" },
};
const handler = vi.fn(async () => Response.json({ ran: true }));

function as(role: string, featureCheck: FakeResult[]) {
  client = fakeSupabase({ claims: claimsFor(role), rpc: { feature_check: featureCheck } });
}

beforeEach(() => {
  reportError.mockClear();
  handler.mockClear();
  as("owner", [ok("allowed")]);
});

describe("withApi({ feature }) (SP5, plan §3 point 2)", () => {
  it("asks feature_check with the key and the route's entry, then runs the handler", async () => {
    const route = withApi({ roles: ["owner"], feature: "costing" }, handler);
    const response = await route(new Request("http://localhost:3000/api/costs/abc?x=1"));
    expect(response.status).toBe(200);
    expect(handler).toHaveBeenCalledTimes(1);
    expect(client.rpc).toHaveBeenCalledWith("feature_check", {
      p_key: "costing",
      p_entry: "api/costs:get",
    });
  });

  it("observe: an observed answer runs the handler like allowed", async () => {
    as("owner", [ok("observed")]);
    const route = withApi({ roles: ["owner"], feature: "costing" }, handler);
    expect((await route(new Request("http://localhost:3000/api/costs"))).status).toBe(200);
    expect(handler).toHaveBeenCalledTimes(1);
  });

  it("enforce: feature_disabled is a 403 before any work (no body parse, no handler)", async () => {
    as("owner", [DISABLED]);
    const route = withApi(
      { roles: ["owner"], feature: "costing", body: z.strictObject({ a: z.string() }) },
      handler,
    );
    const response = await route(
      new Request("http://localhost:3000/api/costs", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: "not json",
      }),
    );
    expect(response.status).toBe(403);
    const json = await response.json();
    expect(json.error.code).toBe("feature_disabled");
    expect(JSON.stringify(json)).not.toContain("costing");
    expect(handler).not.toHaveBeenCalled();
    expect(reportError).not.toHaveBeenCalled();
  });

  it("the role check comes first: a refused role never asks feature_check", async () => {
    as("waiter", [ok("allowed")]);
    const route = withApi({ roles: ["owner"], feature: "costing" }, handler);
    expect((await route(new Request("http://localhost:3000/api/costs"))).status).toBe(403);
    expect(client.rpc).not.toHaveBeenCalledWith("feature_check", expect.anything());
  });

  it("any other RPC error is a 500 reported with the code only", async () => {
    as("owner", [{ data: null, error: { code: "XX000", message: "secret detail" } }]);
    const route = withApi({ roles: ["owner"], feature: "costing" }, handler);
    const response = await route(new Request("http://localhost:3000/api/costs"));
    expect(response.status).toBe(500);
    expect(await response.text()).not.toContain("secret");
    expect(String((reportError.mock.calls[0]![0] as Error).message)).toBe(
      "feature_check failed: XX000",
    );
    expect(handler).not.toHaveBeenCalled();
  });

  it("an unexpected answer is refused, not treated as allowed", async () => {
    as("owner", [ok("maybe")]);
    const route = withApi({ roles: ["owner"], feature: "costing" }, handler);
    expect((await route(new Request("http://localhost:3000/api/costs"))).status).toBe(500);
    expect(handler).not.toHaveBeenCalled();
  });

  it("a route without `feature` never calls feature_check", async () => {
    const route = withApi({ roles: ["owner"] }, handler);
    await route(new Request("http://localhost:3000/api/costs"));
    expect(client.rpc).not.toHaveBeenCalled();
  });
});
