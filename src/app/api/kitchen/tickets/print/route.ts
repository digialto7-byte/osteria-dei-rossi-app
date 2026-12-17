import { withApi } from "@/lib/api/with-api";
import { getComandaTickets, parseLinesQuery } from "@/server/printing/comanda";

// The printed comanda (comanda printing PR 2, ADR-052): the kitchen's tickets holding the given lines. Owner, admin and chef read any; a waiter
// only the ones they sent or called (the database decides, 42501 → 403). The kitchen module: the ticket is the kitchen's. Never cached, and not
// on the service worker's offline allowlist.
export const GET = withApi(
  { roles: ["owner", "admin", "chef", "waiter"], feature: "kitchen" },
  async ({ request, supabase }) => {
    const lines = parseLinesQuery(new URL(request.url));
    return Response.json(await getComandaTickets(supabase, lines), {
      headers: { "cache-control": "no-store" },
    });
  },
);
