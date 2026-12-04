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

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const linkRoute = await import("@/app/api/invoices/[id]/fixed-cost/route");
const monthsRoute = await import("@/app/api/fixed-costs/months/route");

const INVOICE = "e1000000-0000-4000-8000-0000000000e1";
const BASE = "http://localhost:3000/api";
const ok = (data: unknown): FakeResult => ({ data, error: null });
const LINKED = {
  invoiceId: INVOICE,
  category: "utilities",
  month: "2026-11-01",
  netEur: 100,
  linkedAt: "2026-12-02T10:00:00+00:00",
  blockedBy: null,
};
const MONTH = {
  month: "2026-12-01",
  fromInvoicesEur: 100,
  typedEur: 50,
  totalEur: 150,
  categories: [{ category: "utilities", fromInvoicesEur: 100, typedEur: 50, totalEur: 150 }],
};

function as(role: string, rpc: Record<string, FakeResult[]> = {}) {
  client = fakeSupabase({
    claims: claimsFor(role),
    rpc: {
      invoice_fixed_cost: [ok(LINKED)],
      set_invoice_fixed_cost: [ok(LINKED)],
      fixed_cost_months: [ok([MONTH])],
      ...rpc,
    },
  });
}
beforeEach(() => as("owner"));

const getLink = () =>
  linkRoute.GET(
    new Request(`${BASE}/invoices/${INVOICE}/fixed-cost`),
    routeContext({ id: INVOICE }),
  );
const putLink = (body: unknown) =>
  linkRoute.PUT(
    jsonRequest(`${BASE}/invoices/${INVOICE}/fixed-cost`, body, { method: "PUT" }),
    routeContext({ id: INVOICE }),
  );
const getMonths = () => monthsRoute.GET(new Request(`${BASE}/fixed-costs/months`));

describe("/api/invoices/:id/fixed-cost and /api/fixed-costs/months (owner and admin, founder 2026-12-02)", () => {
  it.each(["chef", "waiter"])("%s gets 403 before any RPC", async (role) => {
    as(role);
    expect((await getLink()).status).toBe(403);
    expect((await putLink({ category: "rent" })).status).toBe(403);
    expect((await getMonths()).status).toBe(403);
    expect(dataRpcCalls(client)).toHaveLength(0);
  });

  it.each(["owner", "admin"])("%s links an invoice and reads it back", async (role) => {
    as(role);
    const put = await putLink({ category: "utilities" });
    expect(put.status).toBe(200);
    expect(client.rpc).toHaveBeenCalledWith("set_invoice_fixed_cost", {
      p_invoice: INVOICE,
      p_category: "utilities",
    });
    expect(await (await getLink()).json()).toEqual(LINKED);
  });

  it("null unlinks; an unknown category or an extra field is a 400 before any RPC", async () => {
    await putLink({ category: null });
    expect(client.rpc).toHaveBeenCalledWith("set_invoice_fixed_cost", {
      p_invoice: INVOICE,
      p_category: null,
    });
    as("owner");
    expect((await putLink({ category: "food" })).status).toBe(400);
    expect((await putLink({ category: "rent", extra: 1 })).status).toBe(400);
    expect(dataRpcCalls(client)).toHaveLength(0);
  });

  it("a mixed invoice is a 409 invoice_has_stock_lines", async () => {
    as("owner", {
      set_invoice_fixed_cost: [
        { data: null, error: { code: "P0001", message: "invoice_has_stock_lines" } },
      ],
    });
    const response = await putLink({ category: "other" });
    expect(response.status).toBe(409);
    expect((await response.json()).error.code).toBe("invoice_has_stock_lines");
  });

  it("GET months asks for the last twelve months and returns the split", async () => {
    const response = await getMonths();
    expect(response.status).toBe(200);
    expect(client.rpc).toHaveBeenCalledWith("fixed_cost_months", {
      p_from: expect.stringMatching(/^\d{4}-\d{2}-01$/),
      p_to: expect.stringMatching(/^\d{4}-\d{2}-01$/),
    });
    expect(await response.json()).toEqual({ months: [MONTH] });
  });
});
