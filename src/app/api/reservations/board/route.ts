import { withApi } from "@/lib/api/with-api";
import { parseQuery } from "@/server/counts/schemas";
import { getReservationBoard } from "@/server/reservations/day";
import { noQuery } from "@/server/reservations/schemas";

// The board view of Prenotazioni is for the roles that open the day: owner, admin and waiter (the chef gets 403 before any RPC).
export const GET = withApi(
  { roles: ["owner", "admin", "waiter"], feature: "reservations" },
  async ({ request, supabase }) => {
    parseQuery(noQuery, new URL(request.url));
    return Response.json(await getReservationBoard(supabase));
  },
);
