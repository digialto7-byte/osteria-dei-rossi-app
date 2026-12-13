"use client";

import { useState } from "react";
import { InfoTip } from "@/components/info-tip";
import { Button, ErrorAlert, TextInput } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import { fromMonthInput, toMonthInput } from "@/lib/invoices/competence-month";
import type { InvoiceDetail } from "@/server/invoices/invoices";

/**
 * «Mese di competenza»: the month whose fixed costs the invoice counts in (founder 2026-12-12). Empty means the
 * month of the invoice date. Saved through the API, which checks role and state and records the change.
 */
export function CompetenceMonth({
  invoiceId,
  competenceMonth,
  onSaved,
}: {
  invoiceId: string;
  competenceMonth: string | null;
  onSaved: (invoice: InvoiceDetail) => void;
}) {
  const [value, setValue] = useState(toMonthInput(competenceMonth));
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const changed = value !== toMonthInput(competenceMonth);

  async function save() {
    setError(null);
    setBusy(true);
    const result = await apiJson<{ invoice: InvoiceDetail }>(
      `/api/invoices/${invoiceId}/competence-month`,
      { method: "PUT", body: { competenceMonth: fromMonthInput(value) } },
    );
    setBusy(false);
    if (result.ok) onSaved(result.data.invoice);
    else setError(result.error.message);
  }

  return (
    <section aria-labelledby="competence-month-label" className="flex flex-col gap-2">
      <label id="competence-month-label" className="flex flex-col gap-1.5">
        <span className="text-[0.9375rem] font-bold text-ink">
          {t("invoices.competenceMonth.label")}
        </span>
        <TextInput
          type="month"
          value={value}
          onChange={(event) => setValue(event.target.value)}
          data-testid="competence-month"
        />
      </label>
      <InfoTip>
        <span className="text-sm leading-snug">{t("invoices.competenceMonth.hint")}</span>
      </InfoTip>
      <ErrorAlert message={error} />
      {changed && (
        <Button onClick={() => void save()} disabled={busy}>
          {t("invoices.competenceMonth.save")}
        </Button>
      )}
    </section>
  );
}
