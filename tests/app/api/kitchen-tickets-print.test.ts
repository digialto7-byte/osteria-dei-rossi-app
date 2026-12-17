import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  type FakeResult,
  type FakeSupabase,
} from "../../helpers/fake-supabase";
import { KITCHEN_TICKETS } from "../../helpers/kitchen-data";

// Comanda printing PR 2: GET /api/kitchen/tickets/print?lines=…, one comanda_tickets call; owner, admin, chef and waiter (the database limits the
// waiter to their own); strict kitchen ticket shape; never cached.
let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const route = await import("@/app/api/kitchen/tickets/print/route");
const L1 = "30000000-0000-4000-8000-000000000001";
const L2 = "30000000-0000-4000-8000-000000000002";
const BASE = "http://localhost:3000/api/kitchen/tickets/print";
const REPLY = { tickets: [KITCHEN_TICKETS.tickets[0]] };
const ok = (data: unknown): FakeResult => ({ data, error: null });

function as(role: string, result: FakeResult = ok(REPLY)) {
  client = fakeSupabase({ claims: claimsFor(role), rpc: { comanda_tickets: [result] } });
}
const get = (query: string) => route.GET(new Request(`${BASE}${query}`));

beforeEach(() => as("waiter"));

describe("GET /api/kitchen/tickets/print", () => {
  it.each(["owner", "admin", "chef", "waiter"])(
    "%s reads the tickets (200, no-store, not offline-cacheable)",
    async (role) => {
      as(role);
      const response = await get(`?lines=${L1},${L2}`);
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual(REPLY);
      expect(response.headers.get("cache-control")).toBe("no-store");
      expect(response.headers.has("x-offline-cache")).toBe(false);
      expect(client.rpc).toHaveBeenCalledWith("comanda_tickets", { p_line_ids: [L1, L2] });
    },
  );

  it("repeated ids are sent once", async () => {
    await get(`?lines=${L1},${L1}`);
    expect(client.rpc).toHaveBeenCalledWith("comanda_tickets", { p_line_ids: [L1] });
  });

  it.each([
    ["no query", ""],
    ["an empty list", "?lines="],
    ["a malformed id", "?lines=nope"],
    ["another parameter", `?lines=${L1}&x=1`],
    [
      "51 ids",
      `?lines=${Array.from({ length: 51 }, (_, i) => `30000000-0000-4000-8000-${String(i).padStart(12, "0")}`).join(",")}`,
    ],
  ])("%s is a 400 that never reaches comanda_tickets", async (_name, query) => {
    const response = await get(query);
    expect(response.status).toBe(400);
    expect(client.rpc).not.toHaveBeenCalledWith("comanda_tickets", expect.anything());
  });

  it("42501 (a waiter asking for someone else's comanda) is a 403 with its own words", async () => {
    as("waiter", { data: null, error: { code: "42501", message: "permission denied: secret" } });
    const response = await get(`?lines=${L1}`);
    expect(response.status).toBe(403);
    const body = await response.json();
    expect(body.error.message).toBe("Puoi ristampare solo le comande che hai inviato tu.");
    expect(JSON.stringify(body)).not.toContain("secret");
  });

  it("22023 from the database is a 400", async () => {
    as("waiter", { data: null, error: { code: "22023", message: "invalid_request" } });
    expect((await get(`?lines=${L1}`)).status).toBe(400);
  });

  it("an injected cost key in a ticket is a 500 and is never passed on", async () => {
    as("waiter", ok({ tickets: [{ ...KITCHEN_TICKETS.tickets[0], unitCost: 3.2 }] }));
    const response = await get(`?lines=${L1}`);
    expect(response.status).toBe(500);
    expect(await response.text()).not.toContain("unitCost");
  });
});
