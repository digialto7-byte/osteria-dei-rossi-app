import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  type FakeSupabase,
  dataRpcCalls,
} from "../../helpers/fake-supabase";

let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const route = await import("@/app/api/reservations/board/route");

const T1 = "b1000000-0000-4000-8000-000000000001";
const BOARD = {
  tables: [{ id: T1, name: "Tavolo 1 (demo)", position: 1 }],
  groups: [{ id: "b2000000-0000-4000-8000-000000000001", name: "Sala", tableIds: [T1] }],
};
const get = () => route.GET(new Request("http://localhost:3000/api/reservations/board"));
function as(role: string, reply: unknown = BOARD) {
  client = fakeSupabase({
    claims: role === "none" ? null : claimsFor(role),
    rpc: { reservation_board: [{ data: reply, error: null }] },
  });
}

beforeEach(() => as("owner"));

// Founder 2026-12-02: the waiter gets the board too, so the table list is readable by owner, admin and waiter, never by the chef.
describe("GET /api/reservations/board", () => {
  it.each(["owner", "admin", "waiter"])(
    "%s reads the room's tables and groups in one RPC",
    async (role) => {
      as(role);
      const response = await get();
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual(BOARD);
      expect(dataRpcCalls(client)).toHaveLength(1);
      expect(client.rpc).toHaveBeenCalledWith("reservation_board");
    },
  );

  it("the chef gets 403 and no session 401, before any RPC", async () => {
    as("chef");
    expect((await get()).status).toBe(403);
    as("none");
    expect((await get()).status).toBe(401);
    expect(dataRpcCalls(client)).toHaveLength(0);
  });

  it("a reply with seats or any other key is a 500 (strict shape: the waiter never sees more)", async () => {
    as("waiter", { ...BOARD, tables: [{ ...BOARD.tables[0], seats: 4 }] });
    expect((await get()).status).toBe(500);
  });
});
