# Supplier invoices → fixed costs (2026-12-02)

Founder decisions 2026-12-02: categories Affitto, Utenze, Personale, Manutenzione, Consulenze, Altro;
a month's fixed cost per category = linked invoices' net total (by invoice month) **plus** the typed
amount; Costi shows both («da fatture» + «inserito a mano»). MVP, lean tests. One PR,
`feat/invoice-fixed-costs`.

## 1. How a non-food invoice is approved today (no change needed)

Read from `approve_invoice` (latest: `20261023110600_approve_invoice_variance.sql`),
`app.approval_lines` / `app.approval_blockers` (`20261022140400`, `20261022141000`):

- Every invoice line has `is_stock` (default true). The reviewer sets `is_stock = false` on a line
  that is not stock (luce, affitto, commercialista) and may tag it with a `cost_centre_id`
  (`review_update_line`). `lines_unmapped` and `line_base_qty_unavailable` only look at
  `is_stock` lines, so an invoice with **no stock lines** has no mapping blockers.
- `approve_invoice` then writes no price history and no receipts (both iterate `is_stock` lines only)
  but **always** inserts the `payable` (gross − credits, due date from the invoice or supplier
  terms). So scadenze, estratto fornitore and payables already work for non-food invoices.
- Header blockers still apply: supplier, invoice date, due date, totals match.

So the feature is purely a classification on top of an approved invoice: approval, payables and
scadenze are untouched.

## 2. Per invoice, not per line

Per invoice for the MVP. The data already has a per-line hook (`invoice_line.cost_centre_id` on
non-stock lines) but it is free-form, rarely filled and has no category semantics; mixing the two
would double the paths. One utility bill, one rent invoice, one accountant invoice = one category.

Mixed invoices (food + a detergent line) cannot be linked: the link is refused with
`invoice_has_stock_lines` when the invoice has any `is_stock` line, so food spend is never counted
twice (food cost via receipts and fixed cost via the link). Open question Q1.

## 3. Who links, audit, unlinking

- **Owner and admin** (founder 2026-12-02, Q2 in §8).
- Only **approved** invoices can be linked (`invoice_not_approved` otherwise); the amount is final then.
- **Append-only ledger**, newest row per invoice wins (same pattern as `fixed_cost_period`):
  unlinking = a new row with `category = null`. The ledger is the audit (who, when, what); no
  `audit_event` widening. Same category again = no new row (double tap).

## 4. Data model (no rewrite of `fixed_cost_period`)

Migration `…_invoice_fixed_cost.sql` (timestamp after main's newest at push time):

- `create type public.fixed_cost_category as enum ('rent','utilities','labour','maintenance','consulting','other')`
  (UI: Affitto, Utenze, Personale, Manutenzione, Consulenze, Altro).
- `public.invoice_fixed_cost_link (id, tenant_id, invoice_id, category fixed_cost_category null,
  created_at clock_timestamp(), created_by)`; FKs `(tenant_id, invoice_id)` → invoice,
  `(tenant_id, created_by)` → app_user; index `(tenant_id, invoice_id, created_at desc)`.
  RLS on; select policy tenant + role owner or admin; no insert/update/delete grants; append-only and
  no-truncate triggers; added to the `purge_demo_data` table list (ADR-018).
- `public.set_invoice_fixed_cost(p_invoice uuid, p_category fixed_cost_category)` — SECURITY
  DEFINER, `search_path = ''`, `app.require_fixed_cost_reader()` first, invoice lock, checks above,
  returns `{invoiceId, category, month, netEur}`.
- `public.invoice_fixed_cost(p_invoice uuid)` — owner/admin read of the current category for one invoice.
- `app.fixed_cost_invoices(p_tenant, p_month) returns table (category, net_eur)` — Σ
  `invoice.net_total` of approved invoices whose current link is non-null, grouped by category,
  `date_trunc('month', invoice_date) = p_month`. (Credits ignored in the MVP; note in PR.)
- `public.fixed_cost_months(p_from date, p_to date)` — owner/admin; per month and category:
  `fromInvoicesEur`, `typedEur`, `totalEur`. Typed = the month's in-force `fixed_cost_period`
  row (rent→Affitto, utilities→Utenze, labour→Personale, others 0), carried forward exactly as today.
- `app.fixed_cost_at` (plate allocation, used by plate_costs, kpi_items, weight reads):
  `create or replace` so `monthly_total` = typed in force + invoices of the date's month;
  `no_fixed_costs` only when both are absent. With no links, every output is identical, so existing
  tests stay green unchanged.

`fixed_cost_period` keeps its rows, columns and history; `enter_fixed_costs` is unchanged.

## 5. Screens and API

- `GET/PUT /api/invoices/[id]/fixed-cost` (owner and admin) → the two procedures. Kept apart from the invoice
  reads so admin-visible responses (and the `fatture` MCP schema) never carry a fixed-cost field.
- Invoice detail `/fatture/[id]` (approved, owner and admin, no stock lines; a linked invoice that can no longer be linked offers unlinking only): card «Costo fisso» with a select
  (Nessuno + the six categories) and «Salva»; shows the invoice month and net. Mixed invoice: a
  one-line note instead of the picker.
- `/costi`: the fixed-cost card gains «Questo mese» — per category «da fatture», «inserito a
  mano», totale, from `GET /api/fixed-costs/months` (last 12 months, via `fixed_cost_months`). `/costi/impostazioni` unchanged.
- New strings in `it.ts`/`en.ts`, Italian marked `// (da approvare)`.

## 6. MCP reads

- `costi_contesto`: no fixed costs, no change.
- `fatture`: unchanged (owner and admin read it; the category stays off it in the MVP).
- `kpi_periodo`, `costi_piatti`, `oggi_riepilogo` (owner): schemas unchanged; the per-plate fixed
  cost now includes linked invoices through `app.fixed_cost_at`. No new MCP tool.

## 7. Tests (lean)

pgTAP: roles (owner ok; admin, chef, waiter 42501 on both procedures and `fixed_cost_months`;
RLS 0 rows for admin on the table; no anon grants), one happy path link → month split → unlink,
`invoice_has_stock_lines`, `fixed_cost_at` includes the linked net. Vitest: route roles + one happy
path per route, the Costi split view. Playwright: one path, owner links an approved utility invoice
and sees it «da fatture» on Costi.

## 8. PR split and decisions

One PR. Lead's answers (founder decisions 2026-12-02):
- Q1: mixed invoices are refused (`invoice_has_stock_lines`). Unlinking is always allowed.
- Q2: **owner and admin** read fixed costs and link invoices. This widens the owner-only rule of
  2026-10-23: `app.require_fixed_cost_reader` (so `enter_fixed_costs` and `fixed_cost_status`), the
  `fixed_cost_period` RLS policy, `GET/POST /api/fixed-costs`, the `/costi` fixed-cost card and
  `/costi/impostazioni`. Chef and waiter stay refused. The tests that asserted owner-only were
  re-pinned on purpose with a note. Not widened (out of scope): the plate rows' fixed-cost fields,
  the dashboard tile, the reports and exports, and the MCP reads.
- Q3: credit notes. The invoice data has no credit-note type (`document_type` is TD01, TD24 or
  TD25) and `net_total` is never negative, so credits are not counted in the MVP.

As built: the month split is its own read, `GET /api/fixed-costs/months` (last 12 months in the
venue's zone), instead of a new field on `GET /api/fixed-costs`; the settings page is unchanged.
