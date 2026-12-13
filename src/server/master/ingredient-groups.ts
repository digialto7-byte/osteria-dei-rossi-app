import type { SupabaseClient } from "@supabase/supabase-js";
import { suggestGroup, suggestsDrink, type IngredientGroup } from "@/lib/ingredients/groups";
import { mapDbError } from "./db-errors";
import { bulkGroupPatch, type bulkGroupBody } from "./ingredients";
import { MAX_LIST_ROWS } from "./resource";
import type { z } from "zod";

export interface GroupSuggestion {
  id: string;
  group: IngredientGroup;
  /** Pre-ticks «Bevanda» for a drink group; only when the item is not a drink yet. */
  isDrink: boolean;
}

/**
 * «Suggerisci gruppi»: a group for each active item still «Da assegnare», by the keyword rules of suggestGroup. Nothing
 * is written: the screen pre-fills these for a person to confirm (Rule B).
 */
export async function groupSuggestions(supabase: SupabaseClient): Promise<GroupSuggestion[]> {
  const { data, error } = await supabase
    .from("ingredient")
    .select("id, name, is_drink")
    .is("stock_group", null)
    .eq("is_active", true)
    .order("name")
    .limit(MAX_LIST_ROWS);
  if (error) throw mapDbError(error);
  return (data as { id: string; name: string; is_drink: boolean }[]).flatMap((row) => {
    const group = suggestGroup(row.name);
    return group ? [{ id: row.id, group, isDrink: row.is_drink || suggestsDrink(group) }] : [];
  });
}

/** Moves the named items to a group and/or sets their drink flag. RLS limits it to owner and admin of the tenant. */
export async function applyBulkGroup(
  supabase: SupabaseClient,
  body: z.infer<typeof bulkGroupBody>,
): Promise<number> {
  const { data, error } = await supabase
    .from("ingredient")
    .update(bulkGroupPatch(body))
    .in("id", body.ids)
    .select("id");
  if (error) throw mapDbError(error);
  return (data as unknown[]).length;
}
