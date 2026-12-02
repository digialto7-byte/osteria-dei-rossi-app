import { t, type MessageKey } from "@/lib/i18n";
import { formatEuro } from "@/lib/money/format";
import type { FixedCostMonth, InvoiceFixedCost } from "@/server/costing/invoice-fixed-costs";
import { FIXED_COST_CATEGORIES, type FixedCostCategory } from "./fixed-cost-categories";
import { monthLabel } from "./cost-view";

/** The value of the «Nessuno» option of the picker. */
export const NO_CATEGORY = "";

export const categoryLabel = (category: FixedCostCategory) =>
  t(`fixedCost.category.${category}` as MessageKey);

/**
 * «Nessuno» then the six categories, for the invoice picker. An invoice that can no longer be linked
 * (`unlinkOnly`) offers «Nessuno» and its current category only.
 */
export function categoryOptions(current?: FixedCostCategory): { value: string; label: string }[] {
  if (current !== undefined) {
    return [
      { value: NO_CATEGORY, label: t("fixedCost.invoice.none") },
      { value: current, label: categoryLabel(current) },
    ];
  }
  return [
    { value: NO_CATEGORY, label: t("fixedCost.invoice.none") },
    ...FIXED_COST_CATEGORIES.map((category) => ({
      value: category,
      label: categoryLabel(category),
    })),
  ];
}

/** The picker's value back to the API body. */
export const toCategory = (value: string): FixedCostCategory | null =>
  (FIXED_COST_CATEGORIES as readonly string[]).includes(value)
    ? (value as FixedCostCategory)
    : null;

export type InvoiceFixedCostView =
  | { kind: "hidden" }
  | { kind: "blocked"; message: string }
  | {
      kind: "picker";
      value: string;
      month: string | null;
      net: string | null;
      /** Set when the invoice is linked but can no longer be: only unlinking is offered. */
      unlinkOnly?: FixedCostCategory;
    };

/**
 * The «Costo fisso» card of an invoice: nothing before approval, a note for an invoice that cannot be
 * linked (unless it is already linked, so it can still be unlinked), else the picker.
 */
export function invoiceFixedCostView(state: InvoiceFixedCost): InvoiceFixedCostView {
  if (state.blockedBy === "invoice_not_approved") return { kind: "hidden" };
  if (state.blockedBy !== null && state.category === null) {
    return {
      kind: "blocked",
      message: t(`fixedCost.invoice.blocked.${state.blockedBy}` as MessageKey),
    };
  }
  return {
    kind: "picker",
    value: state.category ?? NO_CATEGORY,
    month: state.month === null ? null : monthLabel(state.month),
    net: state.netEur === null ? null : formatEuro(state.netEur),
    ...(state.blockedBy !== null && state.category !== null ? { unlinkOnly: state.category } : {}),
  };
}

export interface FixedCostSplitRow {
  category: FixedCostCategory;
  label: string;
  fromInvoices: string;
  typed: string;
  total: string;
}

export interface FixedCostSplitView {
  month: string;
  rows: FixedCostSplitRow[];
  fromInvoices: string;
  typed: string;
  total: string;
}

/** A month split «da fatture» and «inserito a mano», categories with nothing left out; null when the month is empty. */
export function fixedCostSplitView(month: FixedCostMonth | undefined): FixedCostSplitView | null {
  if (!month || month.totalEur === 0) return null;
  return {
    month: monthLabel(month.month),
    rows: month.categories
      .filter((row) => row.totalEur !== 0)
      .map((row) => ({
        category: row.category,
        label: categoryLabel(row.category),
        fromInvoices: formatEuro(row.fromInvoicesEur),
        typed: formatEuro(row.typedEur),
        total: formatEuro(row.totalEur),
      })),
    fromInvoices: formatEuro(month.fromInvoicesEur),
    typed: formatEuro(month.typedEur),
    total: formatEuro(month.totalEur),
  };
}
