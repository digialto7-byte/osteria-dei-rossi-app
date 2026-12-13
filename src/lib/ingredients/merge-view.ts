import { t } from "@/lib/i18n";
import { groupLabel } from "@/lib/ingredients/group-view";
import { allergenLabel } from "@/lib/recipes/recipe-view";
import { formatQty } from "@/lib/units/format";
import type { Ingredient } from "@/server/master/ingredients";
import type { MergePreview, MergeWarning } from "@/server/master/merge-ingredients";
import { blockerMessage } from "./merge-blockers";

type MergeFields = Pick<
  Ingredient,
  "id" | "name" | "baseUnit" | "isDrink" | "isActive" | "mergedIntoId"
>;

/** «Unisci con…» is offered on an active ingredient that was never merged, to owner and admin (canEdit). */
export const canMerge = (ingredient: MergeFields, canEdit: boolean): boolean =>
  canEdit && ingredient.isActive && !ingredient.mergedIntoId;

/**
 * The ingredients a source may be merged into: active, never merged, not the source, the same base unit and the same
 * drink flag (the database refuses the others anyway). Sorted by name.
 */
export function mergeTargets<T extends MergeFields>(all: readonly T[], source: MergeFields): T[] {
  return all
    .filter(
      (i) =>
        i.id !== source.id &&
        i.isActive &&
        !i.mergedIntoId &&
        i.baseUnit === source.baseUnit &&
        i.isDrink === source.isDrink,
    )
    .sort((a, b) => a.name.localeCompare(b.name, "it"));
}

/** «unito a X» for a retired ingredient; the name when the target is in the list, else a generic text. */
export function mergedLabel(ingredient: MergeFields, all: readonly MergeFields[]): string | null {
  if (!ingredient.mergedIntoId) return null;
  const target = all.find((i) => i.id === ingredient.mergedIntoId);
  return target ? t("merge.mergedInto", { name: target.name }) : t("merge.mergedIntoUnknown");
}

function warningText(warning: MergeWarning, targetName: string): string {
  switch (warning.code) {
    case "allergens_added":
      return t("merge.warning.allergens_added", {
        name: targetName,
        allergens: warning.allergens.map((a) => allergenLabel(a)).join(", "),
      });
    case "group_copied":
      return t("merge.warning.group_copied", {
        name: targetName,
        group: groupLabel(warning.group),
      });
    case "stock_flag_differs":
      return t("merge.warning.stock_flag_differs", { name: targetName });
  }
}

/** The preview as the sentences the screen shows: what moves, what blocks, what to know. No data logic in the component. */
export function previewLines(preview: MergePreview): {
  changes: string[];
  stock: string[];
  blockers: string[];
  warnings: string[];
  canConfirm: boolean;
} {
  const changes = [
    t("merge.supplierItems", { n: preview.supplierItems }),
    t("merge.invoiceLines", { n: preview.invoiceLines }),
    t("merge.recipes", { n: preview.recipes.length }),
    ...preview.recipes.flatMap((r) => [
      ...(r.combined ? [t("merge.recipeCombined", { name: r.name })] : []),
      ...(!r.isActive ? [t("merge.recipeInactive", { name: r.name })] : []),
    ]),
    ...(preview.staffMealRule === "moved"
      ? [t("merge.staffMeal", { name: preview.target.name })]
      : []),
  ];
  const stock = preview.stockByLocation.map((s) =>
    t("merge.stockLine", { location: s.location, qty: formatQty(s.qty, preview.source.baseUnit) }),
  );
  return {
    changes,
    stock,
    blockers: preview.blockers.map(blockerMessage),
    warnings: preview.warnings.map((w) => warningText(w, preview.target.name)),
    canConfirm: preview.blockers.length === 0,
  };
}
