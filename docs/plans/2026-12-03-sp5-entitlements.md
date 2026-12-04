# SP5 — Entitlements: features, plans, overrides, observe/enforce

- **Source:** `docs/plans/2026-11-13-platform-saas.md` §4, §6.5 (the `release` kind), §8 step 3, §10a SP5 (tests 1–8); ADR-039;
  MCP connector plan `docs/plans/2026-11-29-mcp-connector.md` §6 ("SP5 mapping").
- **Status:** approved by the lead 2026-12-03 (§9 choices 1–4 approved; notes L1–L3 folded in §10). Founder "go" given in the lead's chat on 2026-12-03.
- **Fixed by others:** tier names, contents and prices stay placeholders (FD3); tenant #1 starts in `observe` with `legacy-full`
  and is flipped to `enforce` by SP13, not here.

## 1. Feature catalogue (mapped from today's modules and routes)

`kind`: `module` (on/off), `metered` (on/off plus `monthly_limit`; counting is SP11), `release` (staged rollout, never sold, §6.5).
`core` and `exports` are **not switchable**: they are in every plan and an override to `false` is refused (`feature_not_switchable`).

| Key | Kind | requires | `/api/*` routes gated | Write procedures gated (`app.require_feature`) |
|---|---|---|---|---|
| `core` | module | — | none gated: `admin`, `audit`, `auth`, `devices`, `users`, `mfa`, `settings`, `ingredients`, `suppliers`, `supplier-items`, `recipes`, `today`, `me`, `health`, `push` | none |
| `invoices` | module | — | `invoices/*` | `approve_invoice`, `reject_invoice`, `review_*`, `invoice_fixed_cost`, `demo_stage_invoice` excluded (demo) |
| `invoices.extraction` | metered | `invoices` | `invoices/*/extract`; cron `extract` skips | extraction claim procedure |
| `costing` | module | — | `costs`, `fixed-costs`, `cost-centres` | `cost_centre` direct writes (trigger, §3), `set_ingredient_manual_price` |
| `payables` | module | `invoices` | `payables` | `set_payable_status`, payment reversal |
| `stock` | module | — | `stock`, `counts`, `locations` | `count_start`/close, `post_opening_stock`, `reverse_opening_stock`, waste; `location` writes (trigger) |
| `alerts` | module | — | `alerts`, `rules` | `acknowledge_alert`, `set_ingredient_rules` (rules part); pg_cron `alert-rules` skips |
| `production` | module | — | `batches`, `staff-meals`, `trace` | `produce_batch`, `adjust_batch`, `split_batch`, `set_staff_meal_rule` |
| `orders` | module | — | `menu`, `tables`, `dining-tables`, `table-groups`, `table-sessions`, `order-lines` | `open_table`, `add_order_line`, `update_order_line`, `fire_course`, `void_line`, `close_table`, `create_menu_item`, `create_dining_table`, … |
| `kitchen` | module | `orders` | `kitchen` | `kitchen_mark_line` |
| `offline` | module | `orders` | `sync` (per op: the op's own feature too) | `apply_op` |
| `day_close` | module | `orders` | `day-close` | day-close procedures |
| `reports` | module | — | `reports`, `dashboard` | none (reads only) |
| `push_forecast` | module | — | push-list / forecast routes under `reports` | `push_menu_item`, `push_claim` |
| `exports` | module | — | none gated (data portability, §6.2) | none |
| `reservations` | module | — | `reservations`; `public/reservations` via the SQL procedures only (L2); cron `reservation-mail` skips | `set_reservation_settings`, `accept_reservation`, `create_staff_reservation`, `split_reservation_tables`, public booking procedure |
| `weight_sales` | module | `orders` | weight settings route | weight settings write |
| `connector` | module | — | `connector/*`, `mcp` | see §4 (absorbs the venue switch) |
| `demo_data` | module | — | `demo` | `begin_demo_data` (only; `purge_demo_data` stays callable so a tenant can always clean up) |
| `multi_venue` | module | — | catalogue row only (SP2 switcher not gated yet) | none |
| `release:*` | release | — | none in SP5 (no release exists yet) | none |

The exact procedure list is fixed in PR 2 from `pg_proc` (a pgTAP catalogue test lists every volatile `public` function executable by
`authenticated` with its feature key or `core`, so a new procedure without a decision fails CI — same pattern SP6 will reuse).
**Integrity side effects are never gated** (§4.1): `fire_course` checks `orders` only and still writes batch/stock movements and
`order_line_cost` when `stock` is off (test 4).

## 2. Tables and functions (PR 1)

| Object | Notes |
|---|---|
| `platform.feature(key, kind, requires text[], switchable bool)` | catalogue; no `tenant_id`; listed in the SP3 platform catalogue list |
| `platform.plan(key, label, is_active)` | seeded: `legacy-full` (every feature, no limits) and placeholders `tier-1`, `tier-2`, `tier-3` (labels "Piano 1–3", contents from §4.2 as a starting point) |
| `platform.plan_feature(plan_key, feature_key, monthly_limit)` | |
| `public.tenant_subscription_event(tenant_id, plan_key, kind, trial_ends_at, effective_at, created_by_staff)` | append-only, RLS select owner/admin; current plan = newest row with `effective_at <= now()` |
| `public.tenant_feature_override(tenant_id, feature_key, enabled, monthly_limit, reason_code, expires_at, created_by_staff)` | append-only; newest unexpired row per key wins |
| `public.tenant_entitlement_mode_event(tenant_id, mode, created_by_staff)` | append-only; newest row wins; **no row = `observe`** (so every tenant, tenant #1 included, starts in observe without a backfill) |
| `app.entitlement_observation(tenant_id, feature_key, entry, day, hits, first_at, last_at)` | one counter row per tenant × feature × entry point × Rome day (upsert), so a busy service cannot flood it; RLS on, nothing for anon/authenticated; read by the console only |
| `app.feature_enabled(tenant, key)` | override → plan → false, then every `requires` key enabled (recursive, test 3); STABLE |
| `app.require_feature(key [, entry])` | role/tenant from the JWT; enabled → return; `enforce` → raise P0001 `feature_disabled` (DETAIL = key); `observe` → upsert observation, return |
| `app.feature_limit(tenant, key)` | override → plan → null |
| `app.features(tenant)` | `text[]` of enabled keys (for `/api/me`) |
| `public.feature_check(key, entry)` | the RPC `withApi({feature})` calls; returns `allowed` / `observed`, or raises; `authenticated` only |
| `app.gate_feature()` trigger (PR 2) | BEFORE INSERT/UPDATE on the tables the API writes directly (`cost_centre`, `location`, `invoice`; master tables stay `core`), arg = feature key; skip rules in L1 (§10) |

Seeding: every existing tenant gets one `tenant_subscription_event` (`legacy-full`, kind `migrated`); `create_tenant_with_owner` does the
same for new tenants until SP7 replaces it with the trial plan. All SECURITY DEFINER with `search_path = ''`, role check first, nothing
for anon.

## 3. Where the checks go

1. **SQL:** `perform app.require_feature('<key>')` right after the role check in each gated procedure (`create or replace` with the
   current body + one line), and the trigger for direct writes. Reads are not gated in SQL (owner/admin keep their data, §4.1); STABLE
   functions cannot log observations, so read gating lives in the API.
2. **API:** `withApi({ roles, feature: '<key>' })` calls `feature_check` after the session and before any work → 403 `feature_disabled`
   (Italian message). Public reservation routes: no `feature_check` (L2); the public booking procedures call
   `app.require_feature_for(<tenant from slug>, 'reservations', …)` and the route maps P0001 `feature_disabled` to the existing generic «non disponibile».
3. **Cron:** `alert-rules` and the `reservation-mail`, `extract`, `push` routes skip tenants where the feature is off **only in
   enforce**; `ledger-invariants`, `kpi-rollup`, retention and purge jobs run for every tenant (test 7).
4. **UI:** `/api/me` adds `features: string[]` (keys only, no money; waiter fixture extended, test 6); the drawer menu and Home hide
   switched-off modules. Convenience only.

## 4. The MCP connector switch (absorbed, no data loss)

Per connector plan §6: feature `connector` says what the venue **may** use; `tenant_connector_event` (unchanged, kept, still audited
`tenant.connector_enabled/disabled`) says what it **wants**. Redefine `app.connector_enabled(t) = app.feature_enabled(t,'connector') and
<newest event>`; in `observe` the feature half logs and counts as enabled, so tenant #1's behaviour is identical. Every caller (hook,
`connector_call_begin`, consent) already goes through that one function. `withApi({ feature: 'connector' })` on `connector/*` and `mcp`.
pgTAP 448–458 stay green unchanged.

## 5. Console (platform admin, SP3 console)

`public.platform_tenant_entitlements(tenant)` (read: plan, mode, overrides, effective features, last 30 days of observations) and three
writes, each `app.require_console()` first, append one event and one `platform.audit_event`
(`tenant.plan_changed`, `tenant.feature_override_set`, `tenant.entitlement_mode_changed`, detail = keys/booleans/reason code only):
`platform_set_plan`, `platform_set_feature_override` (refuses non-switchable keys, past `expires_at`, unknown keys),
`platform_set_entitlement_mode`. UI: a «Funzionalità» section on `/console/locali/[id]` with plan select, override list/form, mode toggle
with a confirm, observation table. Routes under `/api/platform/tenants/[id]/entitlements*`, `{ platform: true }`.

## 6. PR split (each mergeable alone)

| PR | Branch | Content | Tests |
|---|---|---|---|
| 1 | `feat/sp5-entitlements-core` | §2 migrations (trigger excluded), seeding, connector redefinition, `feature_check` and `my_features` RPCs, `withApi({feature})` option (no route uses it yet), `/api/me.features` | SP5 tests 2, 3, 5 (SQL), 6, 8; connector pgTAP unchanged; unit tests for `withApi` |
| 2 | `feat/sp5-entitlements-enforce` | §3: procedures, `app.gate_feature()` trigger (L1), public booking (L2), route options, cron skips, nav hiding, procedure catalogue test | SP5 tests 1, 4, 5 (API), 7; golden tests unchanged |
| 3 | `feat/sp5-entitlements-console` | §5 functions, routes, console UI | console pgTAP (require_console, audit rows, refusals), Vitest routes, one Playwright console flow |

Migrations from `20261209100300` (renamed if `main` moves). Nothing is enforced for any tenant before SP13 flips a mode, so PRs 1–2 can
ship in any week; PR 3 is what lets the founder test enforce on a test tenant.

## 7. Tenant #1 rollout

No mode row → `observe`; `legacy-full` seeded → every feature on → the observation log should stay empty. If it is not, that is a
mapping bug found without disruption. SP13 later writes `enforce` from the console after the FD23 period. Kill switch: a mode row
`observe` or an override, effective on the next query, no deploy.

## 8. Risks

- **Missed or wrong procedure mapping** → in `enforce` a module breaks. Mitigation: the PR 2 catalogue test, observe first, SP13 gate.
- **Gating an integrity side effect** (e.g. `consume_raw_fefo` under `stock`) → ledgers incomplete. Mitigation: only entry procedures are
  gated; test 4; `consume_raw_fefo`, `recipe_cost_at`, ledger writers stay ungated.
- **Extra round trip per request** (`feature_check`). Mitigation: one STABLE-ish lookup, measured with the perf workflow; routes without
  `feature` pay nothing.
- **Observation writes inside a rolled-back transaction are lost.** Accepted: the API-side `feature_check` logs in its own call.
- **`create or replace` of ~40 procedures** can silently drop a later change if `main` moves. Mitigation: bodies copied from the newest
  migration at PR time; the full pgTAP suite in CI.

## 9. Design choices for the lead (not fixed by the platform plan)

1. **Mode as an append-only event table, no row = `observe`** (plan says only "`entitlement_mode` per tenant"). Chosen for ADR-039's
   append-only rule and zero backfill.
2. **`core` and `exports` not switchable** (plan implies it: needed by everything / data portability).
3. **New tenants get `legacy-full`** until SP7 (otherwise every feature resolves off and the observe log fills).
4. **Observation as daily counter rows** rather than one row per call (test 5 still sees exactly one row).

No architect run: none of these changes ADR-039.

## 10. Lead notes (2026-12-03) and how PR 1 meets them

- **L1 — the direct-write trigger (PR 2).** It gates only a tenant JWT (`role = authenticated`, not a connector token): service-role, cron and
  script writes (extraction, demo, scripts) pass. Writes made inside an already-gated procedure pass because `app.require_feature_for` sets a
  transaction-local mark per key (`app.feature_checked(key)`, a GUC `sp5feature.<key>`; PR 1 ships and tests it), so `approve_invoice` and the
  invoice link flows never check twice. pgTAP for both in PR 2.
- **L2 — public reservations.** No `feature_check` and no secret key on the public routes: `app.require_feature_for(t, 'reservations', entry)`
  (PR 1) is called inside the public booking procedures with the tenant read from the slug (PR 2); the route maps `feature_disabled` to «non
  disponibile».
- **L3 — `feature_check`.** `authenticated` only; the tenant comes from the JWT (`app.tenant_id()`), never a parameter; a connector token (or any
  token without a tenant role) is refused 42501 before anything is read, so it gets no feature answer except through `app.connector_enabled`.
  The observation write is `insert … on conflict (tenant_id, feature_key, entry, day) do update set hits = hits + 1`, idempotent under
  concurrency.

PR 1 details settled while building:
- `effective_at` defaults to `now()` (transaction start), so a tenant created and checked in one transaction already has its plan.
- `app.connector_enabled` is STABLE and cannot log: in observe it counts the feature half as on; the connector routes log through
  `withApi({ feature: 'connector' })` in PR 2.
- `my_features()` lists, in observe, every module and metered key (nothing is refused, so nothing is hidden); release keys only when enabled.
- legacy-full holds every module and metered key; a release key is never in a plan (set per tenant by override); a later module adds itself to
  legacy-full in its own migration.
- Review of PR 1: `app.connector_switch(t)` is the venue's own choice; `set_connector_enabled` compares with it and `connector_state.enabled`
  shows it, so an off flip is recorded while the plan lacks the connector, and a plan change never turns the connector back on against the
  owner's off. The checked mark's GUC name is the key's md5 (no collisions). The observation log keeps at most 32 entries per tenant, key and
  day (the rest count as `other`). **Open for SP11:** an override with `monthly_limit` null falls back to the plan's limit, so an override
  cannot mean "unlimited" yet.

## 11. PR 2 decisions (for the lead)

- `purge_demo_data` and route `demo/purge` stay ungated (a tenant can always clean up); `erase_reservation_contact` and its route stay ungated
  (GDPR erasure).
- `mcp` has no `withApi` (connector token) and `connector/consent`, `consent/deny`, `grants` are `authenticated` routes: no `feature:`; the
  connector functions are catalogued `none`, gated by `app.connector_enabled`. **Open:** `connector_booking_commit` creates a reservation
  without checking `reservations`; gate it too, or leave the connector switch as the only gate?
- `set_ingredient_rules` and `set_recipe_rules` are gated whole under `alerts`; `set_service_periods` → `day_close`; `set_session_service`,
  `set_sale_settings` → `orders`; `set_table_booking` → `reservations`; `set_ingredient_critical` → `stock`; `forecast`,
  `record_dashboard_open` → API only.
- Cron skips live in the SQL claim and wake functions (`alert_rules_body`, `reservation_mail_claim_at`, `reservation_mail_due`,
  `push_claim_at`, `push_due`, `extraction_claim`), in enforce only; push is skipped on `reservations`; the cron routes are unchanged.
- Only `reports/push-list` and `reports/forecast` are `push_forecast`; the other reports routes are `reports`; `recipes/*/cost` stays core.
- Review of PR 2: `apply_op` and `/api/sync` are gated on `orders` (every order write from the screens goes through the outbox), so
  `offline` gates nothing server-side today. The connector switch and grant revoke stay ungated, so an owner can always switch off and
  revoke. Open, not changed: `app.extraction_due()` still wakes the extraction cron for a tenant whose `invoices.extraction` is off (the
  claim returns nothing; wasteful only).

## 12. Hand-off note (SP5 builder, 2026-12-04)

- **PR 1 #249** (`feat/sp5-entitlements-core`, head `1cc049ff`): reviewed and fixed; CI green except E2E shard 3/3, an infra timeout in
  "Install Playwright system dependencies" (run 47235670698). The builder cannot re-run jobs (403); the lead was asked to.
- **PR 2 #251** (`feat/sp5-entitlements-enforce`, base `feat/sp5-entitlements-core`): built, reviewed (one round, FAIL fixed: sync on
  `orders`), marked ready. When #249 merges, retarget #251 to `main`. Migrations 20261209100500–101600 must sort after `main`'s newest; if
  another migration lands first, rename them (and the newest-migration guards in tests/config m25, m25a, m25b, ux-quick-wins).
