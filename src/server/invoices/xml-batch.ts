import type { SupabaseClient } from "@supabase/supabase-js";
import { ApiError } from "@/lib/api/errors";
import type { TenantSession } from "@/lib/api/with-api";
import { reportError } from "@/lib/observability/report";
import { sniffFatturaKind } from "@/server/fatturapa/sniff";
import {
  ZIP_MAX_TOTAL_BYTES,
  ZipError,
  readZip,
  type ZipEntryReason,
} from "@/server/fatturapa/zip";
import type { UploadedFile } from "@/server/invoices/invoices";
import { storeXmlUpload, type XmlUploadedInvoice } from "@/server/invoices/xml-upload";

/** At most this many e-invoice files are imported per request (lead, 2026-11-29); the rest are refused per file. */
export const BATCH_MAX_INVOICES = 30;

export type BatchFileStatus = "imported" | "duplicate" | "refused" | "ignored";

export interface BatchFileResult {
  /** The file as the user picked it. */
  name: string;
  /** The entry inside a zip, else null. */
  entry: string | null;
  status: BatchFileStatus;
  invoices: XmlUploadedInvoice[];
  /** The first invoice this file duplicates, when status is "duplicate". */
  duplicateOf: string | null;
  error: { code: string; message: string; details?: unknown } | null;
}

export interface BatchResult {
  files: BatchFileResult[];
  totals: { imported: number; duplicate: number; refused: number; ignored: number };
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
  overlap: "L'archivio ZIP non è valido.",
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

/** Names inside a zip that are never invoices: the portal's metadata files and the junk Mac archivers add. */
const IGNORED_ENTRY = /(^|[\\/])(__MACOSX[\\/]|\._|\.DS_Store$)|_metadato\.xml$/i;

const ignored = (name: string, entry: string): BatchFileResult => ({
  name,
  entry,
  status: "ignored",
  invoices: [],
  duplicateOf: null,
  error: null,
});

/**
 * Imports e-invoice files (.xml, .p7m, or a .zip of them), one after the other, through the same single-file import as
 * POST /api/invoices, so every rule (buyer check, duplicates, hourly limit, review, approval) is the same. One file's
 * failure never stops the others. Limits: 30 e-invoice files per request, and one budget of opened bytes for the whole
 * request; archives are opened one at a time, only while slots remain, so nothing beyond the cap is ever inflated.
 * Once the hourly limit is hit the rest are reported "riprova più tardi" and nothing more is tried.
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
  let budget = ZIP_MAX_TOTAL_BYTES;
  const tooMany = (name: string, entry: string | null) =>
    refusal(
      name,
      entry,
      "batch_limit",
      "Troppe fatture: massimo 30 per volta. Caricale in un secondo momento.",
    );
  const later = (name: string, entry: string | null) =>
    refusal(
      name,
      entry,
      "rate_limited",
      "Limite di caricamenti orario raggiunto: riprova più tardi.",
    );

  async function importUnit(unit: Unit): Promise<void> {
    if (processed >= BATCH_MAX_INVOICES) return void results.push(tooMany(unit.name, unit.entry));
    if (limited) return void results.push(later(unit.name, unit.entry));
    processed += 1;
    try {
      const done = await storeXmlUpload(supabase, session, unit.file, now, zone);
      const dup = done.invoices.every((invoice) => invoice.duplicateOf !== null);
      results.push({
        name: unit.name,
        entry: unit.entry,
        status: dup ? "duplicate" : "imported",
        invoices: done.invoices,
        duplicateOf: dup ? (done.invoices[0]?.duplicateOf ?? null) : null,
        error: null,
      });
    } catch (error) {
      if (error instanceof ApiError && error.code === "already_uploaded") {
        const id = (error.details as { invoiceId?: string } | undefined)?.invoiceId ?? null;
        results.push({
          name: unit.name,
          entry: unit.entry,
          status: "duplicate",
          invoices: [],
          duplicateOf: id,
          error: { code: error.code, message: error.message },
        });
      } else if (error instanceof ApiError && error.code === "rate_limited") {
        limited = true;
        results.push(later(unit.name, unit.entry));
      } else if (error instanceof ApiError) {
        // The details (field and line pointers, codes only) are as safe here as in the single upload's answer.
        const failed = refusal(unit.name, unit.entry, error.code, error.message);
        if (error.details) failed.error = { ...failed.error!, details: error.details };
        results.push(failed);
      } else {
        // A bug or an outage: reported by error name only (a message could quote the file), shown as a generic refusal.
        reportError(
          new Error(
            `E-invoice batch import failed (${error instanceof Error ? error.name : typeof error})`,
          ),
        );
        results.push(
          refusal(unit.name, unit.entry, "internal", "Errore imprevisto: riprova tra poco."),
        );
      }
    }
  }

  for (const file of files) {
    if (!isZip(file)) {
      if (sniffFatturaKind(file.bytes))
        await importUnit({ name: file.filename, entry: null, file });
      else results.push(refusal(file.filename, null, "unsupported_file_type", NOT_EINVOICE));
      continue;
    }
    // Slots are gone: the archive is not even opened.
    if (processed >= BATCH_MAX_INVOICES) {
      results.push(tooMany(file.filename, null));
      continue;
    }
    let read;
    try {
      read = readZip(file.bytes, budget);
    } catch (error) {
      if (!(error instanceof ZipError)) throw error;
      results.push(refusal(file.filename, null, "zip_unreadable", ZIP_MESSAGES[error.reason]));
      continue;
    }
    budget -= read.totalBytes;
    for (const entry of read.entries) {
      if (IGNORED_ENTRY.test(entry.name)) {
        results.push(ignored(file.filename, entry.name));
      } else if (entry.refused || !entry.bytes) {
        results.push(
          refusal(
            file.filename,
            entry.name,
            "zip_entry_refused",
            ZIP_ENTRY_MESSAGES[entry.refused!],
          ),
        );
      } else if (sniffFatturaKind(entry.bytes)) {
        await importUnit({
          name: file.filename,
          entry: entry.name,
          file: { bytes: entry.bytes, declaredMime: "", filename: entry.name },
        });
      } else {
        results.push(ignored(file.filename, entry.name));
      }
    }
  }
  const totals = { imported: 0, duplicate: 0, refused: 0, ignored: 0 };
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
