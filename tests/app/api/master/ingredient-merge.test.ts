import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  dataRpcCalls,
  fakeSupabase,
  jsonRequest,
  routeContext,
  type FakeResult,
  type FakeSupabase,
} from "../../../helpers/fake-supabase";

// «Unisci con…» (docs/plans/2026-12-13-merge-ingredients.md): GET /api/ingredients/:id/merge?target=… (preview) and
// POST {targetId} (merge). Owner and admin only; the database's refusals come back as 409 with an Italian sentence.
let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const route = await import("@/app/api/ingredients/[id]/merge/route");

const SOURCE = "1a000000-0000-4000-8000-000000000001";
const TARGET = "1a000000-0000-4000-8000-000000000002";
const URL_ = `http://localhost:3000/api/ingredients/${SOURCE}/merge`;
const ok = (data: unknown): FakeResult => ({ data, error: null });
const failure = (code: string, message: string, details: string | null = null): FakeResult => ({
  data: null,
  error: { code, message, details },
});

const PREVIEW = {
  source: { id: SOURCE, name: "Parmigiano", baseUnit: "kg" },
  target: { id: TARGET, name: "Parmigiano Reggiano", baseUnit: "kg" },
  supplierItems: 2,
  invoiceLines: 1,
  recipes: [{ key: "k1", name: "Sugo", version: 3, isActive: true, combined: false }],
  stockByLocation: [],
  staffMealRule: "none",
  allergensAdded: [],
  groupCopied: null,
  blockers: [],
  warnings: [],
};
const MERGED = {
  sourceId: SOURCE,
  targetId: TARGET,
  supplierItems: 2,
  recipes: 1,
  invoiceLines: 1,
  staffMealRule: "none",
  allergensAdded: [],
  groupCopied: null,
};

function as(role: string, rpc: Record<string, FakeResult[]> = {}) {
  client = fakeSupabase({
    claims: claimsFor(role),
    rpc: {
      merge_ingredients_preview: [ok(PREVIEW)],
      merge_ingredients: [ok(MERGED)],
      ...rpc,
    },
  });
}
const get = (query = `?target=${TARGET}`, id = SOURCE) =>
  route.GET(new Request(`${URL_}${query}`), routeContext({ id }));
const post = (body: unknown, id = SOURCE) =>
  route.POST(jsonRequest(URL_, body, { method: "POST" }), routeContext({ id }));
beforeEach(() => as("owner"));

describe("GET /api/ingredients/:id/merge (preview)", () => {
  it("owner and admin read the preview through one RPC, source from the path and target from the query", async () => {
    for (const role of ["owner", "admin"]) {
      as(role);
      const response = await get();
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({ preview: PREVIEW });
      expect(dataRpcCalls(client)).toHaveLength(1);
      expect(client.rpc).toHaveBeenCalledWith("merge_ingredients_preview", {
        p_source: SOURCE,
        p_target: TARGET,
      });
    }
  });

  it("chef and waiter get 403 before any RPC", async () => {
    for (const role of ["chef", "waiter"]) {
      as(role);
      expect((await get()).status).toBe(403);
      expect(dataRpcCalls(client)).toHaveLength(0);
    }
  });

  it("400 without a valid target, 404 for a bad path id, no RPC", async () => {
    for (const query of ["", "?target=nope"]) {
      const response = await get(query);
      expect(response.status).toBe(400);
      expect((await response.json()).error.message).toBe("Scegli l'ingrediente con cui unire.");
    }
    expect((await get(`?target=${TARGET}`, "nope")).status).toBe(404);
    expect(dataRpcCalls(client)).toHaveLength(0);
  });

  it("404 when either ingredient is not the tenant's; 422 for the same ingredient", async () => {
    as("owner", { merge_ingredients_preview: [failure("P0002", "not_found")] });
    expect((await get()).status).toBe(404);
    as("owner", { merge_ingredients_preview: [failure("P0001", "merge_same_ingredient")] });
    const response = await get(`?target=${SOURCE}`);
    expect(response.status).toBe(422);
    expect((await response.json()).error).toMatchObject({
      code: "merge_same_ingredient",
      message: "Scegli un ingrediente diverso da questo.",
    });
  });
});

describe("POST /api/ingredients/:id/merge", () => {
  it("owner and admin merge through one RPC", async () => {
    for (const role of ["owner", "admin"]) {
      as(role);
      const response = await post({ targetId: TARGET });
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({ merge: MERGED });
      expect(dataRpcCalls(client)).toHaveLength(1);
      expect(client.rpc).toHaveBeenCalledWith("merge_ingredients", {
        p_source: SOURCE,
        p_target: TARGET,
      });
    }
  });

  it("chef and waiter get 403 before any RPC", async () => {
    for (const role of ["chef", "waiter"]) {
      as(role);
      expect((await post({ targetId: TARGET })).status).toBe(403);
      expect(dataRpcCalls(client)).toHaveLength(0);
    }
  });

  it("400 for a missing or bad target, or any extra key", async () => {
    for (const body of [{}, { targetId: "nope" }, { targetId: TARGET, sourceId: SOURCE }]) {
      expect((await post(body)).status).toBe(400);
    }
    expect(dataRpcCalls(client)).toHaveLength(0);
  });

  it("a refusal is 409 with its code and an Italian sentence (the database message is never sent)", async () => {
    const cases: [string, string | null, string][] = [
      [
        "merge_source_has_stock",
        null,
        "Questo ingrediente ha ancora giacenza in magazzino: portala a zero con un conteggio (o usala) prima di unire.",
      ],
      [
        "merge_unit_mismatch",
        null,
        "I due ingredienti hanno unità base diverse: non si possono unire.",
      ],
      [
        "merge_recipe_conflict",
        '["Salamoia", "Brodo"]',
        "In queste ricette ci sono già tutti e due, con unità o resa diverse: correggile prima di unire. Salamoia, Brodo",
      ],
    ];
    for (const [code, details, message] of cases) {
      as("owner", { merge_ingredients: [failure("P0001", code, details)] });
      const response = await post({ targetId: TARGET });
      expect(response.status).toBe(409);
      expect((await response.json()).error).toMatchObject({ code, message });
    }
  });

  it("403 when Postgres refuses the role; an unknown database error is a 500 naming nothing", async () => {
    as("owner", { merge_ingredients: [failure("42501", "permission denied")] });
    expect((await post({ targetId: TARGET })).status).toBe(403);
    as("owner", { merge_ingredients: [failure("P0001", "something_else")] });
    const response = await post({ targetId: TARGET });
    expect(response.status).toBe(500);
    expect(JSON.stringify(await response.json())).not.toContain("something_else");
  });
});
