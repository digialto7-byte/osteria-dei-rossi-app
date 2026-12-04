import { withApi } from "@/lib/api/with-api";
import { listAlerts, parseListAlertsQuery } from "@/server/alerts/list";

// Owner and chef (founder, 2026-10-23), and the admin like the owner (Home «Notifiche», founder 2026-12-03): the waiter gets
// 403 before any query. The chef's rows are narrowed by RLS and again in listAlerts.
export const GET = withApi(
  { roles: ["owner", "admin", "chef"], feature: "alerts" },
  async ({ request, supabase, session, tenantSettings }) =>
    Response.json(
      await listAlerts(
        supabase,
        session.role,
        parseListAlertsQuery(new URL(request.url)),
        (await tenantSettings()).timeZone,
      ),
    ),
);
