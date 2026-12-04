import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  jsonRequest,
  routeContext,
  type FakeResult,
  type FakeSupabase,
  dataRpcCalls,
} from "../../../helpers/fake-supabase";

// Manual ingredient price (plan 2026-12-01): PUT /api/ingredients/:id/manual-price, owner and admin only; the body is the price alone.
let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const route = await import("@/app/api/ingredients/[id]/manual-price/route");

const SAFFRON = "1a000000-0000-4000-8000-000000000001";
const URL_ = `http://localhost:3000/api/ingredients/${SAFFRON}/manual-price`;
const ok = (data: unknown): FakeResult => ({ data, error: null });
const failure = (code: string, message: string): FakeResult => ({
  data: null,
  error: { code, message },
});
const SET = ok({
  ingredientId: SAFFRON,
  basis: "manual",
  validFrom: "2026-12-01T10:00:00+00:00",
  unitPriceEur: 2.5,
});

function as(role: string, results: FakeResult[] = [SET]) {
  client = fakeSupabase({ claims: claimsFor(role), rpc: { set_ingredient_manual_price: results } });
}
const put = (body: unknown, init: RequestInit = {}, id = SAFFRON) =>
  route.PUT(jsonRequest(URL_, body, { method: "PUT", ...init }), routeContext({ id }));
beforeEach(() => as("owner"));

describe("PUT /api/ingredients/:id/manual-price", () => {
  it("owner and admin set the price through one RPC", async () => {
    for (const role of ["owner", "admin"]) {
      as(role);
      const response = await put({ unitPriceEur: 2.5 });
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({
        ingredientId: SAFFRON,
        basis: "manual",
        validFrom: "2026-12-01T10:00:00+00:00",
        unitPriceEur: 2.5,
      });
      expect(dataRpcCalls(client)).toHaveLength(1);
      expect(client.rpc).toHaveBeenCalledWith("set_ingredient_manual_price", {
        p_ingredient: SAFFRON,
        p_unit_price: 2.5,
      });
    }
  });

  it("chef and waiter get 403 before any RPC", async () => {
    for (const role of ["chef", "waiter"]) {
      as(role);
      expect((await put({ unitPriceEur: 2.5 })).status).toBe(403);
      expect(dataRpcCalls(client)).toHaveLength(0);
    }
  });

  it("400 for a bad price or any extra key (validFrom never comes from the client)", async () => {
    for (const body of [
      {},
      { unitPriceEur: 0 },
      { unitPriceEur: -1 },
      { unitPriceEur: 100000.01 },
      { unitPriceEur: 1.23456 },
      { unitPriceEur: "2,50" },
      { unitPriceEur: 2.5, validFrom: "2020-01-01T00:00:00Z" },
    ]) {
      expect((await put(body)).status).toBe(400);
    }
    expect((await put({ unitPriceEur: 2.5 }, {}, "x")).status).toBe(404);
    expect(dataRpcCalls(client)).toHaveLength(0);
  });

  it("maps the database refusals: 422 price_invalid, 404 not_found, 403", async () => {
    as("owner", [failure("P0001", "price_invalid")]);
    const invalid = await put({ unitPriceEur: 2.5 });
    expect(invalid.status).toBe(422);
    expect((await invalid.json()).error.code).toBe("price_invalid");
    as("owner", [failure("P0002", "not_found")]);
    expect((await put({ unitPriceEur: 2.5 })).status).toBe(404);
    as("owner", [failure("42501", "denied")]);
    expect((await put({ unitPriceEur: 2.5 })).status).toBe(403);
  });
});
