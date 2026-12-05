import type { SupabaseClient } from "@supabase/supabase-js";
import { venueDate } from "@/lib/time/venue-date";
import { unwrapCost } from "./errors";

/** The typed figures of fixed_cost_period, shown as their own rows («inserito a mano»). */
export const TYPED_FIXED_COSTS = ["rent", "utilities", "labour"] as const;
export type TypedFixedCost = (typeof TYPED_FIXED_COSTS)[number];

/**
 * One cost centre that counts as fixed: its live non-stock lines of the month's approved invoices, net of credits, plus their pro
 * rata share of the invoice-level charges (net_total − Σ lines, e.g. the 4% rivalsa INPS; founder 2026-12-05).
 */
export interface FixedCostCentreMonth {
  costCentreId: string;
  name: string;
  netEur: number;
}

/** A month of fixed costs (founder 2026-12-03): per cost centre «da fatture» plus the typed figures. */
export interface FixedCostMonth {
  month: string;
  fromInvoicesEur: number;
  typedEur: number;
  totalEur: number;
  centres: FixedCostCentreMonth[];
  typed: { kind: TypedFixedCost; eur: number }[];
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

/** The last twelve months, newest first: per cost centre from invoices, the typed figures and the total. */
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
