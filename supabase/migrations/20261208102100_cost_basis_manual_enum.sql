-- Manual ingredient price (docs/plans/2026-12-01-manual-ingredient-price.md §2): the third cost basis. Its own migration, because a new enum value cannot be used in the
-- transaction that adds it; 20261208102200 uses it.
alter type public.cost_basis add value 'manual';
