"use client";

import { useEffect, useState } from "react";
import { FactList, FactRow } from "@/components/fact-list";
import { Button, Card, Muted, SubHeading } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { monthLabel } from "@/lib/costing/cost-view";
import { fixedCostMonthView } from "@/lib/costing/fixed-cost-month-view";
import { t } from "@/lib/i18n";
import type { FixedCostMonth } from "@/server/costing/fixed-cost-months";

/**
 * Fixed costs by month, starting on the current one with a previous/next picker (founder 2026-12-05) (founder 2026-12-03): one row per cost centre «da fatture», the typed figures «inserito a mano»
 * and the total. Owner and admin; anyone else gets 403 from /api/fixed-costs/months and sees nothing.
 */
export function FixedCostMonthCard() {
  const [months, setMonths] = useState<FixedCostMonth[] | null>(null);
  // Newest first from the API: 0 is the current month, higher is further back.
  const [index, setIndex] = useState(0);

  useEffect(() => {
    void (async () => {
      const result = await apiJson<{ months: FixedCostMonth[] }>("/api/fixed-costs/months");
      if (result.ok) setMonths(result.data.months);
    })();
  }, []);

  if (months === null || months.length === 0) return null;
  const last = months.length - 1;
  const current = months[Math.min(index, last)];
  if (current === undefined) return null;
  const view = fixedCostMonthView(current);
  return (
    <Card className="flex flex-col gap-3" data-testid="fixed-cost-month">
      <SubHeading>{t("fixedCost.month.title")}</SubHeading>
      <div className="flex items-center justify-between gap-2">
        <Button variant="secondary" onClick={() => setIndex(index + 1)} disabled={index >= last}>
          {t("fixedCost.month.previous")}
        </Button>
        <p className="font-bold">{monthLabel(current.month)}</p>
        <Button variant="secondary" onClick={() => setIndex(index - 1)} disabled={index <= 0}>
          {t("fixedCost.month.next")}
        </Button>
      </div>
      {view === null ? (
        <Muted>{t("fixedCost.month.empty")}</Muted>
      ) : (
        <>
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
