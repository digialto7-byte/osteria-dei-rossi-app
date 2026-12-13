import { t } from "@/lib/i18n";
import type { MessageKey } from "@/lib/i18n/messages/keys";

/** Why a merge cannot run; the database checks the same list again inside the merge's transaction. */
export const MERGE_BLOCKERS = [
  "merge_source_merged",
  "merge_target_unavailable",
  "merge_unit_mismatch",
  "merge_drink_mismatch",
  "merge_source_has_stock",
  "merge_open_count",
  "merge_opening_draft",
  "merge_recipe_conflict",
  "merge_recipe_invalid",
  "merge_staff_meal_conflict",
] as const;
export type MergeBlockerCode = (typeof MERGE_BLOCKERS)[number];

export interface MergeBlocker {
  code: MergeBlockerCode;
  /** The recipes named by merge_recipe_conflict / merge_recipe_invalid. */
  recipes?: string[];
}

export const isMergeBlocker = (code: string): code is MergeBlockerCode =>
  (MERGE_BLOCKERS as readonly string[]).includes(code);

/** The Italian sentence for a blocker (also used by the screen for the preview's list). */
export function blockerMessage(blocker: MergeBlocker): string {
  const recipes = (blocker.recipes ?? []).join(", ");
  return t(`merge.blocker.${blocker.code}` as MessageKey, { recipes });
}
