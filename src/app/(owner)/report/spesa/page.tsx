"use client";

import { useEffect, useState } from "react";
import { BackLink } from "@/components/back-link";
import { FactList, FactRow } from "@/components/fact-list";
import { InfoTip } from "@/components/info-tip";
import { Button, Card, ErrorAlert, Heading, Muted, SubHeading } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { adjacentMonth, monthlySpendView } from "@/lib/costing/monthly-spend-view";
import { t } from "@/lib/i18n";
import { emptyText } from "@/lib/reports/report-view";
import type { MonthlySpend } from "@/server/costing/monthly-spend";

const FORBIDDEN = 403;

/**
 * «Spesa del mese»: how much was spent in a month and on what (purchases by group plus the fixed costs of the Costi fissi card).
 * One read of /api/reports/monthly-spend per month; owner and admin (anyone else gets 403 and sees the reserved notice).
 */
export default function MonthlySpendPage() {
  // null = the venue's current month (the server decides it).
  const [month, setMonth] = useState<string | null>(null);
  const [spend, setSpend] = useState<MonthlySpend | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let current = true;
    void apiJson<MonthlySpend>(
      `/api/reports/monthly-spend${month === null ? "" : `?month=${month}`}`,
    ).then((result) => {
      if (!current) return;
      if (result.ok) {
        setSpend(result.data);
        setError(null);
      } else {
        setError(result.status === FORBIDDEN ? emptyText("reserved") : result.error.message);
      }
    });
    return () => {
      current = false;
    };
  }, [month]);

  const header = (
    <>
      <BackLink href="/report">{t("nav.reports")}</BackLink>
      <Heading>{t("monthlySpend.title")}</Heading>
    </>
  );
  if (error !== null) {
    return (
      <>
        {header}
        <ErrorAlert message={error} />
      </>
    );
  }
  if (spend === null) {
    return (
      <>
        {header}
        <Muted>{t("common.loading")}</Muted>
      </>
    );
  }

  const view = monthlySpendView(spend);
  return (
    <>
      {header}
      <div className="flex items-center justify-between gap-2">
        <Button variant="secondary" onClick={() => setMonth(adjacentMonth(spend.month, -1))}>
          {t("fixedCost.month.previous")}
        </Button>
        <p className="font-bold" data-testid="monthly-spend-month">
          {view.month}
        </p>
        <Button
          variant="secondary"
          onClick={() => setMonth(adjacentMonth(spend.month, 1))}
          disabled={!view.hasNext}
        >
          {t("fixedCost.month.next")}
        </Button>
      </div>

      <Card className="flex flex-col gap-3" data-testid="monthly-spend-total">
        <div className="flex items-center gap-2">
          <SubHeading>{t("monthlySpend.total")}</SubHeading>
          <InfoTip>{t("monthlySpend.help.total")}</InfoTip>
        </div>
        <FactList>
          <FactRow label={t("monthlySpend.purchases")} figure testId="monthly-spend-purchases">
            {view.purchasesTotal}
          </FactRow>
          <FactRow label={t("monthlySpend.fixed")} figure testId="monthly-spend-fixed">
            {view.fixedTotal}
          </FactRow>
          <FactRow label={t("monthlySpend.total")} figure testId="monthly-spend-sum">
            <strong>{view.total}</strong>
          </FactRow>
        </FactList>
      </Card>

      <Card className="flex flex-col gap-3" data-testid="monthly-spend-groups">
        <div className="flex items-center gap-2">
          <SubHeading>{t("monthlySpend.purchasesByGroup")}</SubHeading>
          <InfoTip>{t("monthlySpend.help.purchases")}</InfoTip>
        </div>
        {view.purchases.length === 0 ? (
          <Muted>{t("monthlySpend.noPurchases")}</Muted>
        ) : (
          <FactList>
            {view.purchases.map((row) => (
              <FactRow
                key={row.key}
                label={row.label}
                figure
                testId={`monthly-spend-group-${row.key}`}
              >
                {row.amount}
              </FactRow>
            ))}
          </FactList>
        )}
      </Card>

      <Card className="flex flex-col gap-3" data-testid="monthly-spend-centres">
        <div className="flex items-center gap-2">
          <SubHeading>{t("monthlySpend.fixedByCentre")}</SubHeading>
          <InfoTip>{t("monthlySpend.help.fixed")}</InfoTip>
        </div>
        {view.fixed.length === 0 ? (
          <Muted>{t("fixedCost.month.empty")}</Muted>
        ) : (
          <FactList>
            {view.fixed.map((row) => (
              <FactRow
                key={row.key}
                label={`${row.label} (${row.source})`}
                figure
                testId={`monthly-spend-${row.key}`}
              >
                {row.amount}
              </FactRow>
            ))}
          </FactList>
        )}
        {view.notCounted === null ? null : (
          <div className="flex items-center gap-2" data-testid="monthly-spend-not-counted">
            <Muted>{view.notCounted}</Muted>
            <InfoTip>{t("monthlySpend.help.notCounted")}</InfoTip>
          </div>
        )}
      </Card>
    </>
  );
}
