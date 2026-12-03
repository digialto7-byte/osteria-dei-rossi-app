/**
 * SP5 (docs/plans/2026-12-03-sp5-entitlements.md §1, ADR-039): the feature keys of `platform.feature`. Postgres decides whether a key is on
 * (`app.feature_enabled`); this list only lets routes name a key that exists and lets the UI read `/api/me.features`.
 */
export const FEATURE_KEYS = [
  "core",
  "invoices",
  "invoices.extraction",
  "costing",
  "payables",
  "stock",
  "alerts",
  "production",
  "orders",
  "kitchen",
  "offline",
  "day_close",
  "reports",
  "push_forecast",
  "exports",
  "reservations",
  "weight_sales",
  "connector",
  "demo_data",
  "multi_venue",
] as const;
export type FeatureKey = (typeof FEATURE_KEYS)[number];

/** A key as Postgres may send it (a module, metered or release key); keys only, never an amount. */
export const FEATURE_KEY_PATTERN =
  /^(?:[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)?|release:[a-z0-9][a-z0-9_-]{0,62})$/;