- **Open for the lead:** §11 (`connector_booking_commit` and `reservations`), §10 SP11 note (override limit null), `extraction_due` wake.
- **PR 3 (console), not started:** plan §5. `platform_tenant_entitlements(tenant)` read and `platform_set_plan`,
  `platform_set_feature_override`, `platform_set_entitlement_mode`, each `app.require_console()` first, one event plus one
  `platform.audit_event` (new actions `tenant.plan_changed`, `tenant.feature_override_set`, `tenant.entitlement_mode_changed`: extend
  `platform.audit_actions()` and re-pin 436's count; detail keys must pass `platform.audit_detail_ok` — extend its whitelist for
  `planKey`, `featureKey`, `mode`, `reasonCode`, `enabled`, `expiresAt` as needed). Routes under `/api/platform/tenants/[id]/entitlements*`
  with `{ platform: true }`; a «Funzionalità» section on `/console/locali/[id]`; pgTAP, Vitest and one Playwright console flow.
- **Local DB:** Supabase images cannot be pulled here; `scripts/test-db-native.sh`-style native Postgres 16 + pgTAP (setup script in the
  builder's scratchpad; 080 #47 fails natively on `main` too, collation).

## 13. PR 3 (console) as built (SP5 PR 3 builder, 2026-12-04)

- **Migrations** `20261209101700_entitlements_console.sql` (the four console functions; `platform.audit_actions()` + 3 actions,
  `platform.audit_detail_keys()` + `planKey`, `featureKey`, `enabled`, `reasonCode`, `hasExpiry`) and
  `20261209101800_entitlements_connector_booking_extraction.sql` (lead §11 a and b). Rename both if `main` gains a later migration first
  (and the newest-migration pins in tests/config m25, m25a, m25b, ux-quick-wins).
- **Read** `platform_tenant_entitlements(t)`: plan `{key,label}`, active plans, mode, one row per catalogue feature (`inPlan`, live
  `override {enabled, reasonCode, expiresAt}`, effective `enabled`), observations of the last 30 Rome days (at most 200).
- **Writes:** `platform_set_plan` and `platform_set_entitlement_mode` write nothing and answer `changed: false` when the value is already
  current; `platform_set_feature_override` always appends (no monthly limit: that is SP11). All three hold a per-tenant advisory lock.
  Refusals are 22023 codes (`plan_unknown`, `feature_unknown`, `feature_not_switchable` — also for enabling core/exports, `enabled_required`,
  `reason_code_invalid`, `expires_at_past`, `mode_invalid`) → 400 `invalid_request`; an unknown tenant is P0002 → 404.
- **Audit detail** never carries the expiry date (the detail regex refuses upper-case `T`/`Z` anyway): `hasExpiry` boolean instead.
- **Enforce confirm:** the UI asks first, and the route also refuses `{mode: "enforce"}` without `confirm: true` (400).
- **§11 a:** `connector_booking_prepare`/`_commit` call `app.require_feature_for(g.tenant_id, 'reservations', '<proname>')` after the grant
  lookup (prepare before its read-only dry run, so observe can log). The MCP route maps P0001 `feature_disabled` to `forbidden` (not
  `internal`, not reported). pgTAP 464 lists them as `none` + this one require_feature_for (re-pinned on purpose).
- **§11 b:** `app.extraction_due()` skips `app.feature_skipped(tenant, 'invoices.extraction')` (enforce only); 465's list re-pinned.
- **Open:** no "remove override" action — an override ends only by expiry or a newer override (append-only); the founder may want a
  "back to the plan" button later (it would need a nullable `enabled` or a `cleared` row kind).
