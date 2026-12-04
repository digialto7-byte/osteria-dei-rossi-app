import { withApi } from "@/lib/api/with-api";
import { SANDBOX_CSP } from "@/lib/security-headers";
import { getInvoiceOriginal } from "@/server/invoices/invoices";
import { idParams } from "@/server/master/schemas";

/**
 * The stored e-invoice file (XML, p7m) as a download. It is served only from here, never from the Storage origin, and always as an
 * opaque attachment: a stored XML file is the supplier's content and must never be rendered or sniffed as a page.
 * Cache-Control: no-store is not set here: withApi sets it on every response that has none, the single source.
 */
export const GET = withApi(
  { roles: ["owner", "admin"], feature: "invoices", params: idParams },
  async ({ supabase, params }) => {
    const { blob, filename } = await getInvoiceOriginal(supabase, params.id);
    return new Response(blob.stream(), {
      headers: {
        "content-type": "application/octet-stream",
        "content-disposition": `attachment; filename="${filename}"`,
        "x-content-type-options": "nosniff",
        "content-security-policy": SANDBOX_CSP,
      },
    });
  },
);
