"use client";

import { useState, type FormEvent } from "react";
import { Badge, Button, Field, LedgerRow, TextInput } from "@/components/ui";
import { FacetLinks } from "@/components/facet-links";
import { basisChoices, basisLabel, ingredientFigures } from "@/lib/costing/cost-view";
import { t } from "@/lib/i18n";
import type { FacetLink } from "@/lib/nav/facet-links";
import { parseDecimal, toField } from "@/lib/numbers/parse-decimal";
import type { CostBasis, IngredientCost } from "@/server/costing/types";

/** One ingredient with the cost in use, its prices, the buttons that switch the basis and the owner's manual price. */
export function IngredientCostRow({
  ingredient,
  avgCostN,
  busy,
  onSwitch,
  onManualPrice,
  facets = [],
}: {
  ingredient: IngredientCost;
  avgCostN: number;
  busy: boolean;
  onSwitch: (basis: CostBasis) => void;
  /** Saves the typed price (EUR per base unit, net of VAT) and makes it the basis. */
  onManualPrice: (unitPriceEur: number) => void;
  /** Links to the same ingredient's other screens, chosen by the page for the role. */
  facets?: readonly FacetLink[];
}) {
  const [price, setPrice] = useState(
    ingredient.basis === "manual" ? toField(ingredient.unitCostEur) : "",
  );
  const [invalid, setInvalid] = useState(false);
  const figures = ingredientFigures(ingredient);
  const nameId = `ingredient-cost-${ingredient.id}`;
  const errorId = `ingredient-manual-error-${ingredient.id}`;

  function submit(event: FormEvent) {
    event.preventDefault();
    const parsed = parseDecimal(price);
    if (!parsed.ok || parsed.value === null || parsed.value <= 0 || parsed.value > 100000) {
      setInvalid(true);
      return;
    }
    setInvalid(false);
    onManualPrice(parsed.value);
  }

  return (
    <LedgerRow className="flex flex-col gap-1.5 py-3">
      <span id={nameId} className="font-bold [overflow-wrap:anywhere]">
        {ingredient.name}
        {!ingredient.isActive && (
          <span className="font-normal text-ink-muted"> ({t("common.inactive")})</span>
        )}
      </span>
      <div className="flex flex-wrap items-center gap-2">
        <Badge tone="neutral">{basisLabel(ingredient.basis, avgCostN)}</Badge>
        {figures === null && <Badge tone="warning">{t("costs.ing.none")}</Badge>}
      </div>
      {figures && <p className="num text-sm text-ink-muted">{figures}</p>}
      <FacetLinks links={facets} />
      <div className="flex flex-wrap gap-2">
        {basisChoices(ingredient.basis).map((choice) => (
          <Button
            key={choice.basis}
            variant="secondary"
            disabled={busy}
            aria-describedby={nameId}
            onClick={() => onSwitch(choice.basis)}
          >
            {choice.label}
          </Button>
        ))}
      </div>
      <form method="post" onSubmit={submit} className="flex flex-wrap items-end gap-2" noValidate>
        <Field label={t("costs.ing.manualLabel", { unit: ingredient.baseUnit })}>
          <TextInput
            type="text"
            inputMode="decimal"
            name="unitPriceEur"
            autoComplete="off"
            value={price}
            aria-invalid={invalid || undefined}
            aria-describedby={invalid ? errorId : undefined}
            onChange={(e) => setPrice(e.target.value)}
          />
        </Field>
        <Button type="submit" variant="secondary" disabled={busy} aria-describedby={nameId}>
          {t("costs.ing.manualSave")}
        </Button>
      </form>
      {invalid && (
        <span id={errorId} role="alert" className="text-sm text-danger">
          {t("costs.ing.manualInvalid")}
        </span>
      )}
    </LedgerRow>
  );
}
