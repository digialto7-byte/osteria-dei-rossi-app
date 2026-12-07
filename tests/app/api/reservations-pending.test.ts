import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  dataRpcCalls,
  fakeSupabase,
  type FakeResult,
  type FakeSupabase,
} from "../../helpers/fake-supabase";
import { ROW_ACCEPTED, ROW_PENDING, RESERVATIONS_DAY } from "../../helpers/reservations-data";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const route = await import("@/app/api/reservations/pending/route");
const URL_ = "http://localhost:3000/api/reservations/pending";
const ok = (data: unknown): FakeResult => ({ data, error: null });

const LATER = {
  ...ROW_PENDING,
  id: "23000000-0000-4000-8000-000000000003",
  businessDate: "2026-11-22",
  startsAt: "2026-11-22T19:00:00+00:00",
  endsAt: "2026-11-22T21:00:00+00:00",
};
const day = (date: string, rows: unknown[]) => ({
  ...RESERVATIONS_DAY,
  businessDate: date,
  services: [{ ...RESERVATIONS_DAY.services[1]!, reservations: rows }],
});
const selected = [
  { id: LATER.id, business_date: "2026-11-22", created_at: "2026-11-18T10:00:00+00:00" },
  { id: ROW_PENDING.id, business_date: "2026-11-20", created_at: "2026-11-19T08:00:00+00:00" },
];

function as(
  role: string,
  reservation: FakeResult[] = [ok(selected)],
  days: FakeResult[] = [
    ok(day("2026-11-22", [LATER])),
    ok(day("2026-11-20", [ROW_PENDING, ROW_ACCEPTED])),
  ],
) {
  client = fakeSupabase({
    claims: role === "none" ? null : claimsFor(role),
    results: { reservation },
    rpc: {
      reservations_day: days,
    },
  });
}
const get = () => route.GET(new Request(URL_));

beforeEach(() => as("owner"));

describe("GET /api/reservations/pending", () => {
  it.each(["owner", "admin"])(
    "%s gets the pending requests of every date, soonest first, with when they arrived",
    async (role) => {
      as(role);
      const response = await get();
      expect(response.status).toBe(200);
      const body = await response.json();
      expect(body.reservations.map((r: { id: string }) => r.id)).toEqual([
        ROW_PENDING.id,
        LATER.id,
      ]);
      expect(body.reservations[0].createdAt).toBe("2026-11-19T08:00:00+00:00");
      expect(body.reservations[0].actions).toContain("accept");
      expect(response.headers.get("cache-control")).toBe("no-store");
    },
  );

  it("reads only pending requests that have not started, through the session's client (RLS, no tenant argument)", async () => {
    await get();
    expect(client.from).toHaveBeenCalledWith("reservation");
    expect(client.query.eq).toHaveBeenCalledWith("status", "pending");
    expect(client.query.gt).toHaveBeenCalledWith("starts_at", expect.any(String));
    expect(client.query.eq).not.toHaveBeenCalledWith("tenant_id", expect.anything());
  });

  it("one day read per date that holds a request, and a booking the day lists that is not pending is left out", async () => {
    await get();
    const calls = dataRpcCalls(client).filter(([name]) => name === "reservations_day");
    expect(calls.map(([, args]) => (args as { p_date: string }).p_date).sort()).toEqual([
      "2026-11-20",
      "2026-11-22",
    ]);
    const body = await (await get()).json();
    expect(JSON.stringify(body)).not.toContain(ROW_ACCEPTED.id);
  });

  it("nothing waiting is an empty list and no day is read", async () => {
    as("owner", [ok([])]);
    const response = await get();
    expect(await response.json()).toEqual({ reservations: [] });
    expect(dataRpcCalls(client).filter(([name]) => name === "reservations_day")).toHaveLength(0);
  });

  it("another tenant's booking is never returned: only ids the RLS select gave are kept", async () => {
    as("owner", [ok([selected[1]])], [ok(day("2026-11-20", [ROW_PENDING]))]);
    const body = await (await get()).json();
    expect(body.reservations.map((r: { id: string }) => r.id)).toEqual([ROW_PENDING.id]);
  });

  it("a pending request the day lists but the select did not give (created between the two reads) is left out", async () => {
    as(
      "owner",
      [ok([selected[1]])],
      [ok(day("2026-11-20", [ROW_PENDING, { ...ROW_PENDING, id: LATER.id }]))],
    );
    const response = await get();
    expect(response.status).toBe(200);
    const body = await response.json();
    expect(body.reservations.map((r: { id: string }) => r.id)).toEqual([ROW_PENDING.id]);
  });

  it.each(["waiter", "chef"])("%s gets 403 before any read", async (role) => {
    as(role);
    expect((await get()).status).toBe(403);
    expect(client.from).not.toHaveBeenCalledWith("reservation");
  });

  it("no session is 401", async () => {
    as("none");
    expect((await get()).status).toBe(401);
  });
});
