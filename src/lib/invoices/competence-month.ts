import type { InvoiceStatus } from "@/server/invoices/invoices";

/** «Mese di competenza» is offered for an invoice in review or approved that has a live non-stock line. */
export function showCompetenceMonth(status: InvoiceStatus, hasNonStockLines: boolean): boolean {
  return hasNonStockLines && (status === "review" || status === "approved");
}

/** The stored first day of a month (YYYY-MM-01) as the value of an `<input type="month">`. */
export function toMonthInput(competenceMonth: string | null): string {
  return competenceMonth ? competenceMonth.slice(0, 7) : "";
}

/** What the API takes from an `<input type="month">` value: YYYY-MM-01, or null when it is empty. */
export function fromMonthInput(value: string): string | null {
  return /^\d{4}-(0[1-9]|1[0-2])$/.test(value) ? `${value}-01` : null;
}
