// One picker for every invoice file (home-menu cleanup, founder 2026-11-29): this pure helper says which existing endpoint a pick goes to.
// A single PDF, photo, .xml or .p7m goes to POST /api/invoices (one document, as before). A .zip, or several .xml/.p7m/.zip files, go to
// POST /api/invoices/import (the AdE batch, as before). Nothing else is decided here: the server reads the content and the roles.

export type UploadPlan =
  | { kind: "none" }
  | { kind: "invoice"; endpoint: "/api/invoices"; file: File }
  | { kind: "import"; endpoint: "/api/invoices/import"; files: File[] }
  | { kind: "error"; code: "oneDocumentAtATime" | "tooBig" };

const isBatchName = (name: string): boolean => /\.(xml|p7m|zip)$/i.test(name);
const isArchiveName = (name: string): boolean => /\.zip$/i.test(name);

/** `maxBytes` is the request-body limit; it applies to a batch as a whole (a single file's size is checked by the page). */
export function planUpload(files: readonly File[], maxBytes: number): UploadPlan {
  const [first] = files;
  if (!first) return { kind: "none" };
  if (files.length === 1 && !isArchiveName(first.name)) {
    return { kind: "invoice", endpoint: "/api/invoices", file: first };
  }
  if (!files.every((file) => isBatchName(file.name))) {
    return { kind: "error", code: "oneDocumentAtATime" };
  }
  if (files.reduce((sum, file) => sum + file.size, 0) > maxBytes) {
    return { kind: "error", code: "tooBig" };
  }
  return { kind: "import", endpoint: "/api/invoices/import", files: [...files] };
}
