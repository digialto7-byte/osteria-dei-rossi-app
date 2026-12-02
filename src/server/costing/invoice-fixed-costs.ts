import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { FIXED_COST_CATEGORIES, type FixedCostCategory } from "@/lib/costing/fixed-cost-categories";
import { venueDate } from "@/lib/time/venue-date";
import { unwrapCost } from "./errors";

/** PUT /api/invoices/[id]/fixed-cost: a category, or null to unlink. */
export const invoiceFixedCostBody = z.strictObject({
  category: z.enum(FIXED_COST_CATEGORIES).nullable(),
});

/** Why an invoice cannot be linked (null: it can). */
export type FixedCostBlock =
  "invoice_not_approved" | "invoice_has_stock_lines" | "invoice_net_missing";

export interface InvoiceFixedCost {
  invoiceId: string;
  category: FixedCostCategory | null;
  month: string | null;
  netEur: number | null;
  linkedAt: string | null;
  blockedBy: FixedCostBlock | null;
}

export interface FixedCostCategoryMonth {
  category: FixedCostCategory;
  fromInvoicesEur: number;
  typedEur: number;
  totalEur: number;
}

export interface FixedCostMonth {
  month: string;
  fromInvoicesEur: number;
  typedEur: number;
  totalEur: number;
  categories: FixedCostCategoryMonth[];
}

export async function getInvoiceFixedCost(
  supabase: SupabaseClient,
  invoiceId: string,
): Promise<InvoiceFixedCost> {
  return unwrapCost<InvoiceFixedCost>(
    await supabase.rpc("invoice_fixed_cost", { p_invoice: invoiceId }),
  );
}

export async function setInvoiceFixedCost(
  supabase: SupabaseClient,
  invoiceId: string,
  category: FixedCostCategory | null,
): Promise<InvoiceFixedCost> {
  return unwrapCost<InvoiceFixedCost>(
    await supabase.rpc("set_invoice_fixed_cost", { p_invoice: invoiceId, p_category: category }),
  );
}

const MONTHS_SHOWN = 12;

/** The first days of the last twelve months in the venue's zone, oldest and newest. */
export function lastMonths(
  now: Date,
  zone: string,
  count = MONTHS_SHOWN,
): { from: string; to: string } {
  const [year, month] = venueDate(now, zone).split("-").map(Number) as [number, number];
  const first = new Date(Date.UTC(year, month - count, 1));
  const pad = (value: number) => String(value).padStart(2, "0");
  return {
    from: `${first.getUTCFullYear()}-${pad(first.getUTCMonth() + 1)}-01`,
    to: `${year}-${pad(month)}-01`,
  };
}

/** The last twelve months, newest first: per category from invoices, typed and total. */
export async function listFixedCostMonths(
  supabase: SupabaseClient,
  zone: string,
  now: Date = new Date(),
): Promise<{ months: FixedCostMonth[] }> {
  const { from, to } = lastMonths(now, zone);
  const months = unwrapCost<FixedCostMonth[] | null>(
    await supabase.rpc("fixed_cost_months", { p_from: from, p_to: to }),
  );
  return { months: months ?? [] };
}
