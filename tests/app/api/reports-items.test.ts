import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  type FakeResult,
  type FakeSupabase,
  dataRpcCalls,
} from "../../helpers/fake-supabase";
import { ITEMS_ADMIN, ITEMS_OWNER } from "../../helpers/report-data";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
const reportError = vi.fn();
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

const route = await import("@/app/api/reports/items/route");
const BASE = "http://localhost:3000/api/reports/items";
const ok = (data: unknown): FakeResult => ({ data, error: null });
const BUSINESS_DATE = "2025-01-15";
const failure = (code: string, message: string): FakeResult => ({
  data: null,
  error: { code, message },
});

function as(role: string, reply?: FakeResult, businessDate: FakeResult = ok(BUSINESS_DATE)) {
  client = fakeSupabase({
    claims: role === "none" ? null : claimsFor(role),
    rpc: {
      kpi_items: [reply ?? ok(role === "admin" ? ITEMS_ADMIN : ITEMS_OWNER)],
      business_date_of: [businessDate],
    },
  });
}
const get = (query = "") =>
  (route.GET as (r: Request) => Promise<Response>)(new Request(`${BASE}${query}`));

beforeEach(() => {
  reportError.mockClear();
  as("owner");
});

describe("GET /api/reports/items with a weighted dish (P2-0b)", () => {
  const STEAK = {
    ...ITEMS_OWNER.rows[0]!,
    menuItemId: "11000000-0000-4000-8000-000000000008",
    name: "Bistecca a peso (demo)",
    plates: 2,
    weightG: 2450,
    avgWeightG: 1225,
  };
  // The owner's rows carry the fixed-cost keys, the admin's do not.
  const adminSteak = (() => {
    const {
      fixedCostPerPlateEur: _a,
      grossMarginPerPlateEur: _b,
      contributionEur: _c,
      fixedCostReason: _d,
      ...rest
    } = STEAK;
    void [_a, _b, _c, _d];
    return rest;
  })();
  const withRows = (base: typeof ITEMS_OWNER | typeof ITEMS_ADMIN) => ({
    ...base,
    rows: [...base.rows, base.role === "owner" ? STEAK : adminSteak],
  });

  it.each([
    ["owner", ITEMS_OWNER],
    ["admin", ITEMS_ADMIN],
  ])("%s: rows carry weightG and avgWeightG, null on a portion dish", async (role, base) => {
    as(role, ok(withRows(base)));
    const json = await (await get()).json();
    const row = json.rows.find((r: { name: string }) => r.name === STEAK.name);
    expect(row).toMatchObject({ plates: 2, weightG: 2450, avgWeightG: 1225 });
    expect(json.rows[0]).toMatchObject({ weightG: null, avgWeightG: null });
  });

  it("the totals carry no weight and no unit-price key appears on any row", async () => {
    as("owner", ok(withRows(ITEMS_OWNER)));
    const json = await (await get()).json();
    expect(json.totals).not.toHaveProperty("weightG");
    const keys = json.rows.flatMap((r: object) => Object.keys(r));
    expect(keys.filter((k: string) => /unit|price|prezz/i.test(k))).toEqual([]);
  });

  it("a row without the weight keys is a 500 (strict output)", async () => {
    const { weightG: _w, avgWeightG: _a, ...old } = STEAK;
    void [_w, _a];
    as("owner", ok({ ...ITEMS_OWNER, rows: [old] }));
    expect((await get()).status).toBe(500);
  });
});

