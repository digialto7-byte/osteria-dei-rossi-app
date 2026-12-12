import { withApi } from "@/lib/api/with-api";
import { setCompetenceMonth } from "@/server/invoices/review-actions";
import { competenceMonthBody } from "@/server/invoices/review-schemas";
import { idParams } from "@/server/master/schemas";

// «Mese di competenza»: owner/admin, in review or after approval; the procedure checks state and writes the audit event.
export const PUT = withApi(
  { roles: ["owner", "admin"], feature: "invoices", params: idParams, body: competenceMonthBody },
  async ({ supabase, params, body }) =>
    Response.json({
      invoice: await setCompetenceMonth(supabase, params.id, body.competenceMonth),
    }),
);
