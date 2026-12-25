# ADR-052: Labels and comande print from the phone through the OS print sheet (no print bridge for now)

- **Status:** proposed
- **Date:** 2026-12-13 · **Decided by:** founder for the hardware and scope (2026-12-13: one Brother QL-820NWBc, 62 mm continuous DK roll, on the
  venue network; no Raspberry Pi, no bridge, no cloud-polling printer); design by the printing builder, approved by the lead on 2026-12-13.
- **Plan:** `docs/plans/2026-12-13-label-and-comanda-printing.md`. PR 1 (labels, test print, settings): migration `20261214100000_print_settings.sql`,
  pgTAP `472`. PR 2 (the comanda ticket): migration `20261217100000_comanda_tickets.sql`, pgTAP `473`.
- **Replaces, for now:** the print bridge of M29 (Raspberry Pi + brother_ql_web) and the bridge half of M40 (ESC/POS over the bridge). M30
  (scan-to-act) is unchanged and still to come; the label QR is already the URL it will open.
- **Builds on:** ADR-002/003 (ledgers, tenant_id, RLS, roles in Postgres), ADR-022 (the service worker), ADR-027 (the A4 print stylesheet).

## Context
- A web app cannot print silently. From a phone, `window.print()` opens the OS print sheet (AirPrint on iPhone, the Android print service with
  the Brother plugin) and the person taps «Stampa».
- DigiAlto's research (not checked on a device): with AirPrint and a Brother QL, labels came out about 6× too large after iPadOS 18.0.1; the
  roll in the AirPrint paper list may not match the loaded roll; only "actual size / 100 %" works, "fit to page" breaks the layout.
- The founder and the staff use the installed Home-Screen app (standalone; web push needs it). `window.print()` has been unreliable or a
  no-op in iOS standalone web apps on some versions.

## Decision
1. **Print-styled HTML with an inline SVG QR, built in the browser from `/api/*` JSON.** No server-rendered PNG: a vector QR and system-font
   text stay sharp at 300 dpi whatever the OS does to the page (a PNG would have to be exactly 732 px wide for 62 mm and blurs on any rescale);
   no satori/resvg/canvas in a Vercel function (bundle size, cold start); no new route for the label. The QR comes from `uqr` 0.1.3 (MIT, no
   dependencies, pinned exactly), the only new dependency. No external QR service, no secret.
2. **The page is the label.** A `<style>` inside the print sheet (a child of `<body>`, after `globals.css`) sets
   `@media print { @page { size: 62mm <L>mm; margin: 0 } }` and hides every other child of body, so the A4 rule loses and no blank page
   follows. Every printed size is `calc(var(--pmm) * n)`, where `--pmm` is 1 mm × the venue's scale. One label = one page. Nothing relies on the
   browser's fit.
3. **Two venue settings to correct a phone, one switch for PR 2:** `tenant.label_length_mm` (25–120, default 40), `tenant.print_scale_pct`
   (50–200, default 100, applied to the page and the content), `tenant.comanda_print` (default off; its toggle appears only with PR 2). Written
   by `set_tenant_settings` (owner and admin, role check first, the tenant-row lock, one audit row); read by `public.print_settings()` (any role,
   no cost). Not added to `tenant_settings()`, which feeds `/api/me` and the phones' strict offline cache.
4. **A test print page** (Impostazioni › Stampa, owner and admin): a 50 mm ruler, a 40 × 20 mm box and a sample QR on a 62 mm page, the
   measured-line helper that suggests a scale, and the device's mode (browser, installed app, installed app on iPhone/iPad).
5. **Never fail silently.** The «Stampa» button watches for the print sheet (`beforeprint`/`afterprint`, or `print()` blocking). When none is
   seen, or always in an iOS Home-Screen app, it stays and the page offers «Apri nel browser» and «Copia link».
6. **Roles and data.** Labels read the existing cost-free reads (`/api/batches/:id/label`; for decant labels the new `public.raw_lot_label`,
   owner/admin/chef, and `GET /api/stock/lots/:id/label`). The QR carries only `/produzione/<batchId>`; that page reads `/api/batches/:id`, so RLS
   decides (another tenant's id → not found). Print reads are `no-store` and none is on the service worker's offline allowlist, so no other
   user's data is cached.

## Consequences
- No hardware or service at the venue to maintain; printing works from any phone that can reach the printer.
- One extra tap per print (the OS sheet). Printing a comanda from the waiter's phone (PR 2) depends on that phone printing at that moment; the
  kitchen screen stays the source of truth.
- **Open hardware/OS check (founder, first test):** on the real iPhone (Home-Screen app and Safari) and the Android phone: does the print
  sheet open from the installed app; does the 50 mm line measure 50 mm at scale 100 %; does the roll appear as 62 mm. The test print page
  shows the mode, so the first result tells us which path works. If the Home-Screen app never opens the sheet, the fallback (open in Safari)
  is the path, and a bridge (M29) comes back on the table.
- Decant labels have no QR (M30 has no lot route yet) and no after-opening use-by (the app does not capture one).