describe("GET /api/reports/items", () => {
  it.each([
    ["owner", ITEMS_OWNER],
    ["admin", ITEMS_ADMIN],
  ])(
    "%s: the report RPC with the parsed parameters, and the business date",
    async (role, expected) => {
      as(role);
      const response = await get("?period=month&date=2026-11-04");
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({ ...expected, businessDate: BUSINESS_DATE });
      expect(dataRpcCalls(client)).toHaveLength(2);
      expect(client.rpc).toHaveBeenCalledWith("kpi_items", {
        p_period: "month",
        p_date: "2026-11-04",
        p_from: null,
        p_to: null,
      });
    },
  );

  it.each(["chef", "waiter"])("%s: 403 before any RPC", async (role) => {
    as(role);
    expect((await get()).status).toBe(403);
    expect(dataRpcCalls(client)).toHaveLength(0);
  });

  it("the owner's reply carries the fixed-cost keys, the admin's does not", async () => {
    const owner = await (await get()).json();
    expect(owner.rows[0]).toHaveProperty("contributionEur");
    as("admin");
    const admin = await (await get()).json();
    expect(JSON.stringify(admin)).not.toMatch(/fixedCost|grossMargin|contribution/);
  });

  it("an admin reply carrying fixedCostPerPlateEur is a 500 report_unavailable, with the key absent from the body", async () => {
    const leaked = { ...ITEMS_ADMIN, rows: [{ ...ITEMS_ADMIN.rows[0]!, fixedCostPerPlateEur: 5 }] };
    as("admin", ok(leaked));
    const response = await get();
    expect(response.status).toBe(500);
    const text = await response.text();
    expect(JSON.parse(text).error.code).toBe("report_unavailable");
    expect(text).not.toContain("fixedCostPerPlateEur");
  });

  it("a reply whose role is not the caller's is a 500 as well", async () => {
    as("admin", ok(ITEMS_OWNER));
    const response = await get();
    expect(response.status).toBe(500);
    expect(JSON.stringify(await response.json())).not.toContain("contribution");
  });

  it("an injected unit_cost is a 500", async () => {
    const leaked = { ...ITEMS_OWNER, rows: [{ ...ITEMS_OWNER.rows[0]!, unit_cost: 4.2 }] };
    as("owner", ok(leaked));
    const response = await get();
    expect(response.status).toBe(500);
    expect(await response.text()).not.toContain("unit_cost");
  });

  it.each(["?period=custom&from=2026-11-01", "?period=year", "?x=1"])(
    "%s is a 400 without any RPC",
    async (query) => {
      expect((await get(query)).status).toBe(400);
      expect(dataRpcCalls(client)).toHaveLength(0);
    },
  );

  it("P0001 range_too_long is a 422", async () => {
    as("owner", failure("P0001", "range_too_long"));
    expect((await get("?period=custom&from=2025-01-01&to=2026-11-01")).status).toBe(422);
  });

  it("no session: 401", async () => {
    as("none");
    expect((await get()).status).toBe(401);
  });
});

const code = async (response: Response) =>
  ((await response.json()) as { error: { code: string } }).error.code;

// The venue's business date rides along on every reply (lead, report picker max): SQL decides it through business_date_of at the request instant,
// so between 00:00 and the 02:00 cut-off (Rome) it is the previous day. The instants are 2025 dates (the date-bomb guard's 400-day window).
describe("GET /api/reports/items: the venue's business date", () => {
  afterEach(() => vi.useRealTimers());

  it.each([
    ["00:30 Rome, before the cut-off", "2025-01-15T23:30:00.000Z", "2025-01-15"],
    ["12:00 Rome", "2025-01-16T11:00:00.000Z", "2025-01-16"],
  ])(
    "%s: business_date_of gets the request instant and the reply carries its date",
    async (_label, instant, businessDate) => {
      vi.useFakeTimers({ toFake: ["Date"] });
      vi.setSystemTime(new Date(instant));
      as("owner", undefined, ok(businessDate));
      const response = await get("?period=day");
      expect(response.status).toBe(200);
      expect(client.rpc).toHaveBeenCalledWith("business_date_of", { p_at: instant });
      expect(((await response.json()) as { businessDate: string }).businessDate).toBe(businessDate);
    },
  );

  it("a business date that is not an ISO date is a 500 report_unavailable, logged without the value", async () => {
    as("owner", undefined, ok("15/01/2025"));
    const response = await get("?period=day");
    expect(response.status).toBe(500);
    expect(await code(response)).toBe("report_unavailable");
    expect(reportError).toHaveBeenCalledTimes(1);
    expect(String(reportError.mock.calls[0]![0])).not.toContain("15/01/2025");
  });

  it("a failed business_date_of is a 500 report_unavailable logged by code", async () => {
    as("owner", undefined, failure("XX000", "boom"));
    const response = await get("?period=day");
    expect(response.status).toBe(500);
    expect(await code(response)).toBe("report_unavailable");
    expect(String(reportError.mock.calls[0]![0])).toContain("business_date_of failed: XX000");
  });
});
