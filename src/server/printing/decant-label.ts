import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { mapStockDbError } from "@/server/stock/errors";

const calendarDate = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);

/** Strict, cost-free output of GET /api/stock/lots/:id/label: an undeclared key (a cost) makes the parse throw, a 500, never a leak. */
export const decantLabelOutput = z.strictObject({
  rawLotId: z.uuid(),
  ingredientId: z.uuid(),
  ingredientName: z.string(),
  receivedOn: calendarDate,
  expiry: calendarDate.nullable(),
  supplierLotCode: z.string().nullable(),
  supplierName: z.string(),
});

/** GET /api/stock/lots/:id/label: public.raw_lot_label (owner, admin, chef; another tenant's or an unknown lot → 404). */
export async function getDecantLabel(supabase: SupabaseClient, rawLotId: string) {
  const { data, error } = await supabase.rpc("raw_lot_label", { p_lot: rawLotId });
  if (error) throw mapStockDbError(error);
  return decantLabelOutput.parse(data);
}
