import { withApi } from "@/lib/api/with-api";
import { getDecantLabel } from "@/server/printing/decant-label";
import { idParams } from "@/server/stock/schemas";

// The decant label of a received lot: owner, admin and chef (the stock readers); the waiter gets 403 before any RPC. Never cached.
export const GET = withApi(
  { roles: ["owner", "admin", "chef"], feature: "stock", params: idParams },
  async ({ supabase, params }) =>
    Response.json(await getDecantLabel(supabase, params.id), {
      headers: { "cache-control": "no-store" },
    }),
);
