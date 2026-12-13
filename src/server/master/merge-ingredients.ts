import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { ApiError } from "@/lib/api/errors";
import { t } from "@/lib/i18n";
import type { IngredientGroup } from "@/lib/ingredients/groups";
import {
  blockerMessage,
  isMergeBlocker,
  type MergeBlocker,
} from "@/lib/ingredients/merge-blockers";
import type { BaseUnit } from "@/lib/units";
import type { DbError } from "./db-errors";
import type { Allergen } from "./ingredients";

// «Unisci ingredienti» (docs/plans/2026-12-13-merge-ingredients.md): public.merge_ingredients_preview and
// public.merge_ingredients. Owner and admin only, in the route and again in Postgres.

export const mergeTargetQuery = z.object({ target: z.uuid() });
export const mergeBody = z.strictObject({ targetId: z.uuid() });

export type MergeWarning =
  | { code: "allergens_added"; allergens: Allergen[] }
  | { code: "group_copied"; group: IngredientGroup }
  | { code: "stock_flag_differs" };

export interface MergePreview {
  source: { id: string; name: string; baseUnit: BaseUnit };
  target: { id: string; name: string; baseUnit: BaseUnit };
  supplierItems: number;
  invoiceLines: number;
  recipes: { key: string; name: string; version: number; isActive: boolean; combined: boolean }[];
  stockByLocation: { locationId: string; location: string; qty: number }[];
  staffMealRule: "none" | "moved" | "conflict";
  allergensAdded: Allergen[];
  groupCopied: IngredientGroup | null;
  blockers: MergeBlocker[];
  warnings: MergeWarning[];
}

export interface MergeResult {
  sourceId: string;
  targetId: string;
  supplierItems: number;
  recipes: number;
  invoiceLines: number;
  staffMealRule: "none" | "moved";
  allergensAdded: Allergen[];
  groupCopied: IngredientGroup | null;
}

function recipesFromDetail(details: string | null | undefined): string[] | undefined {
  if (!details) return undefined;
  try {
    const parsed: unknown = JSON.parse(details);
    return Array.isArray(parsed)
      ? parsed.filter((x): x is string => typeof x === "string")
      : undefined;
  } catch {
    return undefined;
  }
}

/** A database error of the two procedures as an ApiError with a safe Italian message; anything else names only the SQLSTATE. */
export function mapMergeDbError(error: DbError): ApiError | Error {
  switch (error.code) {
    case "42501":
      return new ApiError(403, "forbidden", "Operazione non consentita per il tuo ruolo.");
    case "P0002":
      return new ApiError(404, "not_found", "Risorsa non trovata.");
    case "P0001":
      if (error.message === "merge_same_ingredient") {
        return new ApiError(422, "merge_same_ingredient", t("merge.blocker.merge_same_ingredient"));
      }
      if (isMergeBlocker(error.message)) {
        const blocker: MergeBlocker = {
          code: error.message,
          recipes: recipesFromDetail(error.details),
        };
        return new ApiError(409, error.message, blockerMessage(blocker));
      }
      break;
  }
  return new Error(`Unexpected database error ${error.code ?? "unknown"}`);
}

async function rpc<T>(
  supabase: SupabaseClient,
  name: "merge_ingredients_preview" | "merge_ingredients",
  sourceId: string,
  targetId: string,
): Promise<T> {
  const { data, error } = await supabase.rpc(name, { p_source: sourceId, p_target: targetId });
  if (error) throw mapMergeDbError(error);
  return data as T;
}

/** What a merge of source into target would change, and what blocks it. Writes nothing. */
export const previewMerge = (supabase: SupabaseClient, sourceId: string, targetId: string) =>
  rpc<MergePreview>(supabase, "merge_ingredients_preview", sourceId, targetId);

/** Merges source into target in one database transaction. */
export const mergeIngredients = (supabase: SupabaseClient, sourceId: string, targetId: string) =>
  rpc<MergeResult>(supabase, "merge_ingredients", sourceId, targetId);
