"use client";

import { useEffect, useState } from "react";
import { FactList, FactRow } from "@/components/fact-list";
import { Card, Muted, SubHeading } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { fixedCostMonthView } from "@/lib/costing/fixed-cost-month-view";
import { t } from "@/lib/i18n";
import type { FixedCostMonth } from "@/server/costing/fixed-cost-months";

/**
 * This month's fixed costs (founder 2026-12-03): one row per cost centre «da fatture», the typed figures «inserito a mano»
 * and the total. Owner and admin; anyone else gets 403 from /api/fixed-costs/months and sees nothing.
 */
export function FixedCostMonthCard() {
  const [months, setMonths] = useState<FixedCostMonth[] | null>(null);

  useEffect(() => {
    void (async () => {
      const result = await apiJson<{ months: FixedCostMonth[] }>("/api/fixed-costs/months");
      if (result.ok) setMonths(result.data.months);
    })();
  }, []);

  if (months === null) return null;
  const view = fixedCostMonthView(months[0]);
  return (
    <Card className="flex flex-col gap-3" data-testid="fixed-cost-month">
      <SubHeading>{t("fixedCost.month.title")}</SubHeading>
      {view === null ? (
        <Muted>{t("fixedCost.month.empty")}</Muted>
      ) : (
        <>
          <p className="font-bold">{view.month}</p>
          <FactList>
            {view.rows.map((row) => (
              <FactRow
                key={row.key}
                label={`${row.label} (${row.source})`}
                figure
                testId={`fixed-cost-row-${row.key}`}
              >
                {row.amount}
              </FactRow>
            ))}
            <FactRow label={t("fixedCost.month.total")} figure testId="fixed-cost-month-total">
              <strong>{view.total}</strong>
            </FactRow>
          </FactList>
        </>
      )}
    </Card>
  );
}
