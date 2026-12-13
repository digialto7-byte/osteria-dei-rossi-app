import { withApi } from "@/lib/api/with-api";
import { assertNoQuery } from "@/server/costing/at-date";
import { getPrintSettings } from "@/server/printing/settings";

// The venue's print settings, for every role (the label pages and, in PR 2, the waiter's order page). The owner and admin change them
// through PATCH /api/settings/venue. Never cached, and not on the offline-cache allowlist.
export const GET = withApi(
  { roles: ["owner", "admin", "chef", "waiter"] },
  async ({ request, supabase }) => {
    assertNoQuery(new URL(request.url));
    return Response.json(await getPrintSettings(supabase), {
      headers: { "cache-control": "no-store" },
    });
  },
);
