import { withApi } from "@/lib/api/with-api";
import { MAX_UPLOAD_BYTES, MULTIPART_OVERHEAD_BYTES } from "@/server/invoices/constants";
import { importEInvoiceBatch, readUploadedFiles } from "@/server/invoices/xml-batch";

/**
 * Imports e-invoice files (.xml, .p7m, or .zip of them) as drafts in review, with a result per file. Same roles as the
 * invoice upload. The whole request stays under the platform's body limit, like a single upload.
 */
export const POST = withApi(
  {
    roles: ["owner", "admin"],
    feature: "invoices",
    multipart: { maxBodyBytes: MAX_UPLOAD_BYTES + MULTIPART_OVERHEAD_BYTES },
  },
  async ({ request, supabase, session, tenantSettings }) => {
    const files = await readUploadedFiles(request);
    const result = await importEInvoiceBatch(
      supabase,
      session,
      files,
      new Date(),
      (await tenantSettings()).timeZone,
    );
    return Response.json(result);
  },
);
