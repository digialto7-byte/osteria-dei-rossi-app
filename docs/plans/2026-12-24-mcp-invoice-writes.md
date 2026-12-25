# Invoice tools for the Claude connector (MCP)

- **Status:** built (one PR). Design OK by lead V9 on 2026-12-24, with five additions (below).
- **Asked by:** founder, 2026-12-24: Claude can correct an invoice in review, approve it and mark it as paid.
- **Builds on:** `2026-11-29-mcp-connector.md` (§13, §14), ADR-050 (addendum 4), ADR-018, ADR-039.
- **Files:** `20261224100000_connector_invoice_write.sql`; pgTAP `474`; `src/server/connector/{tools,mcp}.ts`;
  `tests/integration/connector-invoices.int.ts`.

## Tools

| Tool | Input | Runs | Output |
|---|---|---|---|
| `fattura_dettaglio` (read) | `id`, `locationId?`, `page?` (100 lines a page) | `public.invoice_approval_preview` and the invoice's rows | header, flags, totals difference, lines with ids, every blocker with its lines and look-alike, what will be received and at what cost, the payable, active locations and cost centres |
| `correggi_fattura` | `invoiceId`, `supplierId?`, `competenceMonth?`, `header?`, `lines?` (1–50, each `lineId` + the fields of `review_update_line`), or `conferma` | `set_invoice_competence_month`, `review_update_line` per line, `review_update_header`; with a new supplier, the header and `review_set_supplier` first; in one transaction | `notice`, every changed field from/to on any line, lines mapped or repacked in other invoices, the invoice after, blockers left |
| `approva_fattura` | `invoiceId`, `locationId?`, or `conferma` | `approve_invoice` | `notice`, header, amount to pay, location, each line as posted (read from the ledger rows), warnings |
| `segna_pagata` | `invoiceId`, `paidOn`, or `conferma` | `set_payable_status(…, 'paid', paidOn)` | supplier, number, amount, due date, status from/to, `paidOn` |

The header goes last because it can move the invoice to `duplicate`, which locks everything else. A new supplier can do the same, so with one the
order is header, supplier, month, lines: the duplicate check sees the final number and date. If the invoice becomes a duplicate with steps still to
do, the correction is refused (`correction_makes_duplicate`) and names the look-alike.

For an approved invoice, `fattura_dettaglio` gives the quantities and costs that were posted, never a new estimate.

## Preview and commit

- Step 1 runs the write for real in a subtransaction that is always rolled back (§14.5 point 5 of the connector plan), so the preview is what
  step 2 writes.
- The pending row keeps two SHA-256 digests:
  1. **The state before:** the invoice, its lines, supplier, supplier items (packs), ingredients, cost centres, active locations and payable.
     The commit locks the invoice row, recomputes it and refuses if it differs.
  2. **The preview:** the commit compares what it wrote with what was shown, and rolls back if they differ. This also catches a change outside
     the invoice, such as another approval that moves the price average.
- Both answer `invoice_changed`, nothing is written, and the token stays unused. The preview holds stable values only (no new id, time or
  sequence); `connector-invoices.int.ts` prepares and commits in separate transactions, twice.
- **A blocked approval gives no token.** It answers `approval_blocked` with every blocker: a closed code list with fixed Italian texts.

## Decisions (lead, 2026-12-24)

- Q1: a blocked approval is an error with the blocker list, not a preview without a token.
- Q2: of an approved invoice only the competence month can change. The preview says it is approved and which months' totals move.
- Q3: a correction may turn the invoice into a duplicate, as in the app. The preview's first line says so, and that only the app can undo it.
- Q4: creating a supplier and splitting a line stay in the app.
- Additions: stable digest with a test in fresh transactions; `no_payable` for an invoice not approved yet; `paidOn` follows the app exactly (a
  future date is refused by `set_payable_status`, nothing else is added); every writing tool has `destructiveHint: true`; the audit list copied
  from the newest definition; costs only for a live owner or admin grant (pgTAP: a demoted holder).

## New consent (lead ruling, 2026-12-25)

- `connector_grant.consent_version` says which text the person accepted. Every grant made so far is 1: that page named only bookings as a write.
  The new page sends 2 with «Consenti»; a page that sends nothing (an old tab, an old deployment) gives 1.
- On a grant of version 1 the four invoice tools answer `reconsent_required`. `connector_call_begin` refuses first, so nothing about an invoice is
  read, and the refusal is logged. Every other tool works as before.
- **To do once after the release:** the founder and the other grant holder press «Revoca» on their own connection in Impostazioni › Collegamento a
  Claude, then connect Costì again in Claude. Without the revocation Supabase skips the consent page and the grant stays at version 1.

## Security

- The write path is §14's, unchanged: live grant, switch, role and second factor at every call; tool allowlist; 30 writes an hour per venue shared
  with the catalogue tools; 10-minute single-use token; call log. No new public function, path or grant.
- `app.connector_patch_shape` repeats the review routes' bounds, because a connector token can call the RPC without our route.
- Targets are ids only. Hidden characters in the input are refused; every string of a result goes through the sanitiser; notices and blockers are
  codes from Postgres with fixed texts, never document text.
- Audit: `invoice.corrected_by_connector` (fields from/to, no line description), `invoice.approved_by_connector`, `payable.paid_by_connector`.
  `created_by` is the member who granted the connector and `after.grantId` the grant. The procedures' own rows stay.
- **Residual risk:** Postgres proves that the token matches the preview, not that a person said OK. That rests on the tool texts,
  `destructiveHint` and Claude's own permission prompt, so nobody should set "always allow" on `approva_fattura`.

## Not in v1

Undoing a payment, rejecting, "non è un doppione", split and unsplit, creating a supplier, the utility-bill flag (no procedure sets it), paying
several invoices at once.
