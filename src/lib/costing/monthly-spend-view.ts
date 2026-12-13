import { t, type MessageKey } from "@/lib/i18n";
import { formatEuro } from "@/lib/money/format";
import type { MonthlySpend } from "@/server/costing/monthly-spend";
import { monthLabel } from "./cost-view";
import { fixedCostMonthView, type FixedCostMonthRow } from "./fixed-cost-month-view";

export interface MonthlySpendRow {
  key: string;
  label: string;
  amount: string;
}

export interface MonthlySpendView {
  month: string;
  total: string;
  purchasesTotal: string;
  fixedTotal: string;
  /** The non-zero purchase groups, in screen order. */
  purchases: MonthlySpendRow[];
  /** The Costi fissi card's own rows for the month (empty when it has none). */
  fixed: FixedCostMonthRow[];
  /** «Non contati nei costi fissi: …» when a centre not counted as fixed had lines; else null. */
  notCounted: string | null;
  /** False on the venue's current month (the picker goes no further). */
  hasNext: boolean;
}

/** «Spesa del mese»: formatting only; every figure comes from /api/reports/monthly-spend. */
export function monthlySpendView(spend: MonthlySpend): MonthlySpendView {
  return {
    month: monthLabel(spend.month),
    total: formatEuro(spend.totalEur),
    purchasesTotal: formatEuro(spend.purchases.eur),
    fixedTotal: formatEuro(spend.fixed.totalEur),
    purchases: spend.purchases.groups
      .filter((group) => group.eur !== 0)
      .map((group) => ({
        key: group.key,
        label: t(
          (group.key === "unassigned"
            ? "ingredientGroup.none"
            : `ingredientGroup.${group.key}`) as MessageKey,
        ),
        amount: formatEuro(group.eur),
      })),
    fixed: fixedCostMonthView(spend.fixed)?.rows ?? [],
    notCounted:
      spend.notCountedEur === 0
        ? null
        : t("monthlySpend.notCounted", { amount: formatEuro(spend.notCountedEur) }),
    hasNext: spend.month < spend.currentMonth,
  };
}

/** The month before (-1) or after (+1) a first day, as the route's `?month=YYYY-MM`. */
export function adjacentMonth(firstDay: string, step: -1 | 1): string {
  const [year, month] = firstDay.split("-").map(Number) as [number, number];
  const date = new Date(Date.UTC(year, month - 1 + step, 1));
  return `${date.getUTCFullYear()}-${String(date.getUTCMonth() + 1).padStart(2, "0")}`;
}
