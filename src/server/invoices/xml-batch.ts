import type { SupabaseClient } from "@supabase/supabase-js";
import { ApiError } from "@/lib/api/errors";
import type { TenantSession } from "@/lib/api/with-api";
import { reportError } from "@/lib/observability/report";
import { sniffFatturaKind } from "@/server/fatturapa/sniff";
import { ZipError, readZip, type ZipEntryReason } from "@/server/fatturapa/zip";
import type { UploadedFile } from "@/server/invoices/invoices";
import { storeXmlUpload, type XmlUploadedInvoice } from "@/server/invoices/xml-upload";

/** At most this many e-invoice files are imported per request (lead, 2026-11-29); the rest are refused per file. */
export const BATCH_MAX_INVOICES = 30;

export type BatchFileStatus = "imported" | "duplicate" | "refused";

export interface BatchFileResult {
  /** The file as the user picked it. */
  name: string;
  /** The entry inside a zip, else null. */
  entry: string | null;
  status: BatchFileStatus;
  invoices: XmlUploadedInvoice[];
  /** The first invoice this file duplicates, when status is "duplicate". */
  duplicateOf: string | null;
  error: { code: string; message: string } | null;
}

export interface BatchResult {
  files: BatchFileResult[];
  totals: { imported: number; duplicate: number; refused: number };
}

const ZIP_ENTRY_MESSAGES: Record<ZipEntryReason, string> = {
  entry_too_big: "Il file nell'archivio è troppo grande.",
  ratio: "Il file nell'archivio è compresso in modo anomalo e non viene aperto.",
  size_mismatch: "Il file nell'archivio è danneggiato.",
  bad_crc: "Il file nell'archivio è danneggiato.",
  encrypted: "Il file nell'archivio è protetto da password.",
  unsupported_method: "Il file nell'archivio usa una compressione non supportata.",
  corrupt: "Il file nell'archivio è danneggiato.",
  unsafe_name: "Il nome del file nell'archivio non è valido.",
  nested_zip: "Un archivio dentro un archivio non viene aperto.",
};

const ZIP_MESSAGES: Record<ZipError["reason"], string> = {
  not_zip: "L'archivio ZIP non è leggibile.",
  zip64: "Questo tipo di archivio ZIP non è supportato.",
  multi_disk: "Questo tipo di archivio ZIP non è supportato.",
  too_many_entries: "L'archivio contiene troppi file (massimo 100).",
  total_too_big: "L'archivio, una volta aperto, è troppo grande.",
};

const NOT_EINVOICE =
  "Qui si importano solo fatture elettroniche (.xml, .p7m o un .zip che le contiene).";

const isZip = (file: UploadedFile): boolean =>
  /\.zip$/i.test(file.filename) ||
  (file.bytes.length > 3 && file.bytes[0] === 0x50 && file.bytes[1] === 0x4b);

function refusal(
  name: string,
  entry: string | null,
  code: string,
  message: string,
): BatchFileResult {
  return {
    name,
    entry,
    status: "refused",
    invoices: [],
    duplicateOf: null,
    error: { code, message },
  };
}

interface Unit {
  name: string;
  entry: string | null;
  file: UploadedFile;
}

/** Turns the picked files into units to import, or into refusals that are final already. */
function expand(files: UploadedFile[]): { slots: (Unit | BatchFileResult)[] } {
  const slots: (Unit | BatchFileResult)[] = [];
  for (const file of files) {
    if (isZip(file)) {
      let entries;
      try {
        entries = readZip(file.bytes).entries;
      } catch (error) {
        if (!(error instanceof ZipError)) throw error;
        slots.push(refusal(file.filename, null, "zip_unreadable", ZIP_MESSAGES[error.reason]));
        continue;
      }
      for (const entry of entries) {
        if (entry.refused || !entry.bytes) {
          slots.push(
            refusal(
              file.filename,
              entry.name,
              "zip_entry_refused",
              ZIP_ENTRY_MESSAGES[entry.refused!],
            ),
          );
        } else if (sniffFatturaKind(entry.bytes)) {
          slots.push({
            name: file.filename,
            entry: entry.name,
            file: { bytes: entry.bytes, declaredMime: "", filename: entry.name },
          });
        } else {
          slots.push(
            refusal(
              file.filename,
              entry.name,
              "unsupported_file_type",
              "Non è una fattura elettronica: ignorato.",
            ),
          );
        }
      }
    } else if (sniffFatturaKind(file.bytes)) {
      slots.push({ name: file.filename, entry: null, file });
    } else {
      slots.push(refusal(file.filename, null, "unsupported_file_type", NOT_EINVOICE));
    }
  }
  return { slots };
}

