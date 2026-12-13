import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import type { IngredientGroup } from "@/lib/ingredients/groups";
import { venueDate } from "@/lib/time/venue-date";
import { parseQuery } from "@/server/counts/schemas";
import { unwrapCost } from "./errors";
import type { FixedCostMonth } from "./fixed-cost-months";

/** A purchase group: one of the eight `ingredient.stock_group` keys, or «Da assegnare» (no ingredient, or no group). */
export type SpendGroupKey = IngredientGroup | "unassigned";

/**
 * «Spesa del mese» (public.monthly_spend): purchases (approved invoices' live stock lines, net of credits, VAT out, with their share of the
 * invoice-level charges) by group, plus the fixed costs exactly as the Costi fissi card shows them. Stock lines carry no cost centre, so
 * purchases have no per-centre split.
 */
export interface MonthlySpend {
  /** First day of the month shown. */
  month: string;
  /** First day of the venue's current month (the picker stops there). */
  currentMonth: string;
  totalEur: number;
  /** Non-stock lines in centres not counted as fixed: outside the total, shown apart. */
  notCountedEur: number;
  /** Every group, always nine, in screen order; «unassigned» last. */
  purchases: { eur: number; groups: { key: SpendGroupKey; eur: number }[] };
  fixed: FixedCostMonth;
}

const monthlySpendQuery = z.strictObject({
  month: z
    .string()
    .regex(/^[1-9]\d{3}-(0[1-9]|1[0-2])$/)
    .optional(),
});

/** `?month=YYYY-MM` (optional: the venue's current month). */
export function parseMonthlySpendQuery(url: URL): { month: string | null } {
  return { month: parseQuery(monthlySpendQuery, url).month ?? null };
}

/** One month of spending; `month` null = the venue's current month. */
export async function getMonthlySpend(
  supabase: SupabaseClient,
  zone: string,
  month: string | null,
  now: Date = new Date(),
): Promise<MonthlySpend> {
  const currentMonth = `${venueDate(now, zone).slice(0, 7)}-01`;
  const doc = unwrapCost<Omit<MonthlySpend, "currentMonth">>(
    await supabase.rpc("monthly_spend", { p_month: month === null ? currentMonth : `${month}-01` }),
  );
  return { ...doc, currentMonth };
}
