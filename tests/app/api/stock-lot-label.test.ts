import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  type FakeResult,
  type FakeSupabase,
} from "../../helpers/fake-supabase";

// Label printing PR 1 (plan 2026-12-13 §3): GET /api/stock/lots/:id/label, the decant label; owner, admin and chef; no cost.
let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const route = await import("@/app/api/stock/lots/[id]/label/route");
const LOT_ID = "a4000000-0000-4000-8000-000000000001";
const URL_ = `http://localhost:3000/api/stock/lots/${LOT_ID}/label`;
const LABEL = {
  rawLotId: LOT_ID,
  ingredientId: "a3000000-0000-4000-8000-000000000001",
  ingredientName: "Mozzarella (demo)",
  receivedOn: "2026-12-12",
  expiry: "2026-12-20",
  supplierLotCode: "MOZ-77",
  supplierName: "Caseificio (demo)",
};
const ok = (data: unknown): FakeResult => ({ data, error: null });

function as(role: string, result: FakeResult = ok(LABEL)) {
  client = fakeSupabase({ claims: claimsFor(role), rpc: { raw_lot_label: [result] } });
}
const get = (id = LOT_ID) =>
  route.GET(new Request(URL_.replace(LOT_ID, id)), { params: Promise.resolve({ id }) });

beforeEach(() => as("chef"));

describe("GET /api/stock/lots/:id/label", () => {
  it.each(["owner", "admin", "chef"])("%s reads the decant label (200, no-store)", async (role) => {
    as(role);
    const response = await get();
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual(LABEL);
    expect(response.headers.get("cache-control")).toBe("no-store");
    expect(client.rpc).toHaveBeenCalledWith("raw_lot_label", { p_lot: LOT_ID });
  });

  it("the waiter gets 403 before any RPC", async () => {
    as("waiter");
    expect((await get()).status).toBe(403);
    expect(client.rpc).not.toHaveBeenCalled();
  });

  it("a malformed id is a 404 that never reaches raw_lot_label (withApi's rule for params)", async () => {
    expect((await get("not-a-uuid")).status).toBe(404);
    expect(client.rpc).not.toHaveBeenCalledWith("raw_lot_label", expect.anything());
  });

  it("P0002 lot_not_found (another tenant's or unknown) is a 404", async () => {
    as("chef", { data: null, error: { code: "P0002", message: "lot_not_found" } });
    const response = await get();
    expect(response.status).toBe(404);
    expect((await response.json()).error.code).toBe("not_found");
  });

  it("null expiry and lot code pass", async () => {
    as("chef", ok({ ...LABEL, expiry: null, supplierLotCode: null }));
    expect((await get()).status).toBe(200);
  });

  it("an injected cost key is a 500 and is never passed on", async () => {
    as("chef", ok({ ...LABEL, unitCost: 4.2 }));
    const response = await get();
    expect(response.status).toBe(500);
    expect(await response.text()).not.toContain("unitCost");
  });
});
