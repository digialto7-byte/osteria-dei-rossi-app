"use client";

import { BackLink } from "@/components/back-link";
import { ErrorAlert, Heading, Muted, SuccessNote } from "@/components/ui";
import { useHashScroll } from "@/components/use-hash-scroll";
import { t } from "@/lib/i18n";
import { ingredientFacets } from "@/lib/nav/facet-links";
import { canEditRules } from "@/lib/rules/rules-view";
import type { IngredientRulesResponse } from "@/server/rules/output";
import { IngredientRuleCard, type IngredientRulesPatch } from "../ingredient-rule-card";
import { useRules } from "../use-rules";
import { InfoTip } from "@/components/info-tip";

/**
 * The reorder rules of every stock ingredient. Reads /api/rules/ingredients and writes /api/rules/ingredients and
 * /api/counts/critical; the status, the reasons and the next window of each card are the server's.
 */
export default function RuleIngredientsPage() {
  const rules = useRules<IngredientRulesResponse>("/api/rules/ingredients");
  const canEdit = rules.role !== null && canEditRules(rules.role);
  useHashScroll(rules.data !== null);

  if (rules.forbidden) {
    return (
      <>
        <Heading>{t("rules.ingredients.title")}</Heading>
        <ErrorAlert message={t("rules.forbidden")} />
      </>
    );
  }
  return (
    <>
      <BackLink href="/riordino">{t("rules.back")}</BackLink>
      <Heading>{t("rules.ingredients.title")}</Heading>
      <InfoTip>{t("rules.ingredients.hint")}</InfoTip>
      <ErrorAlert message={rules.error} />
      {rules.saved && <SuccessNote role="status">{t("rules.saved")}</SuccessNote>}
      {rules.data === null ? (
        !rules.error && <Muted>{t("common.loading")}</Muted>
      ) : rules.data.items.length === 0 ? (
        <Muted>{t("rules.ingredients.empty")}</Muted>
      ) : (
        <div className="flex flex-col gap-3">
          {rules.data.items.map((item) => (
            <IngredientRuleCard
              key={item.ingredientId}
              item={item}
              choices={rules.data?.supplierItems ?? []}
              canEdit={canEdit}
              facets={ingredientFacets(
                { id: item.ingredientId, isStock: true },
                rules.role,
                "rules",
              )}
              busy={rules.busyId === item.ingredientId}
              error={rules.errors[item.ingredientId] ?? null}
              onSave={(patch: IngredientRulesPatch) =>
                void rules.save(item.ingredientId, "/api/rules/ingredients", {
                  ingredientId: item.ingredientId,
                  ...patch,
                })
              }
              onCriticalChange={(critical) =>
                void rules.save(item.ingredientId, "/api/counts/critical", {
                  ingredientId: item.ingredientId,
                  critical,
                })
              }
            />
          ))}
        </div>
      )}
    </>
  );
}
