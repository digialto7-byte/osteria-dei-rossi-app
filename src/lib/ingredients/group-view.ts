import { t } from "@/lib/i18n";
import { INGREDIENT_GROUPS, type IngredientGroup } from "./groups";

/** The name shown for a group; null is «Da assegnare». */
export function groupLabel(group: IngredientGroup | null): string {
  return t(group ? `ingredientGroup.${group}` : "ingredientGroup.none");
}

/**
 * Items by group in screen order, «Da assegnare» first, then the eight groups; empty groups are left out. The items keep
 * the order they came in (the API sorts by name).
 */
export function byGroup<T extends { group: IngredientGroup | null }>(
  items: readonly T[],
): { group: IngredientGroup | null; items: T[] }[] {
  return [null, ...INGREDIENT_GROUPS]
    .map((group) => ({ group, items: items.filter((item) => item.group === group) }))
    .filter((section) => section.items.length > 0);
}

export interface GroupBatch {
  ids: string[];
  group?: IngredientGroup;
  isDrink?: true;
}

/**
 * The PATCH /api/ingredients/groups bodies that confirm the accepted suggestions: one per group, plus one that flags the
 * suggested drinks. Suggestions not accepted are left out; nothing else is sent.
 */
export function suggestionBatches(
  suggestions: readonly { id: string; group: IngredientGroup; isDrink: boolean }[],
  accepted: ReadonlySet<string>,
): GroupBatch[] {
  const chosen = suggestions.filter((suggestion) => accepted.has(suggestion.id));
  const batches: GroupBatch[] = INGREDIENT_GROUPS.flatMap((group) => {
    const ids = chosen.filter((suggestion) => suggestion.group === group).map((s) => s.id);
    return ids.length > 0 ? [{ ids, group }] : [];
  });
  const drinks = chosen.filter((suggestion) => suggestion.isDrink).map((s) => s.id);
  if (drinks.length > 0) batches.push({ ids: drinks, isDrink: true });
  return batches;
}