/**
 * Imports e-invoice files (.xml, .p7m, or a .zip of them), one after the other, through the same single-file import as
 * POST /api/invoices, so every rule (buyer check, duplicates, hourly limit, review, approval) is the same. One file's
 * failure never stops the others. Limits: 30 e-invoice files per request; once the hourly limit is hit the rest are
 * reported "riprova più tardi" and nothing more is tried.
 */
export async function importEInvoiceBatch(
  supabase: SupabaseClient,
  session: Pick<TenantSession, "tenantId">,
  files: UploadedFile[],
  now: Date,
  zone: string,
): Promise<BatchResult> {
  const results: BatchFileResult[] = [];
  let processed = 0;
  let limited = false;
  for (const slot of expand(files).slots) {
    if (!("file" in slot)) {
      results.push(slot);
      continue;
    }
    if (processed >= BATCH_MAX_INVOICES) {
      results.push(
        refusal(
          slot.name,
          slot.entry,
          "batch_limit",
          "Troppe fatture: massimo 30 per volta. Caricale in un secondo momento.",
        ),
      );
      continue;
    }
    if (limited) {
      results.push(
        refusal(
          slot.name,
          slot.entry,
          "rate_limited",
          "Limite di caricamenti orario raggiunto: riprova più tardi.",
        ),
      );
      continue;
    }
    processed += 1;
    try {
      const done = await storeXmlUpload(supabase, session, slot.file, now, zone);
      const dup = done.invoices.every((invoice) => invoice.duplicateOf !== null);
      results.push({
        name: slot.name,
        entry: slot.entry,
        status: dup ? "duplicate" : "imported",
        invoices: done.invoices,
        duplicateOf: dup ? (done.invoices[0]?.duplicateOf ?? null) : null,
        error: null,
      });
    } catch (error) {
      if (error instanceof ApiError && error.code === "already_uploaded") {
        const id = (error.details as { invoiceId?: string } | undefined)?.invoiceId ?? null;
        results.push({
          name: slot.name,
          entry: slot.entry,
          status: "duplicate",
          invoices: [],
          duplicateOf: id,
          error: { code: error.code, message: error.message },
        });
      } else if (error instanceof ApiError && error.code === "rate_limited") {
        limited = true;
        results.push(
          refusal(
            slot.name,
            slot.entry,
            "rate_limited",
            "Limite di caricamenti orario raggiunto: riprova più tardi.",
          ),
        );
      } else if (error instanceof ApiError) {
        results.push(refusal(slot.name, slot.entry, error.code, error.message));
      } else {
        // A bug or an outage: reported by error name only (a message could quote the file), shown as a generic refusal.
        reportError(
          new Error(
            `E-invoice batch import failed (${error instanceof Error ? error.name : typeof error})`,
          ),
        );
        results.push(
          refusal(slot.name, slot.entry, "internal", "Errore imprevisto: riprova tra poco."),
        );
      }
    }
  }
  const totals = { imported: 0, duplicate: 0, refused: 0 };
  for (const result of results) totals[result.status] += 1;
  return { files: results, totals };
}

/** At most this many parts in one request; the extras beyond the invoice cap are refused per file, not dropped. */
const MAX_PARTS = 100;

const badBatch = (message: string) => new ApiError(400, "invalid_request", message);

/** Reads the multipart body: one or more parts named `file`, each holding a file. */
export async function readUploadedFiles(request: Request): Promise<UploadedFile[]> {
  let form: FormData;
  try {
    form = await request.formData();
  } catch {
    throw badBatch("La richiesta non è un modulo valido.");
  }
  const entries = [...form.entries()];
  if (entries.some(([name]) => name !== "file")) throw badBatch("Invia solo campi file.");
  if (entries.length === 0) throw badBatch("Manca il file da caricare.");
  if (entries.length > MAX_PARTS)
    throw badBatch(`Troppi file in una richiesta (massimo ${MAX_PARTS}).`);
  const files: UploadedFile[] = [];
  for (const [, part] of entries) {
    if (!(part instanceof File)) throw badBatch("Manca il file da caricare.");
    files.push({
      bytes: new Uint8Array(await part.arrayBuffer()),
      declaredMime: part.type,
      filename: part.name,
    });
  }
  return files;
}
