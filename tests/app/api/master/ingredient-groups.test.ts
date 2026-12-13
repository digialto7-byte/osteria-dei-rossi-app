import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  jsonRequest,
  type FakeResult,
  type FakeSupabase,
} from "../../../helpers/fake-supabase";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const groups = await import("@/app/api/ingredients/groups/route");
const suggestions = await import("@/app/api/ingredients/group-suggestions/route");

const BASE = "http://localhost:3000/api/ingredients";
const A = "1a000000-0000-4000-8000-00000000001a";
const B = "1b000000-0000-4000-8000-00000000001b";
const ok = (data: unknown): FakeResult => ({ data, error: null });

function as(role: string, results: Record<string, FakeResult[]> = {}) {
  client = fakeSupabase({ claims: claimsFor(role), results });
}

beforeEach(() => as("owner", { ingredient: [ok([{ id: A }, { id: B }])] }));

const patch = (body: unknown) =>
  groups.PATCH(jsonRequest(`${BASE}/groups`, body, { method: "PATCH" }));

describe("PATCH /api/ingredients/groups", () => {
  it("moves several items to a group and reports how many changed", async () => {
    const response = await patch({ ids: [A, B], group: "bevande" });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ updated: 2 });
    expect(client.query.update).toHaveBeenCalledWith({ stock_group: "bevande" });
    expect(client.query.in).toHaveBeenCalledWith("id", [A, B]);
  });

  it("sets the drink flag alone, or back to «Da assegnare»", async () => {
    await patch({ ids: [A], isDrink: true });
    expect(client.query.update).toHaveBeenCalledWith({ is_drink: true });
    await patch({ ids: [A], group: null });
    expect(client.query.update).toHaveBeenCalledWith({ stock_group: null });
  });

  it.each([
    [{ ids: [A] }],
    [{ ids: [], group: "dolci" }],
    [{ ids: ["nope"], group: "dolci" }],
    [{ ids: [A], group: "secco" }],
    [{ ids: [A], group: "dolci", name: "x" }],
  ])("rejects %j", async (body) => {
    expect((await patch(body)).status).toBe(400);
    expect(client.query.update).not.toHaveBeenCalled();
  });

  it("a chef may not move items", async () => {
    as("chef");
    expect((await patch({ ids: [A], group: "dolci" })).status).toBe(403);
  });
});

describe("GET /api/ingredients/group-suggestions", () => {
  it("suggests a group for items «Da assegnare» by keyword, pre-ticking drinks, and skips the rest", async () => {
    as("owner", {
      ingredient: [
        ok([
          { id: A, name: "COCA COLA 33 CL", is_drink: false },
          { id: B, name: "Spese Trasporto (AC)", is_drink: false },
          { id: "c", name: "Manzo muscolo", is_drink: false },
        ]),
      ],
    });
    const response = await suggestions.GET(new Request(`${BASE}/group-suggestions`));
    expect(await response.json()).toEqual({
      suggestions: [
        { id: A, group: "bevande", isDrink: true },
        { id: "c", group: "carne_pesce", isDrink: false },
      ],
    });
    expect(client.query.is).toHaveBeenCalledWith("stock_group", null);
    expect(client.query.update).not.toHaveBeenCalled();
  });

  it("a chef may not ask", async () => {
    as("chef");
    expect((await suggestions.GET(new Request(`${BASE}/group-suggestions`))).status).toBe(403);
  });
});
