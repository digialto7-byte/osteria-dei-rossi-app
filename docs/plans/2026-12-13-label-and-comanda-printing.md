# Label and comanda printing (founder decision 2026-12-13)

Design agreed with the lead on 2026-12-13 (with its answers and additions). ADR: `docs/adr/adr-052-label-and-comanda-printing.md`. Replaces the
bridge of M29 and the bridge half of M40 for now; M28's acceptance is met by PR 1; M30 is not in scope (the QR is already its URL).

Hardware: one Brother QL-820NWBc, 62 mm continuous DK roll, 300 dpi, on the venue Wi-Fi/Ethernet. Everything prints from the phone through the
OS print sheet (AirPrint on iPhone, the Android print service with the Brother plugin).

## 1. Rendering
Print-styled HTML + inline SVG QR, built in the browser from `/api` JSON; no server PNG. Vector QR and text stay sharp at 300 dpi; Italian text
in system fonts; no satori/resvg/canvas in a Vercel function; no new route for the label. QR: `uqr` 0.1.3 (MIT, no dependencies), pinned
exactly; error correction M. No external QR service, no secret.

## 2. Page size
One `<style>` inside the print sheet (a child of body, after `globals.css`): `@media print { @page { size: 62mm Lmm; margin: 0 } }`, every other
child of body hidden. All sizes in `--pmm` (1 mm × scale). Label L = setting; ticket L (PR 2) = measured DOM height in mm, rounded up. One
label/ticket = one page; no fit-to-page. Checked in Playwright through Chromium's PDF of the page (one page, 62 × L mm to a CSS pixel).

## 3. Labels (PR 1)
- «Stampa etichetta» on `/produzione/[id]/etichetta`, reached from the batch screen (= reprint). Content: recipe, produced date and time,
  use-by, portions, lot, operator initials (the existing `GET /api/batches/:id/label`, `labelLines`). QR = `${origin}/produzione/<batchId>`:
  the batch screen reads `/api/batches/:id`, RLS decides, another tenant's id → not found.
- Decant label: «Etichetta» per lot row on `/magazzino/[ingredientId]` → `/magazzino/[ingredientId]/lotto/[lotId]/etichetta`, reading
  `GET /api/stock/lots/:id/label` (`public.raw_lot_label`, owner/admin/chef, role check first, no cost): ingredient, received, the
  supplier's expiry, the supplier's lot code, supplier. No QR (M30 has no lot route); no after-opening use-by (needs new capture, left out).

## 4. Test print
`/impostazioni/stampa` (owner and admin; linked from the label pages, the Impostazioni menu group is full): the settings, «Stampa di prova»
(62 mm page with a 50 mm ruler, a 40 × 20 mm box, a sample QR), a measured-line field that suggests the scale, and the device's mode.

## 5. Settings (migration `20261214100000_print_settings.sql`)
`tenant.label_length_mm` smallint default 40 (25–120), `tenant.print_scale_pct` smallint default 100 (50–200, page and content),
`tenant.comanda_print` boolean default false. Written by `set_tenant_settings` (keys `labelLengthMm`, `printScalePct`, `comandaPrint`; same
lock and audit row; P0001 `print_setting_invalid`, 22023 on a wrong type), its answer adds `printing`. Read by `public.print_settings()` (any
role) through `GET /api/settings/print`. Written through `PATCH /api/settings/venue`. The comanda toggle is shown only in PR 2.

## 6. Comanda (PR 2, after PR 1 is merged)
Fires go through the outbox (`/api/sync` «fire» ops). The order page remembers the opIds of fires it queued itself while online; when the
outcome for one comes back applied within 20 s, the tab is visible and `comandaPrint` is on, it reads the ticket and calls `window.print()`.
Same rule for «Via la n» calls (lead answer a). A fire replayed later by sync, or one this tab did not queue, prints nothing by itself:
«Ristampa» covers it. Read: `public.comanda_tickets(p_line_ids uuid[])` filters `app.kitchen_ticket_rows` (the kitchen screen's builder; no
second formula); owner/admin/chef any ticket, a waiter only tickets with `firedBy` = self, else 42501 → 403. Route
`GET /api/kitchen/tickets/print?lines=…`. One page per ticket: table, covers, uscita / «Subito» / «aggiunta», time, waiter, lines with qty or
weight, notes, voids, large type. «Ristampa» on each ticket card of `/cucina` (chef/owner/admin) and each sent uscita of the order page (that
waiter, owner, admin).

### 6a. PR 2 as built (2026-12-17)
- Migration `20261217100000_comanda_tickets.sql`: `public.comanda_tickets(uuid[])`, stable, reads `app.kitchen_ticket_rows(tenant, clock_timestamp())`
  (as `public.kitchen_tickets`), active and closed tickets. Waiter: tickets they sent or whose uscita they called; only others' → 42501. pgTAP 473.
- `GET /api/kitchen/tickets/print?lines=…` (owner, admin, chef, waiter; feature `kitchen`, the module of its folder; `no-store`).
- Order page: `useComandaAutoPrint` remembers the opIds of this tab's fires queued while online; an outcome `applied` within 20 s, page visible,
  switch on → one automatic `print()` and a «Stampa comanda» bar for 30 s (with the never-silent fallback). Queued offline or replayed later:
  nothing. «Ristampa comanda» under each unfolded sent course (the lines the server has as sent). The paper of a reprint says RISTAMPA.
- Kitchen screen: «Ristampa» on each active card prints the card's own ticket (no second read of the ticket); the print scale is read only on
  the tap, so the poll stays the screen's only read.
- «Via la n»: no waiter UI queues a call yet (the op kind and its draft exist). The hook takes any op id with the line ids it prints, so a
  call op prints by the same rule once a button queues it.
- Allergens: the kitchen screen shows no allergen field per line; the ticket prints exactly what the screen shows (notes, «Da dividere», voids).
- Settings: «Stampa la comanda dopo «Invia»» on Impostazioni › Stampa (off by default).

## 7. iOS and the Home-Screen app (lead addition 1)
`window.print()` has been unreliable or a no-op in iOS standalone web apps. The page detects standalone and iOS, never fails silently: when no
print sheet is seen (no `beforeprint`/`afterprint`, `print()` did not block), or always in an iOS Home-Screen app, the button stays and
«Apri nel browser» / «Copia link» are offered (Safari may ask to sign in: its storage is not the installed app's). The test print page says
which mode it runs in. The open check is in the ADR.

## 8. Data and cache (lead addition 2)
Print pages render only the role's reads (no cost key: strict Zod outputs, pgTAP checks). Print reads are `no-store` and not on the service
worker allowlist, so nothing is cached with another user's data.

## 9. Tests
Vitest: page maths and CSS, QR path against the matrix, print mode and the print attempt, decant lines, routes, Zod, the settings patch,
parity of the ranges with the migration, the label contents. pgTAP 472: defaults, roles, ranges and types, audit, isolation, the decant read.
Playwright (`e2e/label-printing.spec.ts`): print media shows only the sheet; the PDF is one 62 × 40 mm page, then 55,8 × 45 mm after the
settings change; the QR URL; the decant label; another tenant's id. A real printer cannot be tested here.

## Strings «da approvare»
All new `print.*` keys in `src/lib/i18n/messages/it.ts` (and `en.ts`), plus `venueSettingsError.print_setting_invalid`.
