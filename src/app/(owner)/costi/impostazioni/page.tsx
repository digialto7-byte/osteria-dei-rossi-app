"use client";

import { BackLink } from "@/components/back-link";
import { useCallback, useEffect, useState } from "react";
import { ErrorAlert, Heading, Muted } from "@/components/ui";
import { apiJson, detailList } from "@/lib/api/client";
import {
  emptyFixedCostForm,
  fieldErrors,
  fixedCostsView,
  rulesFormFrom,
  toFixedCostBody,
  toSettingsPatch,
  type FieldErrors,
  type FixedCostFormState,
  type RulesFormState,
} from "@/lib/costing/cost-forms";
import { t } from "@/lib/i18n";
import type { CostSettings, FixedCostPeriod } from "@/server/costing/types";
import { CostCentresSection } from "./cost-centres-section";
import { CostRulesForm } from "./cost-rules-form";
import { FixedCostForm } from "./fixed-cost-form";
import { FixedCostMonthCard } from "../fixed-cost-month-card";

const FORBIDDEN = 403;

/**
 * The cost rules, the monthly fixed costs and the cost centres (owner and admin since the founder decisions of
 * 2026-12-02 and 2026-12-03: the API answers 403 to everyone else, and then the form is not shown at all).
 */
export default function CostSettingsPage() {
  const [rules, setRules] = useState<RulesFormState | null>(null);
  const [rulesErrors, setRulesErrors] = useState<FieldErrors>({});
  const [rulesSaved, setRulesSaved] = useState(false);
  const [fixed, setFixed] = useState<FixedCostFormState>(emptyFixedCostForm());
  const [fixedErrors, setFixedErrors] = useState<FieldErrors>({});
  const [fixedSaved, setFixedSaved] = useState(false);
  const [periods, setPeriods] = useState<FixedCostPeriod[] | null>(null);
  const [forbidden, setForbidden] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // Kept apart from `error`: a later save must not clear the reason the fixed-cost form is missing.
  const [periodsError, setPeriodsError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  // Bumped after a save so the month card (which loads once) shows the new figures.
  const [monthsVersion, setMonthsVersion] = useState(0);

  const loadPeriods = useCallback(async () => {
    const result = await apiJson<{ periods: FixedCostPeriod[] }>("/api/fixed-costs");
    // 403 is the answer for everyone but the owner and the admin: the fixed-cost form is simply not theirs. Any
    // other failure is shown, not hidden.
    const view = fixedCostsView(result);
    if (view.kind === "form") {
      setPeriods(view.periods);
      setPeriodsError(null);
    } else if (view.kind === "error") setPeriodsError(view.message);
  }, []);

  useEffect(() => {
    // Loading when the page opens is the effect's job here.
    void (async () => {
      const result = await apiJson<CostSettings>("/api/settings");
      if (!result.ok) {
        if (result.status === FORBIDDEN) setForbidden(true);
        else setError(result.error.message);
        return;
      }
      setRules(rulesFormFrom(result.data));
      await loadPeriods();
    })();
  }, [loadPeriods]);

  async function saveRules() {
    if (!rules) return;
    setRulesSaved(false);
    const parsed = toSettingsPatch(rules);
    if (!parsed.ok) return setRulesErrors(parsed.errors);
    setBusy(true);
    const result = await apiJson<CostSettings>("/api/settings", {
      method: "PATCH",
      body: parsed.body,
    });
    setBusy(false);
    if (!result.ok) {
      const details = detailList(result.error.details);
      setRulesErrors(fieldErrors(details));
      if (!details) setError(result.error.message);
      return;
    }
    setError(null);
    setRulesErrors({});
    setRules(rulesFormFrom(result.data));
    setRulesSaved(true);
  }

  async function saveFixed() {
    setFixedSaved(false);
    const parsed = toFixedCostBody(fixed);
    if (!parsed.ok) return setFixedErrors(parsed.errors);
    setBusy(true);
    const result = await apiJson("/api/fixed-costs", { method: "POST", body: parsed.body });
    setBusy(false);
    if (!result.ok) {
      const details = detailList(result.error.details);
      setFixedErrors(fieldErrors(details));
      if (!details) setError(result.error.message);
      return;
    }
    setError(null);
    setFixedErrors({});
    setFixedSaved(true);
    setMonthsVersion((v) => v + 1);
    await loadPeriods();
  }

  if (forbidden) {
    return (
      <>
        <Heading>{t("costs.settings.title")}</Heading>
        <ErrorAlert message={t("costError.forbidden")} />
      </>
    );
  }

  return (
    <>
      <BackLink href="/costi">{t("costs.recipe.back")}</BackLink>
      <Heading>{t("costs.settings.title")}</Heading>
      <ErrorAlert message={periodsError} />
      <ErrorAlert message={error} />
      {/* Founder 2026-12-05: «Costi fissi» opens this page, so the month browser lives here too (owner/admin; others get 403 and the card renders nothing). */}
      {periods !== null && <FixedCostMonthCard key={monthsVersion} />}
      {periods !== null && (
        <FixedCostForm
          state={fixed}
          errors={fixedErrors}
          periods={periods}
          busy={busy}
          saved={fixedSaved}
          onChange={setFixed}
          onSubmit={() => void saveFixed()}
        />
      )}
      {/* Founder 2026-12-03: fixed costs = cost centres, so the centres are managed here (owner and admin, like the form above). */}
      {periods !== null && <CostCentresSection />}
      {rules === null ? (
        !error && <Muted>{t("common.loading")}</Muted>
      ) : (
        <CostRulesForm
          state={rules}
          errors={rulesErrors}
          busy={busy}
          saved={rulesSaved}
          onChange={setRules}
          onSubmit={() => void saveRules()}
        />
      )}
    </>
  );
}
