"use client";

import { useCallback, useEffect, useState } from "react";
import { FactDetail, FactList } from "@/components/fact-list";
import { Button, Card, ErrorAlert, Field, Select, SubHeading, SuccessNote } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import {
  categoryOptions,
  invoiceFixedCostView,
  toCategory,
} from "@/lib/costing/fixed-cost-link-view";
import { t } from "@/lib/i18n";
import type { InvoiceFixedCost } from "@/server/costing/invoice-fixed-costs";

/**
 * «Costo fisso: …» on an approved invoice (owner and admin, founder 2026-12-02). Reads and writes
 * /api/invoices/[id]/fixed-cost only; any other role gets 403 and sees nothing.
 */
export function FixedCostPicker({ invoiceId }: { invoiceId: string }) {
  const [state, setState] = useState<InvoiceFixedCost | null>(null);
  const [value, setValue] = useState<string>("");
  const [error, setError] = useState<string | null>(null);
  const [saved, setSaved] = useState(false);
  const [busy, setBusy] = useState(false);

  const show = useCallback((next: InvoiceFixedCost) => {
    setState(next);
    const view = invoiceFixedCostView(next);
    if (view.kind === "picker") setValue(view.value);
  }, []);

  useEffect(() => {
    void (async () => {
      const result = await apiJson<InvoiceFixedCost>(`/api/invoices/${invoiceId}/fixed-cost`);
      if (result.ok) show(result.data);
    })();
  }, [invoiceId, show]);

  if (!state) return null;
  const view = invoiceFixedCostView(state);
  if (view.kind === "hidden") return null;

  async function save() {
    setBusy(true);
    setError(null);
    setSaved(false);
    const result = await apiJson<InvoiceFixedCost>(`/api/invoices/${invoiceId}/fixed-cost`, {
      method: "PUT",
      body: { category: toCategory(value) },
    });
    setBusy(false);
    if (result.ok) {
      show(result.data);
      setSaved(true);
    } else setError(result.error.message);
  }

  return (
    <Card className="flex flex-col gap-3" data-testid="fixed-cost-picker">
      <SubHeading>{t("fixedCost.invoice.title")}</SubHeading>
      {view.kind === "blocked" ? (
        <p>{view.message}</p>
      ) : (
        <>
          <FactList>
            <FactDetail
              label={t("fixedCost.invoice.month")}
              value={view.month}
              testId="fixed-cost-month"
            />
            <FactDetail
              label={t("fixedCost.invoice.net")}
              value={view.net}
              testId="fixed-cost-net"
              figure
            />
          </FactList>
          <Field label={t("fixedCost.invoice.label")}>
            <Select
              value={value}
              onChange={(event) => {
                setValue(event.target.value);
                setSaved(false);
              }}
              data-testid="fixed-cost-category"
            >
              {categoryOptions(view.unlinkOnly).map((option) => (
                <option key={option.value} value={option.value}>
                  {option.label}
                </option>
              ))}
            </Select>
          </Field>
          <ErrorAlert message={error} />
          {saved && <SuccessNote role="status">{t("fixedCost.invoice.saved")}</SuccessNote>}
          <Button variant="secondary" onClick={save} disabled={busy}>
            {t("fixedCost.invoice.save")}
          </Button>
        </>
      )}
    </Card>
  );
}
