import { t, type MessageKey } from "@/lib/i18n";
import { formatEuro } from "@/lib/money/format";
import type { FixedCostMonth } from "@/server/costing/fixed-cost-months";
import { monthLabel } from "./cost-view";

export interface FixedCostMonthRow {
  key: string;
  label: string;
  /** «da fatture» (a cost centre) or «inserito a mano» (a typed figure). */
  source: string;
  amount: string;
}

export interface FixedCostMonthView {
  month: string;
  rows: FixedCostMonthRow[];
  total: string;
}

/**
 * A month of fixed costs (founder 2026-12-03): one row per cost centre «da fatture», then the typed figures «inserito a mano»
 * (zero ones left out), then the total. Null when the month is empty.
 */
export function fixedCostMonthView(month: FixedCostMonth | undefined): FixedCostMonthView | null {
  if (!month || month.totalEur === 0) return null;
  const fromInvoices = t("fixedCost.month.fromInvoices");
  const typed = t("fixedCost.month.typed");
  return {
    month: monthLabel(month.month),
    rows: [
      ...month.centres.map((centre) => ({
        key: `centre-${centre.costCentreId}`,
        label: centre.name,
        source: fromInvoices,
        amount: formatEuro(centre.netEur),
      })),
      ...month.typed
        .filter((row) => row.eur !== 0)
        .map((row) => ({
          key: `typed-${row.kind}`,
          label: t(`fixedCost.typed.${row.kind}` as MessageKey),
          source: typed,
          amount: formatEuro(row.eur),
        })),
    ],
    total: formatEuro(month.totalEur),
  };
}
