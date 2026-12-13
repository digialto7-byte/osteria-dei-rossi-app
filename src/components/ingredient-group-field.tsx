"use client";

import { Checkbox, Field, Select } from "@/components/ui";
import { InfoTip } from "@/components/info-tip";
import { t } from "@/lib/i18n";
import { INGREDIENT_GROUPS, type IngredientGroup } from "@/lib/ingredients/groups";
import { groupLabel } from "@/lib/ingredients/group-view";

/** The group picker: «Da assegnare» (empty) and the eight fixed groups. */
export function GroupField({
  value,
  onChange,
  hint,
}: {
  value: IngredientGroup | null;
  onChange: (group: IngredientGroup | null) => void;
  /** e.g. "suggerito dalla descrizione", behind the «i». */
  hint?: string;
}) {
  return (
    <Field label={t("ingredients.group")} hint={hint} hintAsTip>
      <Select
        value={value ?? ""}
        onChange={(event) => onChange((event.target.value || null) as IngredientGroup | null)}
      >
        <option value="">{groupLabel(null)}</option>
        {INGREDIENT_GROUPS.map((group) => (
          <option key={group} value={group}>
            {groupLabel(group)}
          </option>
        ))}
      </Select>
    </Field>
  );
}

/** «Bevanda per la rivendita», with what it means behind the «i». */
export function DrinkField({
  checked,
  onChange,
}: {
  checked: boolean;
  onChange: (checked: boolean) => void;
}) {
  return (
    <div className="flex flex-col gap-1">
      <Checkbox
        label={t("ingredients.isDrink")}
        checked={checked}
        onChange={(event) => onChange(event.target.checked)}
      />
      <InfoTip>
        <span className="text-sm leading-snug">{t("ingredients.isDrinkHint")}</span>
      </InfoTip>
    </div>
  );
}
