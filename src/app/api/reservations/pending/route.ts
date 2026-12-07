import { withApi } from "@/lib/api/with-api";
import { parseQuery } from "@/server/counts/schemas";
import { getPendingRequests } from "@/server/reservations/day";
import { noQuery } from "@/server/reservations/schemas";

// The list behind the badge of Prenotazioni: for the people who answer requests (owner and admin, like pending-count); the waiter and the chef get 403 before any read.
export const GET = withApi(
  { roles: ["owner", "admin"], feature: "reservations" },
  async ({ request, supabase }) => {
    parseQuery(noQuery, new URL(request.url));
    return Response.json(await getPendingRequests(supabase));
  },
);
