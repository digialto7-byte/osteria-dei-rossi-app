import { existsSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  dataRpcCalls,
  fakeSupabase,
  type FakeResult,
  type FakeSupabase,
} from "../../../helpers/fake-supabase";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const monthsRoute = await import("@/app/api/fixed-costs/months/route");

const BASE = "http://localhost:3000/api";
const ok = (data: unknown): FakeResult => ({ data, error: null });
// Founder 2026-12-03: one row per cost centre from the approved invoices, plus the typed figures.
const MONTH = {
  month: "2026-12-01",
  fromInvoicesEur: 100,
  typedEur: 50,
  totalEur: 150,
  centres: [{ costCentreId: "cc000000-0000-4000-8000-0000000000c1", name: "Energia", netEur: 100 }],
  typed: [
    { kind: "rent", eur: 0 },
    { kind: "utilities", eur: 50 },
    { kind: "labour", eur: 0 },
  ],
};

function as(role: string) {
  client = fakeSupabase({ claims: claimsFor(role), rpc: { fixed_cost_months: [ok([MONTH])] } });
}
beforeEach(() => as("owner"));

const getMonths = (query = "") =>
  monthsRoute.GET(new Request(`${BASE}/fixed-costs/months${query}`));

describe("/api/fixed-costs/months (owner and admin)", () => {
  it.each(["chef", "waiter"])("%s gets 403 before any RPC", async (role) => {
    as(role);
    expect((await getMonths()).status).toBe(403);
    expect(client.rpc).not.toHaveBeenCalled();
  });

  it.each(["owner", "admin"])(
    "%s gets the last twelve months, per centre and typed",
    async (role) => {
      as(role);
      const response = await getMonths();
      expect(response.status).toBe(200);
      expect(client.rpc).toHaveBeenCalledWith("fixed_cost_months", {
        p_from: expect.stringMatching(/^\d{4}-\d{2}-01$/),
        p_to: expect.stringMatching(/^\d{4}-\d{2}-01$/),
      });
      expect(await response.json()).toEqual({ months: [MONTH] });
    },
  );

  it("a query string is a 400 before any RPC", async () => {
    expect((await getMonths("?from=2026-01-01")).status).toBe(400);
    // SP5: withApi's own module check (feature_check) runs first; the route's data RPC does not.
    expect(dataRpcCalls(client)).toHaveLength(0);
  });
});

describe("the manual invoice link is retired (founder 2026-12-03)", () => {
  it("has no /api/invoices/[id]/fixed-cost route and no «Costo fisso» picker any more", () => {
    expect(existsSync("src/app/api/invoices/[id]/fixed-cost/route.ts")).toBe(false);
    expect(existsSync("src/app/(owner)/fatture/[id]/fixed-cost-picker.tsx")).toBe(false);
  });
});
