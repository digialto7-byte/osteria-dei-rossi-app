import { z } from "zod";
import { definedOnly, type ResourceSpec } from "./resource";
import { NON_EMPTY_MESSAGE, nonEmpty, trimmedText } from "./schemas";

interface CostCentreRow {
  id: string;
  name: string;
  is_active: boolean;
}

/** Where a non-stock invoice line is booked, e.g. "Pulizie" or "Gas". Owner and admin only. */
export interface CostCentre {
  id: string;
  name: string;
  isActive: boolean;
}

export const costCentreSpec: ResourceSpec<CostCentreRow, CostCentre> = {
  table: "cost_centre",
  columns: "id, name, is_active",
  toItem: (row) => ({ id: row.id, name: row.name, isActive: row.is_active }),
};

/** Created on the fly in the review or on the «Centri di costo» screen. */
export const createCostCentreBody = z.object({ name: trimmedText(60) });
/** Rename and/or (de)activate; no delete. The name stays unique per tenant ignoring case (cost_centre_name_uq). */
export const updateCostCentreBody = z
  .object({ name: trimmedText(60).optional(), isActive: z.boolean().optional() })
  .refine(nonEmpty, NON_EMPTY_MESSAGE);

export function costCentrePatch(body: z.infer<typeof updateCostCentreBody>) {
  return definedOnly({ name: body.name, is_active: body.isActive });
}
