import { withApi } from "@/lib/api/with-api";
import {
  getInvoiceFixedCost,
  invoiceFixedCostBody,
  setInvoiceFixedCost,
} from "@/server/costing/invoice-fixed-costs";
import { idParams } from "@/server/master/schemas";

// The fixed-cost category of an invoice: owner and admin (founder 2026-12-02). Kept apart from the
// invoice reads, so no other invoice response carries a fixed-cost field.
export const GET = withApi(
  { roles: ["owner", "admin"], feature: "invoices", params: idParams },
  async ({ supabase, params }) => Response.json(await getInvoiceFixedCost(supabase, params.id)),
);

export const PUT = withApi(
  { roles: ["owner", "admin"], feature: "invoices", params: idParams, body: invoiceFixedCostBody },
  async ({ supabase, params, body }) =>
    Response.json(await setInvoiceFixedCost(supabase, params.id, body.category)),
);
