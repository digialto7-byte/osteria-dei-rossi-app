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

const route = await import("@/app/api/reports/monthly-spend/route");

const BASE = "http://localhost:3000/api";
const ok = (data: unknown): FakeResult => ({ data, error: null });
const DOC = {
  month: "2026-11-01",
  totalEur: 1250,
  notCountedEur: 10,
  purchases: {
    eur: 250,
    groups: [
      { key: "carne_pesce", eur: 200 },
      { key: "unassigned", eur: 50 },
    ],
  },
  fixed: {
    month: "2026-11-01",
    fromInvoicesEur: 0,
    typedEur: 1000,
    totalEur: 1000,
    centres: [],
    typed: [
      { kind: "rent", eur: 1000 },
      { kind: "utilities", eur: 0 },
      { kind: "labour", eur: 0 },
    ],
  },
};

function as(role: string) {
  client = fakeSupabase({ claims: claimsFor(role), rpc: { monthly_spend: [ok(DOC)] } });
}
beforeEach(() => as("owner"));

const get = (query = "") => route.GET(new Request(`${BASE}/reports/monthly-spend${query}`));

describe("GET /api/reports/monthly-spend (owner and admin)", () => {
  it.each(["chef", "waiter"])("%s gets 403 before any RPC", async (role) => {
    as(role);
    expect((await get("?month=2026-11")).status).toBe(403);
    expect(client.rpc).not.toHaveBeenCalled();
  });

  it.each(["owner", "admin"])("%s gets the month asked for", async (role) => {
    as(role);
    const response = await get("?month=2026-11");
    expect(response.status).toBe(200);
    expect(client.rpc).toHaveBeenCalledWith("monthly_spend", { p_month: "2026-11-01" });
    const body = await response.json();
    expect(body).toEqual({ ...DOC, currentMonth: expect.stringMatching(/^\d{4}-\d{2}-01$/) });
  });

  it("without a month it reads the venue's current month", async () => {
    const response = await get();
    expect(response.status).toBe(200);
    const body = (await response.json()) as { currentMonth: string };
    expect(client.rpc).toHaveBeenCalledWith("monthly_spend", { p_month: body.currentMonth });
  });

  it.each([
    "?month=2026-13",
    "?month=0000-01",
    "?month=2026-1",
    "?month=2026-11-01",
    "?month=x",
    "?other=1",
  ])("%s is a 400 before any data RPC", async (query) => {
    expect((await get(query)).status).toBe(400);
    expect(dataRpcCalls(client)).toHaveLength(0);
  });
});
