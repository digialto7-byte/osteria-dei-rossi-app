/** The fixed-cost categories (founder 2026-12-02), in the database enum's order. */
export const FIXED_COST_CATEGORIES = [
  "rent",
  "utilities",
  "labour",
  "maintenance",
  "consulting",
  "other",
] as const;
export type FixedCostCategory = (typeof FIXED_COST_CATEGORIES)[number];
