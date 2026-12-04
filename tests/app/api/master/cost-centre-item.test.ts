import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  jsonRequest,
  routeContext,
  type FakeResult,
  type FakeSupabase,
} from "../../../helpers/fake-supabase";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const item = await import("@/app/api/cost-centres/[id]/route");

const BASE = "http://localhost:3000/api/cost-centres";
const ID = "cc000000-0000-4000-8000-000000000001";
const ROW = { id: ID, name: "Pulizie", is_active: true, counts_as_fixed: true };
const ok = (data: unknown): FakeResult => ({ data, error: null });

function as(role: string, results: Record<string, FakeResult[]> = {}) {
  client = fakeSupabase({ claims: claimsFor(role), results });
}
const patch = (body: unknown, id = ID) =>
  item.PATCH(jsonRequest(`${BASE}/${id}`, body, { method: "PATCH" }), routeContext({ id }));

beforeEach(() => as("owner", { cost_centre: [ok(ROW)] }));

describe("PATCH /api/cost-centres/[id]", () => {
  it("renames with the trimmed name", async () => {
    as("owner", { cost_centre: [ok({ ...ROW, name: "Pulizia locali" })] });
    const response = await patch({ name: "  Pulizia locali " });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      costCentre: { id: ID, name: "Pulizia locali", isActive: true, countsAsFixed: true },
    });
    expect(client.from).toHaveBeenCalledWith("cost_centre");
    expect(client.query.update).toHaveBeenCalledWith({ name: "Pulizia locali" });
    expect(client.query.eq).toHaveBeenCalledWith("id", ID);
  });

  it("deactivates and reactivates", async () => {
    as("admin", { cost_centre: [ok({ ...ROW, is_active: false })] });
    expect((await patch({ isActive: false })).status).toBe(200);
    expect(client.query.update).toHaveBeenCalledWith({ is_active: false });
    as("owner", { cost_centre: [ok(ROW)] });
    expect((await patch({ isActive: true })).status).toBe(200);
    expect(client.query.update).toHaveBeenCalledWith({ is_active: true });
  });

  it("switches «Conta nei costi fissi» off and on (founder 2026-12-03)", async () => {
    as("owner", { cost_centre: [ok({ ...ROW, counts_as_fixed: false })] });
    const response = await patch({ countsAsFixed: false });
    expect(response.status).toBe(200);
    expect(client.query.update).toHaveBeenCalledWith({ counts_as_fixed: false });
    expect((await response.json()).costCentre.countsAsFixed).toBe(false);
    as("admin", { cost_centre: [ok(ROW)] });
    expect((await patch({ countsAsFixed: true })).status).toBe(200);
    expect(client.query.update).toHaveBeenCalledWith({ counts_as_fixed: true });
  });

  it.each([
    ["an empty body", {}],
    ["a non-boolean countsAsFixed", { countsAsFixed: "yes" }],
    ["a blank name", { name: "   " }],
    ["a 61-char name", { name: "x".repeat(61) }],
    ["an unknown key", { name: "Gas", tenantId: "x" }],
    ["a non-boolean isActive", { isActive: "no" }],
  ])("answers 400 for %s without querying", async (_name, body) => {
    expect((await patch(body)).status).toBe(400);
    expect(client.from).not.toHaveBeenCalled();
  });

  it("answers 404 for an id that is not a uuid, without querying", async () => {
    expect((await patch({ isActive: false }, "abc")).status).toBe(404);
    expect(client.from).not.toHaveBeenCalled();
  });

  it("answers 409 duplicate_name with a clear Italian message when the name exists (any case)", async () => {
    as("owner", {
      cost_centre: [
        {
          data: null,
          error: {
            code: "23505",
            message: 'duplicate key value violates unique constraint "cost_centre_name_uq"',
          },
        },
      ],
    });
    const response = await patch({ name: "GAS" });
    expect(response.status).toBe(409);
    const { error } = await response.json();
    expect(error.code).toBe("duplicate_name");
    expect(error.message).toBe("Esiste già un centro di costo con questo nome.");
  });

  it("answers 404 when RLS hides the row", async () => {
    as("owner", { cost_centre: [ok(null)] });
    expect((await patch({ isActive: false })).status).toBe(404);
  });

  it.each(["chef", "waiter"])("answers 403 for a %s before any query", async (role) => {
    as(role);
    expect((await patch({ isActive: false })).status).toBe(403);
    expect(client.from).not.toHaveBeenCalled();
  });

  it("has no DELETE handler (nothing is deleted, only deactivated)", () => {
    expect("DELETE" in item).toBe(false);
  });
});
