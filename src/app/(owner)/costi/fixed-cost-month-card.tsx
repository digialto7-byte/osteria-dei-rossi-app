"use client";

import { useEffect, useState } from "react";
import { FactList, FactRow } from "@/components/fact-list";
import { Card, Muted, SubHeading } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { fixedCostSplitView } from "@/lib/costing/fixed-cost-link-view";
import { t } from "@/lib/i18n";
import type { FixedCostMonth } from "@/server/costing/invoice-fixed-costs";

/**
 * This month's fixed costs per category, «da fatture» and «inserito a mano» (founder 2026-12-02).
 * Owner and admin; anyone else gets 403 from /api/fixed-costs/months and sees nothing.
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
  const view = fixedCostSplitView(months[0]);
  return (
    <Card className="flex flex-col gap-3" data-testid="fixed-cost-month">
      <SubHeading>{t("fixedCost.month.title")}</SubHeading>
      {view === null ? (
        <Muted>{t("fixedCost.month.empty")}</Muted>
      ) : (
        <>
          <p className="font-bold">{view.month}</p>
          {view.rows.map((row) => (
            <div key={row.category} data-testid={`fixed-cost-row-${row.category}`}>
              <p className="font-bold">{row.label}</p>
              <FactList>
                <FactRow label={t("fixedCost.month.fromInvoices")} figure>
                  {row.fromInvoices}
                </FactRow>
                <FactRow label={t("fixedCost.month.typed")} figure>
                  {row.typed}
                </FactRow>
                <FactRow label={t("fixedCost.month.total")} figure>
                  <strong>{row.total}</strong>
                </FactRow>
              </FactList>
            </div>
          ))}
          <FactList>
            <FactRow label={t("fixedCost.month.total")} figure testId="fixed-cost-month-total">
              <strong>{view.total}</strong>
            </FactRow>
          </FactList>
        </>
      )}
    </Card>
  );
}
