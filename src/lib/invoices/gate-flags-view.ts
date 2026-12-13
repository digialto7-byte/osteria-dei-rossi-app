import type { InvoiceStatus } from "@/server/invoices/invoices";

/** Once the owner has decided (approved or rejected), "lettura incerta" no longer asks anything of them. */
const CLOSED_STATUSES: readonly InvoiceStatus[] = ["approved", "rejected"];

/**
 * The extraction flags a screen shows. The stored flags stay as history; only the low-confidence
 * note is dropped once the invoice is closed. Every other flag (totals, buyer, credit note) stays.
 */
export function visibleGateFlags(status: InvoiceStatus, flags: readonly string[]): string[] {
  if (!CLOSED_STATUSES.includes(status)) return [...flags];
  return flags.filter((flag) => flag !== "low_confidence");
}
