#!/usr/bin/env bash
# Two-session tests for the invoice lock in app.automap_lines (migration 20261022131000). pgTAP
# runs in one session, so it cannot show these races; this script opens two real sessions on a
# scratch database built like scripts/test-db-native.sh (shims, migrations, seed) plus
# supabase/tests-native/races_fixture.sql. Each case gets a fresh copy of that database.
#   relink:   a reviewer moves invoice 2 to supplier B while supplier A's item propagates;
#             invoice 2's line must stay unmapped (invoice 1's line is mapped).
#   code:     a reviewer changes invoice 2's line code to ZZ-404 while MAN-1 propagates;
#             that line must stay unmapped.
#   deadlock: owner B holds invoice 2 and then maps its line while owner A maps invoice 1's line
#             (which propagates to invoice 2); neither may fail and both lines end up mapped.
# Approval (M5, supabase/migrations/20261022140500_approve_invoice.sql):
#   double-approve:       two approvals of invoice 3; the second waits, then fails with
#                         invoice_already_approved; one payable, two lots.
#   double-approve-nokey: the same for invoice 5, which has no duplicate key, so only the invoice row
#                         lock stands between the two approvals.
#   edit-then-approve:    a credit edit of line 3a is uncommitted while invoice 3 is approved; the
#                         approval waits and posts the edited line (1,5 kg, credited 7,01).
#   approve-then-edit:    an approval is uncommitted while the same credit edit arrives; the edit waits
#                         and fails with invoice_not_in_review; the lot stays 2 kg, credited 0.
#   crossed-items:        invoices 3 and 4 share items X and Y, named in opposite order. A third
#                         session holds Y; invoice 3's approval and then invoice 4's queue behind it.
#                         Both must commit (no deadlock: items are locked in id order), and
#                         last_price follows the invoice date, not the commit order.
# Lock order between approval/review and extraction (review fix, migration 20261022140700):
#   approve-vs-extraction:      the extraction of a copy (inv7) holds the duplicate advisory lock; the
#                               approval of the original (inv6) takes the invoice row and waits for that
#                               lock; the extraction then updates duplicate_of, which needs a KEY SHARE
#                               lock on the original's row. The approval's row lock must not conflict
#                               with it (FOR NO KEY UPDATE, not FOR UPDATE), or the two deadlock.
#   set-supplier-vs-extraction: the same cycle through review_set_supplier (lock_review_invoice, then
#                               app.recheck_duplicate's advisory lock).
# XML invoices (P2-7 S5, migration 20261204100400):
#   replace-vs-approve:         the replace tap (XML copy INVX of INV6) against the approval of INV6, in both orders:
#                               exactly one succeeds; the photo is approved (the replace fails with replace_not_allowed)
#                               or rejected (the approval fails) and the XML invoice is correspondingly a duplicate or in review.
# Duplicate override pair (review fix round 2, migration 20261022140800):
#   clear-vs-clear:             inv8 and inv9 warn of each other. The owner clears inv8 (session s1, parked
#                               before commit: it holds inv8 and, through the foreign key of the pair row,
#                               a KEY SHARE lock on inv9); a second owner clears inv9 meanwhile. The same
#                               pair is declared from both sides, so the second waits on the unique pair
#                               index until the first commits (a wait, not a cycle); neither is chosen as
#                               a deadlock victim, both commit, the pair is stored once.
# Duplicate pairs (review fix round 3, migration 20261022140900):
#   clear-repoint:              inv10 (X), inv11 (Y), inv12 (W) share a key; Y and W warn of X. The owner
#                               clears Y (parked before commit: it holds Y and KEY SHARE on X and on W, the
#                               re-pointed warning); a second owner clears W meanwhile and must not wait
#                               (lock_timeout 3 s): FOR NO KEY UPDATE does not conflict with KEY SHARE,
#                               FOR UPDATE would. Then Y and W warn of each other and X is free.
# Duplicate partner (review fix round 4, migration 20261022141000):
#   clear-same-partner:         inv13 (X), inv14 (Y), inv15 (W) share a key; Y and W warn of X. Two sessions
#                               clear Y against X (a double tap, a second tab, a retry). The first is parked
#                               before commit and holds Y's row; the second waits for it, then finds the pair
#                               declared and does nothing. One pair row; the pair (Y, W) is never declared,
#                               Y still warns of W and W stays blocked. Without the fix the second request
#                               declared whichever look-alike came first when it ran, i.e. W.
# Alerts (M6, migrations 20261022150100 and 20261022150200 to 20261022150300):
#   raise-twice:                two sessions raise the same alert (same tenant, kind, entity, business date) at
#                               once. The first is parked before commit; the second waits on the dedup index
#                               alert_dedup_uq, then returns the first's id with inserted = false. One alert.
#   ack-twice:                  the owner acknowledges the kitchen test alert and is parked before commit; the
#                               chef acknowledges it meanwhile and waits for the row lock (FOR UPDATE), then
#                               returns the owner's acknowledgement instead of overwriting it.
# Recipes (M7, migrations 20261023100300 to 20261023100600):
#   version-twice:      the owner saves version 2 of the stew from base 1 and is parked before commit; the chef
#                       saves from base 1 too and waits for the recipe-graph lock; after the first commits the
#                       chef gets version_conflict (not a silent overwrite). Exactly versions 1 and 2.
#   cycle-crossed:      session 1 saves a version of Sub A that uses Sub B (parked); session 2 saves a version
#                       of Sub B that uses Sub A and waits for the graph lock; it then finds the loop and fails
#                       with recipe_cycle. The stored graph has A -> B only.
#   import-vs-version:  the admin's import changes the stew's shelf life (parked); the chef's version from base 1
#                       waits, then gets version_conflict. Versions 1 and 2 only; version 2 is the import's.
#   confirm-then-import: the owner confirms Pepe's allergens {glutine, latte} (parked); the admin's ingredient
#                       import with {uova} waits for the row; after both commit Pepe has the import's list and
#                       is NOT confirmed (the confirmation of the older list is cleared).
# Payables (M9, migration 20261024100000):
#   pay-twice:          the owner marks the payable paid with date d1 and is parked before commit; the admin marks
#                       it paid with d2 meanwhile and waits for the row lock; after the first commits the admin gets
#                       payable_paid_locked (not a silent overwrite). One status_changed audit row; paid_on = d1.
#                       The payable (100,00, supplier A, on a fake invoice) is inserted by the case itself, not by
#                       races_fixture.sql, because the M5 case crossed-items counts every payable of the tenant.
# Payable reminders (M9, migration 20261024100300; the rule reads payables with `for share skip locked`):
#   pay-vs-rules:       the owner marks a payable due 2026-12-10 paid and is parked before commit (it holds the row);
#                       the hourly rules run at 2026-12-03 (D-7) in session 2: they must NOT wait, and raise no
#                       reminder for that payable. After the owner commits, a second run raises none either (paid).
#   pay-rollback:       the same, but the owner rolls back: the next run raises the payable_due_7d reminder (the
#                       payable was skipped, not lost: catch-up). job_run records every run as ok.
#                       Each case inserts its payable itself, like pay-twice.
# Price variance (M8, migrations 20261023110000 and 20261023110600; approve_invoice takes one advisory lock per
# ingredient after the supplier item locks and the recipe graph lock in SHARED mode before the variance check):
#   variance-twice:        two approvals (inv20 on item MZD-1, inv21 on item MZD-2: one ingredient, two items, so only
#                          the ingredient cost lock links them), both at 11,20 against a baseline of 10,00. The owner
#                          parks before commit; the admin waits for the lock, then its baseline includes the owner's
#                          row (10,40), so +7,7 % raises nothing. Exactly ONE price_variance alert (inv20's).
#   approve-vs-version:    the chef saves a version of plate P that adds veal and parks (it holds the graph lock); the
#                          owner approves inv22 (veal +11 %) and waits for the shared graph lock; the alert lists P
#                          with its new margin (the version had committed when the check ran).
#   version-after-approve: the owner approves inv23 (lamb +11 %) and parks after its shared graph lock; the chef's
#                          version of plate Q that adds lamb waits for the approval, then commits; the alert does not
#                          list Q, and Q has versions 1 and 2.
# Staff PIN login (M11, migrations 20261025100200 to 20261025100800; fixture: pin waiter W, devices D1 and D2, code C):
#   pin-same-user:    s1 pin_login_begin(D1, W) parks inside its transaction after the pending insert; s2
#                     pin_login_begin(D2, W) waits on the per-user lock; after s1 commits s2 answers
#                     attempt_in_progress. Exactly one pending attempt.
#   redeem-twice:     s1 redeems code C and parks after the row lock; s2 redeems C and waits; after s1 commits s2
#                     answers code_used. Exactly one device is created from C.
#   finish-vs-revoke: s1 pin_login_finish(success) on D1 parks after the device row lock; the owner's
#                     revoke_device(D1) waits on that row; after s1 commits the session, the revocation ends it:
#                     end_reason device_revoked.
#   pin_change_vs_old_pin_login (P2-1 A5, F13): 50 times, an old-PIN login of W on D1 (a pending attempt started before the change, finished as success by
#                     pin_login_finish) runs at the same time as the owner's PIN change (record_pin_change, then finish_pin_change(success), two transactions).
#                     Every one of the 50 sign-ins is either refused (stored as a failure) or its session is ended by the change: no open session of W is left,
#                     and no deadlock is reported.
# Raw stock (M12, migrations 20261026100400 and 20261026100500; every write takes the stock advisory lock of its
# ingredient, app.lock_ingredient_stock, before it reads a balance). Each case builds its own stock in its own
# database copy (a second location "Freezer", one ingredient, one lot of 2 kg at "Cella"), so the M5 cases that
# count lots globally are not touched:
#   fefo-same-lot:              the chef wastes 1,5 kg of the only lot and is parked before commit; the owner wastes
#                               1,5 kg too and waits for the stock lock. After both commit: the lot is 0, the unlotted
#                               bucket -1, the total -1, and exactly one negative_stock alert. (Without the lock both
#                               read 2 kg and the lot ends at -1: checked once with a mutated copy of the migrations.)
#   reverse-twice:              a waste is reversed by the chef (parked) and by the owner (waits for the stock lock);
#                               the owner gets already_reversed; one reversal operation, one reversal row.
#   reverse-vs-reverse:         a waste split over the lot and a shortfall row; two sessions reverse it through
#                               DIFFERENT rows; the second waits, then gets already_reversed; exactly two reversal rows
#                               (one operation); reversing the first reversal's row is movement_is_reversal.
#   transfer-vs-waste:          a transfer of the whole lot to Freezer is parked; a waste of 1 kg at Cella waits, then
#                               finds Cella empty: shortfall -1 and an alert; Freezer holds the 2 kg.
#   reverse-transfer-vs-consume: after a committed transfer to Freezer, a waste of 1,5 kg at Freezer is parked; the
#                               reversal of the transfer waits, then gets transfer_already_used; nothing is reversed.
# Counts (M13, migrations 20261027100200 and 20261027100700; count_record_lines takes the session row FOR SHARE then the
# stock lock, count_close and count_cancel take the session row FOR UPDATE then the stock locks). Each case builds its
# own stock: one critical ingredient with a lot of 5 kg at Cella (a second one for line-vs-line) and an open daily
# count at Cella, in its own database copy:
#   count-line-vs-waste:   the chef saves the line (counted 4,5; expected 5) and is parked; the owner wastes 1 kg and
#                          waits for the stock lock. After both commit expected_qty is 5; the close posts -0,5; the
#                          final total is 3,5 (the count and the waste each apply once).
#   waste-vs-count-line:   the owner's waste is parked; the chef's line save waits for the stock lock, then stores
#                          expected_qty 4 (the waste had committed). The close posts +0,5; the final total is 4,5.
#   close-vs-waste:        with the line entered (expected 5, counted 4,5), the close is parked holding the stock lock;
#                          a waste of 1 kg waits and lands on top. Final total 3,5; the count rows sum -0,5.
#   close-twice:           two closes; the second waits for the session row, then gets count_closed. One set of count
#                          rows and one count_session.closed audit event.
#   close-vs-line:         the close is parked; a line save waits for the session row (FOR SHARE against FOR UPDATE),
#                          then gets count_closed; the line keeps its earlier value.
#   line-vs-line:          two saves of different lines of one session at once (both FOR SHARE): the second must not
#                          wait for the first (lock_timeout 3 s); both commit.
#   invariants-vs-approve: an approve_invoice is parked after it inserted its lot and receipt; the nightly check in a
#                          second session does not wait and finds no drift (uncommitted rows are invisible, and the
#                          ledger checks are one statement); after the commit a second look finds none either.
# Batch production (M14, migrations 20261028100200 and 20261028100300; produce_batch takes the stock locks of all its
# inputs in one sorted call, then the batch lot lock for its lot code). Each case builds its own recipes, ingredients
# and lots in its own database copy:
#   produce-lot-seq:        the chef produces the beef-and-onion recipe using only beef and is parked before commit; the
#                           owner produces it using only onion. They share no stock lock, so the owner waits on the
#                           lot lock (an advisory lock) and, after the chef commits, numbers its batch -2 (the chef's
#                           is -1): two distinct lot codes. (Without the lot lock the owner reads no batch, numbers
#                           its batch -1 too and fails with 23505 on batch_lot_code_uq: checked once with a mutated
#                           copy of the migrations in which app.lock_batch_lot does nothing.)
#   produce-same-lot:       beef has one lot of 2 kg; the chef and the owner each produce with 1,5 kg of beef. The owner
#                           waits on the stock lock; afterwards the lot is 0, the unlotted bucket -1, the owner's batch
#                           has a lot slice of 0,5 and a shortfall slice of 1,0, one negative_stock alert, lot codes
#                           -1 and -2. (Without the stock lock both read 2 kg: checked with a mutated copy.)
#   produce-crossed-inputs: a third session holds the stock lock of the beef (the smaller id); the owner's production
#                           (inputs beef, onion) queues behind it, then the chef's (inputs onion, beef). When the holder
#                           lets go the owner takes the beef and then needs the onion. With locks taken in the order of
#                           the JSON the chef would already hold the onion and the two would deadlock; with one sorted
#                           call both commit and no deadlock is reported. (Checked with a mutated copy that locks in
#                           JSON order.)
# Batch actions (M15, migrations 20261029100200 to 20261029100400; adjust, discard and split take the batch row lock, a split
# then the lot lock, a staff-meal confirmation inserts its row first and lets the unique index serialise a twin). Each case
# builds the M14 fixture and one batch of 10 portions (a 1,7 kg production of the beef-only recipe) in its own copy:
#   discard-same-batch: the chef discards 6 and is parked before commit; the owner discards 6 too and waits on the
#                       batch row (a row lock, not an advisory lock); after the chef commits the owner gets
#                       portions_insufficient (it reads the remaining portions AFTER its lock, plan T2); 4 remain.
#   split-vs-discard:   the chef splits 4 and is parked; the owner discards 8 and waits on the parent row; after the
#                       commit the discard fails with portions_insufficient; the parent has 6 and the child 4.
#   split-lot-seq:      the chef splits the batch and is parked holding the lot lock; the owner produces the same recipe
#                       the same day and waits on that advisory lock (the two share no stock lock); after the commit the
#                       lot codes are -1 (made earlier), -2 (the split part) and -3; no deadlock.
#   staff-meal-twice:   the chef confirms the Ragù rule and is parked; the owner confirms it too and waits on the unique
#                       index staff_meal_confirmation_day_uq (not on an advisory lock); after the commit the owner gets
#                       23505 on that index (plan T1): one confirmation and one set of slices.
#   (M16) rules-concurrent-runs: see the comment above the case at the end of this file.
#   (M17) open-same-table, open-same-session, open-two-tables: see the comment above the cases at the end of this file.
#   (M18) edit-later-first, edit-earlier-first, add-vs-discard, add-then-discard, add-same-line, adds-no-wait: see the comment above
#   the cases at the end of this file.
#   (M19) fire-twice, fire-vs-edit, edit-vs-fire, fire-vs-discard, discard-vs-fire, void-vs-fire, fire-then-void, add-vs-fire,
#   fire-crossed, fire-vs-produce, fire-vs-produce-mid-fire: see the comment above the cases at the end of this file.
#   (M20) sync-same-op, sync-same-fire, sync-vs-online-edit, sync-fire-vs-online-fire: see the comment above the cases at the end of
#   this file.
#   (M21) add-vs-close, close-vs-add, fire-vs-close, close-table-twice, close-table-twice-other-number, covers-vs-close, day-close-twice: see the
#   comment above the cases at the end of this file.
#   (M22) rollup-twice, open-twice: see the comment above the cases at the end of this file.
#   (M19b) kitchen-mark-twice, kitchen-mark-last-two, kitchen-close-twice, kitchen-mark-vs-close, kitchen-void-vs-mark, kitchen-mark-vs-void,
#   kitchen-mark-vs-close-table, kitchen-mark-vs-fire-replay, kitchen-close-vs-close-table, kitchen-close-table-vs-close: see the comment above the cases at the end of this file.
#   (M25c) services-save, override-vs-close, close-vs-override: see the comment above the cases at the end of this file.
#   (merge ingredients) merge-vs-approve: see the comment above the case at the end of this file.
#   (reservations) resv_slot_limit, resv_accept_same_table, resv_seat_vs_close, resv_seat_vs_open_joined: see the comment above the cases at the end of this file.
# Opening stock (docs/plans/2026-11-18-opening-stock.md section 5 step 8; migration 20261206210400: post_opening_stock locks the location's
# draft rows FOR UPDATE, then the stock locks of its ingredients, and only then checks the cut-off and the date). Each case builds its own
# stock ingredient with no stock at Cella, an owner's draft line of 25 kg at 0,80 there, and (cases 2 and 3) a monthly count:
#   opening-double-confirm:  the owner confirms Cella's draft (request r1) and is parked; a second device confirms the same lines (request r2)
#                            and waits for the draft row locks; after the first commits the second finds the draft gone and gets
#                            opening_draft_changed. One operation, one movement; no deadlock.
#   opening-vs-count-close:  a monthly count of Cella is open with the ingredient entered (the draft was written before it started). The
#                            close is parked holding the stock lock; the owner's confirm waits for that lock, then finds the closed
#                            monthly count and gets opening_location_counted: no opening row. (Checked once with a mutated copy of the
#                            migrations in which the stock locks come after the cut-off check: the confirm no longer waits, reads the
#                            count as still open and answers opening_count_open, so two checks of this case fail.)
#   count-entry-vs-opening:  no count is open. The owner's confirm is parked after its cut-off check, holding the stock lock; the chef
#                            starts a monthly count (it commits), then enters the ingredient and waits for the stock lock; after the
#                            confirm commits, the line's expected_qty is 25 (the carico is in the snapshot, never counted twice).
# Comanda per uscita (docs/plans/2026-11-18-comanda-uscite.md section 5 step 6; migrations 20261206220200 and 20261206220300: call_uscita
# takes the session FOR SHARE, then the held lines of its uscita FOR UPDATE in id order, as fire and void do). The M19 fixture (S1, the stew
# lines L1 and L2) with L1 in the 2nd uscita (L2 in the 1st), both sent with hold, so L1 is held:
#   call-vs-not-prepared: W1 voids L1 not_prepared and is parked; W2 calls the 2nd and waits on L1's row; after the void commits the call
#                         answers nothing_waiting (no row). In the other order (the call parked, the void waiting) the void answers
#                         uscita_called (no reversal). Never both writes. (Checked once with a mutated copy of the migrations without the
#                         held-lines FOR UPDATE of call_uscita: the call no longer waits, both writes commit and the case fails.)
#   two-calls:            W1 calls the 2nd and is parked; W2 calls it too and waits on L1's row; after the commit W2 answers already_called.
#                         One row, no deadlock.
#   fire-hold-vs-call:    L3 is a 2nd-uscita draft. A fire of L3 with hold and a call of the 2nd, each parked in turn (neither waits:
#                         the call's FOR UPDATE skips L3, a draft in its snapshot), commit in both orders: L3 is not held afterwards,
#                         and its ticket instant is called_at when the call commits first, fired_at when the fire does.
#   backfill-lock:        (step 8, T3) the M5 backfill runs and is parked holding its EXCLUSIVE lock on order_line and uscita_call: a plain
#                         read of order_line answers at once, a SELECT ... FOR SHARE of it waits until the backfill commits.
# The order of the two sessions is fixed by race.gate and pg_stat_activity, not by sleeps.
# Needs only plain Postgres 16+ (no pgTAP). Uses the standard PGHOST/PGPORT/PGUSER variables.
# MIGRATIONS_DIR overrides the migrations folder (used to check that the cases fail without the fix).
#   PGHOST=/tmp PGPORT=5432 PGUSER=postgres scripts/test-db-races.sh
set -euo pipefail
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
MIGRATIONS_DIR=${MIGRATIONS_DIR:-$ROOT/supabase/migrations}
TEMPLATE=${TEST_DB_NAME:-osteria_race}_tpl
PSQL=(psql -X -v ON_ERROR_STOP=1 -q)
WORK=$(mktemp -d)
DB=
cleanup() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    # On a timeout or error: show what the sessions printed, stop any parked one, drop the copies.
    cat "$WORK"/*.out >&2 2>/dev/null || true
    jobs -p | xargs -r kill 2>/dev/null || true
    for db in "$DB" "$TEMPLATE"; do
      [ -n "$db" ] && psql -X -q -d postgres -c "drop database if exists $db with (force)" >/dev/null 2>&1
    done
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

INV1=00000000-0000-4000-8000-000000000001
INV2=00000000-0000-4000-8000-000000000002
INV3=00000000-0000-4000-8000-000000000003
INV4=00000000-0000-4000-8000-000000000004
INV5=00000000-0000-4000-8000-000000000005
INV6=00000000-0000-4000-8000-000000000006
INV7=00000000-0000-4000-8000-000000000007
INVX=e7000000-0000-4000-8000-000000000016
INV8=00000000-0000-4000-8000-000000000008
INV9=00000000-0000-4000-8000-000000000009
INV10=00000000-0000-4000-8000-000000000010
INV11=00000000-0000-4000-8000-000000000011
INV12=00000000-0000-4000-8000-000000000012
INV13=00000000-0000-4000-8000-000000000013
INV14=00000000-0000-4000-8000-000000000014
INV15=00000000-0000-4000-8000-000000000015
ALERT_K=a1e00000-0000-4000-8000-0000000000a1
TENANT_A=11111111-1111-4111-8111-111111111111
OWNER_USER=a1000000-0000-4000-8000-00000000000a
CHEF_USER=c1000000-0000-4000-8000-00000000000c
SUPPLIER_A=5a000000-0000-4000-8000-00000000005a
L3A=a2000000-0000-4000-8000-0000000003a1
ITEM_Y=59000000-0000-4000-8000-000000000059
L1=a2000000-0000-4000-8000-000000000001
L2=a2000000-0000-4000-8000-000000000002
ITEM=54000000-0000-4000-8000-000000000054
SUPPLIER_B=5b000000-0000-4000-8000-00000000005b
ING='{"ingredient_id":"1a000000-0000-4000-8000-00000000001a"}'
STEW=ec000000-0000-4000-8000-000000000e01
SUBA=ec000000-0000-4000-8000-000000000e0a
SUBB=ec000000-0000-4000-8000-000000000e0b
PAY1=90000000-0000-4000-8000-000000000001
PEPE=1e000000-0000-4000-8000-00000000001e
BEEF=1a000000-0000-4000-8000-00000000001a
SEDANO=1d000000-0000-4000-8000-00000000001d
PRICE_ALERTS="select count(*) from public.alert where kind = 'price_variance'"
PLATE_P=ec000000-0000-4000-8000-000000000e11
PLATE_Q=ec000000-0000-4000-8000-000000000e12
VEAL_D=1f000000-0000-4000-8000-000000000b02
LAMB_D=1f000000-0000-4000-8000-000000000b03
OWNER="set local role authenticated;
select set_config('request.jwt.claims', json_build_object('sub', 'a0000000-0000-4000-8000-00000000000a',
  'role', 'authenticated', 'tenant_id', '11111111-1111-4111-8111-111111111111',
  'app_role', 'owner')::text, true);"
CHEF="set local role authenticated;
select set_config('request.jwt.claims', json_build_object('sub', 'c0000000-0000-4000-8000-00000000000c',
  'role', 'authenticated', 'tenant_id', '11111111-1111-4111-8111-111111111111',
  'app_role', 'chef')::text, true);"
ADMIN="set local role authenticated;
select set_config('request.jwt.claims', json_build_object('sub', 'f0000000-0000-4000-8000-00000000000f',
  'role', 'authenticated', 'tenant_id', '11111111-1111-4111-8111-111111111111',
  'app_role', 'admin', 'aal', 'aal2')::text, true);"
# Keeps the transaction open until the script opens the gate.
WAIT_GATE="do \$\$ begin
  while not exists (select 1 from race.gate) loop perform pg_sleep(0.02); end loop;
end \$\$;"

"${PSQL[@]}" -d postgres -c "drop database if exists $TEMPLATE" -c "create database $TEMPLATE" \
  -c "alter database $TEMPLATE set search_path = \"\$user\", public, extensions" >/dev/null
for shim in auth_shim storage_shim platform_shim; do
  "${PSQL[@]}" -d "$TEMPLATE" -f "$ROOT/supabase/tests-native/$shim.sql" >/dev/null
done
for migration in "$MIGRATIONS_DIR"/*.sql; do
  "${PSQL[@]}" -d "$TEMPLATE" -f "$migration" >/dev/null
done
"${PSQL[@]}" -d "$TEMPLATE" -f "$ROOT/supabase/seed.sql" >/dev/null
"${PSQL[@]}" -d "$TEMPLATE" -f "$ROOT/supabase/tests-native/races_fixture.sql" >/dev/null

failures=0
fresh_db() {
  DB=${TEMPLATE%_tpl}_$1
  "${PSQL[@]}" -d postgres -c "drop database if exists $DB" -c "create database $DB template $TEMPLATE" >/dev/null
}
drop_db() { "${PSQL[@]}" -d postgres -c "drop database if exists $DB" >/dev/null; }
query() { psql -X -At -d "$DB" -c "$1"; }

# wait_until <sql returning a row when ready> [pid that may exit instead]
wait_until() {
  for _ in $(seq 1 500); do
    [ -n "$(query "$1")" ] && return 0
    if [ -n "${2:-}" ] && ! kill -0 "$2" 2>/dev/null; then return 0; fi
    sleep 0.02
  done
  echo "timed out waiting for: $1" >&2
  return 1
}
# Session $1 is inside its transaction and parked on the gate (or has already exited with an error,
# which the exit-code checks then report).
parked() { wait_until "select 1 from pg_stat_activity where datname = '$DB' and application_name = '$1' and wait_event = 'PgSleep'" "$2"; }
# Session $1 has finished, or is waiting for a lock (it may be waiting for the parked session).
finished_or_blocked() {
  wait_until "select 1 from pg_stat_activity where datname = '$DB' and application_name = '$1' and wait_event_type = 'Lock'" "$2"
}
check() { # check <name> <actual> <expected>
  if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "not ok - $1 (got '$2', expected '$3')"; failures=$((failures + 1)); fi
}
# Runs the reviewer's action in session s1, parked before commit, then propagation in session s2.
propagate_during() {
  PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER $1 $WAIT_GATE commit;" \
    >"$WORK/s1.out" 2>&1 &
  local s1=$!
  parked s1 "$s1"
  PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "select app.propagate_mapping('$ITEM');" \
    >"$WORK/s2.out" 2>&1 &
  local s2=$!
  finished_or_blocked s2 "$s2"
  query "insert into race.gate values (true)" >/dev/null
  local rc1=0 rc2=0
  wait "$s1" || rc1=$?
  wait "$s2" || rc2=$?
  [ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
  check "$CASE: the reviewer's transaction commits" "$rc1" 0
  check "$CASE: propagation commits" "$rc2" 0
}

CASE=relink
fresh_db relink
propagate_during "select public.review_set_supplier('$INV2', '$SUPPLIER_B', null);"
check "relink: invoice 2 has supplier B" "$(query "select supplier_id from public.invoice where id = '$INV2'")" "$SUPPLIER_B"
check "relink: invoice 2's line is not mapped to supplier A's item" \
  "$(query "select coalesce(supplier_item_id::text, 'unmapped') from public.invoice_line where id = '$L2'")" unmapped
check "relink: propagation still mapped invoice 1's line" \
  "$(query "select supplier_item_id from public.invoice_line where id = '$L1'")" "$ITEM"
drop_db

CASE=code
fresh_db code
propagate_during "select public.review_update_line('$INV2', '$L2', '{\"supplier_code\":\"ZZ-404\"}');"
check "code: invoice 2's line has code ZZ-404" "$(query "select supplier_code from public.invoice_line where id = '$L2'")" ZZ-404
check "code: and is not mapped to the MAN-1 item" \
  "$(query "select coalesce(supplier_item_id::text, 'unmapped') from public.invoice_line where id = '$L2'")" unmapped
check "code: propagation still mapped invoice 1's line" \
  "$(query "select supplier_item_id from public.invoice_line where id = '$L1'")" "$ITEM"
drop_db

CASE=deadlock
fresh_db deadlock
# Owner B: takes invoice 2 (a "line checked" action), parks, then maps invoice 2's line.
PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER
  select public.review_update_line('$INV2', '$L2', '{\"reviewed\":true}');
  $WAIT_GATE
  select public.review_update_line('$INV2', '$L2', '$ING');
  commit;" >"$WORK/s1.out" 2>&1 &
b=$!
parked s1 "$b"
# Owner A: maps invoice 1's line, which takes the item and propagates to invoice 2.
PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER
  select public.review_update_line('$INV1', '$L1', '$ING');
  commit;" >"$WORK/s2.out" 2>&1 &
a=$!
finished_or_blocked s2 "$a"
query "insert into race.gate values (true)" >/dev/null
rc_b=0 rc_a=0
wait "$b" || rc_b=$?
wait "$a" || rc_a=$?
check "deadlock: owner A's mapping commits" "$rc_a" 0
check "deadlock: owner B's mapping commits" "$rc_b" 0
[ "$rc_a$rc_b" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "deadlock: both lines are mapped" \
  "$(query "select count(*) from public.invoice_line where id in ('$L1', '$L2') and ingredient_id is not null")" 2
drop_db

# Session s1 runs $1 inside a transaction and parks before commit; session s2 then runs $2 in its own
# transaction; once s2 is waiting for a lock (or has finished) the gate opens. Sets rc1 and rc2.
two_sessions() {
  PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER $1 $WAIT_GATE commit;" \
    >"$WORK/s1.out" 2>&1 &
  local s1=$!
  parked s1 "$s1"
  PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER $2 commit;" \
    >"$WORK/s2.out" 2>&1 &
  local s2=$!
  finished_or_blocked s2 "$s2"
  query "insert into race.gate values (true)" >/dev/null
  rc1=0 rc2=0
  wait "$s1" || rc1=$?
  wait "$s2" || rc2=$?
}
# Like two_sessions, but as the migration owner (no role switch): for app.* functions no API role can run.
two_sessions_plain() {
  PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $1 $WAIT_GATE commit;" >"$WORK/s1.out" 2>&1 &
  local s1=$!
  parked s1 "$s1"
  PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $2 commit;" >"$WORK/s2.out" 2>&1 &
  local s2=$!
  finished_or_blocked s2 "$s2"
  query "insert into race.gate values (true)" >/dev/null
  rc1=0 rc2=0
  wait "$s1" || rc1=$?
  wait "$s2" || rc2=$?
}
failed_with() { # failed_with <file> <text>: the session exited with an error that names <text>
  if grep -q "$2" "$1"; then echo yes; else echo no; fi
}
approved_counts() { # approved_counts <invoice>: payables/lots/movements/prices of the invoice
  query "select (select count(*) from public.payable where invoice_id = '$1') || '/'
      || (select count(*) from public.raw_lot r join public.invoice_line l on l.id = r.invoice_line_id
           where l.invoice_id = '$1') || '/'
      || (select count(*) from public.stock_movement m join public.invoice_line l on l.id = m.ref_id
           where l.invoice_id = '$1') || '/'
      || (select count(*) from public.price_history p join public.invoice_line l on l.id = p.invoice_line_id
           where l.invoice_id = '$1')"
}
approve() { echo "select public.approve_invoice('$1');"; }
credit_edit() { echo "select public.review_update_line('$INV3', '$L3A', '{\"credit_qty\":0.5}');"; }

CASE=double-approve
fresh_db double_approve
two_sessions "$(approve $INV3)" "$(approve $INV3)"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "double-approve: the first approval commits" "$rc1" 0
check "double-approve: the second approval fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "double-approve: with invoice_already_approved" "$(failed_with "$WORK/s2.out" invoice_already_approved)" yes
check "double-approve: one payable, two lots, two movements, two prices (AT5)" "$(approved_counts $INV3)" 1/2/2/2
check "double-approve: one audit row" \
  "$(query "select count(*) from public.audit_event where entity_id = '$INV3'")" 1
drop_db

CASE=double-approve-nokey
fresh_db double_approve_nokey
two_sessions "$(approve $INV5)" "$(approve $INV5)"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "double-approve-nokey: the first approval commits" "$rc1" 0
check "double-approve-nokey: the second approval fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "double-approve-nokey: with invoice_already_approved" "$(failed_with "$WORK/s2.out" invoice_already_approved)" yes
check "double-approve-nokey: one payable, one lot, one movement, one price" "$(approved_counts $INV5)" 1/1/1/1
drop_db

CASE=edit-then-approve
fresh_db edit_then_approve
two_sessions "$(credit_edit)" "$(approve $INV3)"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "edit-then-approve: the edit commits" "$rc1" 0
check "edit-then-approve: the approval commits" "$rc2" 0
check "edit-then-approve: the lot of line 3a is 1,5 kg (the edited line)" \
  "$(query "select qty_received from public.raw_lot where invoice_line_id = '$L3A'")" 1.5000
check "edit-then-approve: the credited value is 7,01" \
  "$(query "select credited_amount from public.payable where invoice_id = '$INV3'")" 7.01
drop_db

CASE=approve-then-edit
fresh_db approve_then_edit
two_sessions "$(approve $INV3)" "$(credit_edit)"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "approve-then-edit: the approval commits" "$rc1" 0
check "approve-then-edit: the edit fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "approve-then-edit: with invoice_not_in_review" "$(failed_with "$WORK/s2.out" invoice_not_in_review)" yes
check "approve-then-edit: the lot of line 3a is 2 kg" \
  "$(query "select qty_received from public.raw_lot where invoice_line_id = '$L3A'")" 2.0000
check "approve-then-edit: the credited value is 0" \
  "$(query "select credited_amount from public.payable where invoice_id = '$INV3'")" 0.00
check "approve-then-edit: the line itself still has no credit" \
  "$(query "select credit_qty from public.invoice_line where id = '$L3A'")" 0.0000
drop_db

CASE=crossed-items
fresh_db crossed_items
# h holds item Y, so the first approval (invoice 3, which names Y first) waits for it while holding X
# when items are locked in id order, and holds nothing when they are locked in line order; invoice 4
# (X first) queues behind it. Without a lock order that is a deadlock as soon as h lets go.
PGAPPNAME=h psql -X -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "begin; select 1 from public.supplier_item where id = '$ITEM_Y' for update; $WAIT_GATE commit;" \
  >"$WORK/h.out" 2>&1 &
h=$!
parked h "$h"
PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER $(approve $INV3) commit;" \
  >"$WORK/s1.out" 2>&1 &
s1=$!
finished_or_blocked s1 "$s1"
PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER $(approve $INV4) commit;" \
  >"$WORK/s2.out" 2>&1 &
s2=$!
finished_or_blocked s2 "$s2"
query "insert into race.gate values (true)" >/dev/null
rc_h=0 rc1=0 rc2=0
wait "$h" || rc_h=$?
wait "$s1" || rc1=$?
wait "$s2" || rc2=$?
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "crossed-items: the item holder commits" "$rc_h" 0
check "crossed-items: invoice 3's approval commits" "$rc1" 0
check "crossed-items: invoice 4's approval commits (no deadlock)" "$rc2" 0
check "crossed-items: two payables and four lots" \
  "$(query "select (select count(*) from public.payable) || '/' || (select count(*) from public.raw_lot)")" 2/4
check "crossed-items: X's last_price is invoice 3's (later invoice date), not invoice 4's" \
  "$(query "select last_price from public.supplier_item where supplier_code = 'VIT-1'")" 10.0000
check "crossed-items: Y's last_price is invoice 3's too" \
  "$(query "select last_price from public.supplier_item where supplier_code = 'SED-1'")" 12.7500
drop_db

# Session h plays the extraction of inv7 (a copy of inv6): it takes the duplicate advisory lock first and
# parks; session s1 then runs $1 on inv6 as the owner and waits for that lock; once it is waiting the gate
# opens and h runs the real extraction_complete, whose update of duplicate_of needs a KEY SHARE lock on
# inv6's row. Sets rc_h and rc1.
extraction_race() {
  local lock="select pg_advisory_xact_lock(app.invoice_dup_lock_key('11111111-1111-4111-8111-111111111111',
    'IT12345678903', 'Fornitore Demo Srl', 'FT 6', '2026-09-29'));"
  local result='{"header":{"supplier_vat":"IT12345678903","supplier_name":"Fornitore Demo Srl","number_raw":"FT 6","invoice_date":"2026-09-29","due_date":"2026-10-31","net_total":10,"vat_total":1,"gross_total":11},"lines":[],"gate_flags":[],"totals_diff":0,"field_confidence":{},"extraction_json":{}}'
  PGAPPNAME=h psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $lock $WAIT_GATE
    select public.extraction_complete('$INV7', '7c000000-0000-4000-8000-00000000007c', '$result'::jsonb, 'test-model');
    commit;" >"$WORK/h.out" 2>&1 &
  local h=$!
  parked h "$h"
  PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER $1 commit;" >"$WORK/s1.out" 2>&1 &
  local s1=$!
  finished_or_blocked s1 "$s1"
  query "insert into race.gate values (true)" >/dev/null
  rc_h=0 rc1=0
  wait "$h" || rc_h=$?
  wait "$s1" || rc1=$?
  [ "$rc_h$rc1" = 00 ] || cat "$WORK/h.out" "$WORK/s1.out" >&2
}
no_deadlock() { # no_deadlock: neither session was chosen as the deadlock victim
  if grep -qi "deadlock detected" "$WORK/h.out" "$WORK/s1.out"; then echo no; else echo yes; fi
}

CASE=approve-vs-extraction
fresh_db approve_vs_extraction
extraction_race "$(approve $INV6)"
check "approve-vs-extraction: no deadlock" "$(no_deadlock)" yes
check "approve-vs-extraction: the extraction commits" "$rc_h" 0
check "approve-vs-extraction: the approval commits" "$rc1" 0
check "approve-vs-extraction: the original is approved" \
  "$(query "select status from public.invoice where id = '$INV6'")" approved
check "approve-vs-extraction: the copy is a duplicate of it" \
  "$(query "select status || ' ' || duplicate_of from public.invoice where id = '$INV7'")" "duplicate $INV6"
drop_db

CASE=set-supplier-vs-extraction
fresh_db set_supplier_vs_extraction
extraction_race "select public.review_set_supplier('$INV6', '$SUPPLIER_A', null);"
check "set-supplier-vs-extraction: no deadlock" "$(no_deadlock)" yes
check "set-supplier-vs-extraction: the extraction commits" "$rc_h" 0
check "set-supplier-vs-extraction: the supplier change commits" "$rc1" 0
check "set-supplier-vs-extraction: the original stays in review" \
  "$(query "select status from public.invoice where id = '$INV6'")" review
check "set-supplier-vs-extraction: the copy is a duplicate of it" \
  "$(query "select status || ' ' || duplicate_of from public.invoice where id = '$INV7'")" "duplicate $INV6"
drop_db

CASE=replace-vs-approve
# P2-7 S5 (migration 20261204100400): invoice INVX is the XML copy (a duplicate) of INV6, which is in review. The replace tap and the approval of INV6 compete for INV6's row
# (both take FOR NO KEY UPDATE, the replace in id order after checking the status), so exactly one of them succeeds, in either order: never an approved photo and a reviewable XML invoice.
fresh_db replace_vs_approve_first
two_sessions "$(approve $INV6)" "select public.review_replace_with_xml('$INVX', '$INV6');"
check "replace-vs-approve: the approval (first) commits" "$rc1" 0
check "replace-vs-approve: the replace (second) fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "replace-vs-approve: with replace_not_allowed" "$(failed_with "$WORK/s2.out" replace_not_allowed)" yes
check "replace-vs-approve: the photo is approved" "$(query "select status from public.invoice where id = '$INV6'")" approved
check "replace-vs-approve: the XML invoice is still a duplicate of it" \
  "$(query "select status || ' ' || duplicate_of from public.invoice where id = '$INVX'")" "duplicate $INV6"
drop_db
fresh_db replace_vs_approve_second
two_sessions "select public.review_replace_with_xml('$INVX', '$INV6');" "$(approve $INV6)"
check "replace-vs-approve: the replace (first) commits" "$rc1" 0
check "replace-vs-approve: the approval (second) fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "replace-vs-approve: the photo is rejected" "$(query "select status from public.invoice where id = '$INV6'")" rejected
check "replace-vs-approve: the XML invoice is in review" "$(query "select status from public.invoice where id = '$INVX'")" review
check "replace-vs-approve: nothing was posted for the photo" "$(approved_counts $INV6)" "0/0/0/0"
drop_db

CASE=clear-vs-clear
fresh_db clear_vs_clear
two_sessions "select public.review_clear_duplicate('$INV8', '$INV9');" "select public.review_clear_duplicate('$INV9', '$INV8');"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "clear-vs-clear: no deadlock" "$(no_deadlock)" yes
check "clear-vs-clear: the first clear commits" "$rc1" 0
check "clear-vs-clear: the second clear commits (after waiting for the pair the first declared)" "$rc2" 0
check "clear-vs-clear: each is cleared against the other" \
  "$(query "select string_agg(right(id::text, 1) || '>' || right(duplicate_override_of::text, 1), ' ' order by id)
              from public.invoice where id in ('$INV8', '$INV9')")" "8>9 9>8"
check "clear-vs-clear: both are in review, with no warning left" \
  "$(query "select count(*) from public.invoice where id in ('$INV8', '$INV9') and status = 'review' and duplicate_warning_of is null")" 2
check "clear-vs-clear: the pair is stored once" "$(query "select count(*) from public.invoice_duplicate_decision")" 1
drop_db

CASE=clear-repoint
fresh_db clear_repoint
# Y (inv11) is cleared against X and parked: it holds its own row, KEY SHARE on X and on W (the re-pointed
# warning). The owner clearing W (inv12) meanwhile needs its own row (FOR NO KEY UPDATE, which does not
# conflict with that KEY SHARE; FOR UPDATE would) and must not wait (lock_timeout 3 s makes a wait a failure).
PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "begin; $OWNER select public.review_clear_duplicate('$INV11', '$INV10'); $WAIT_GATE commit;" >"$WORK/s1.out" 2>&1 &
s1=$!
parked s1 "$s1"
rc2=0
PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "begin; set local lock_timeout = '3s'; $OWNER select public.review_clear_duplicate('$INV12', '$INV10'); commit;" \
  >"$WORK/s2.out" 2>&1 || rc2=$?
query "insert into race.gate values (true)" >/dev/null
rc1=0
wait "$s1" || rc1=$?
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "clear-repoint: the second clear does not wait for the first" "$rc2" 0
check "clear-repoint: the first clear commits" "$rc1" 0
check "clear-repoint: each warns of the other (the pair Y/W is still to confirm)" \
  "$(query "select string_agg(right(id::text, 2) || '>' || right(duplicate_warning_of::text, 2), ' ' order by id)
              from public.invoice where id in ('$INV11', '$INV12')")" "11>12 12>11"
check "clear-repoint: both pairs against X are stored" \
  "$(query "select count(*) from public.invoice_duplicate_decision where other_id = '$INV10'")" 2
check "clear-repoint: X is free, Y and W are not" \
  "$(query "select string_agg(right(i.id::text, 2) || '=' || (app.undeclared_look_alike(i.id) is not null)::text, ' ' order by i.id)
              from public.invoice i where i.id in ('$INV10', '$INV11', '$INV12')")" "10=false 11=true 12=true"
drop_db

CASE=clear-same-partner
fresh_db clear_same_partner
two_sessions "select public.review_clear_duplicate('$INV14', '$INV13');" "select public.review_clear_duplicate('$INV14', '$INV13');"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "clear-same-partner: the first clear commits" "$rc1" 0
check "clear-same-partner: the second clear commits, as a no-op" "$rc2" 0
check "clear-same-partner: one pair row, Y against X"   "$(query "select count(*) || ' ' || coalesce(min(right(other_id::text, 2)), '-') from public.invoice_duplicate_decision where invoice_id = '$INV14'")" "1 13"
check "clear-same-partner: Y is never declared against W"   "$(query "select count(*) from public.invoice_duplicate_decision where '$INV15' in (invoice_id, other_id)")" 0
check "clear-same-partner: one audit row for Y"   "$(query "select count(*) from public.audit_event where entity_id = '$INV14'")" 1
check "clear-same-partner: Y still warns of W, and W is still blocked"   "$(query "select right(duplicate_warning_of::text, 2) || ' ' || (app.undeclared_look_alike('$INV15') is not null)::text
              from public.invoice where id = '$INV14'")" "15 true"
drop_db

CASE=raise-twice
fresh_db raise_twice
two_sessions_plain "insert into race.result select 's1', alert_id || '|' || inserted from app.raise_alert('$TENANT_A', 'test_alert', 'tenant', '$TENANT_A', '{}');" \
  "insert into race.result select 's2', alert_id || '|' || inserted from app.raise_alert('$TENANT_A', 'test_alert', 'tenant', '$TENANT_A', '{}');"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "raise-twice: both sessions commit" "$rc1$rc2" 00
check "raise-twice: exactly one alert (AT1)" \
  "$(query "select count(*) from public.alert where kind = 'test_alert' and entity_id = '$TENANT_A'")" 1
check "raise-twice: the first inserted it" \
  "$(query "select split_part(value, '|', 2) from race.result where label = 's1'")" true
check "raise-twice: the second inserted nothing" \
  "$(query "select split_part(value, '|', 2) from race.result where label = 's2'")" false
check "raise-twice: and got the first's id" \
  "$(query "select (select split_part(value, '|', 1) from race.result where label = 's2')
              = (select id::text from public.alert where kind = 'test_alert')")" t
drop_db

CASE=ack-twice
fresh_db ack_twice
PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "begin; $OWNER insert into race.result select 'owner', public.acknowledge_alert('$ALERT_K')::text; $WAIT_GATE commit;" \
  >"$WORK/s1.out" 2>&1 &
s1=$!
parked s1 "$s1"
PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "begin; $CHEF insert into race.result select 'chef', public.acknowledge_alert('$ALERT_K')::text; commit;" \
  >"$WORK/s2.out" 2>&1 &
s2=$!
finished_or_blocked s2 "$s2"
query "insert into race.gate values (true)" >/dev/null
rc1=0 rc2=0
wait "$s1" || rc1=$?
wait "$s2" || rc2=$?
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "ack-twice: the owner's acknowledgement commits" "$rc1" 0
check "ack-twice: the chef's call commits, as a no-op" "$rc2" 0
check "ack-twice: the alert was acknowledged by the owner (AT4)" \
  "$(query "select acknowledged_by from public.alert where id = '$ALERT_K'")" "$OWNER_USER"
check "ack-twice: the chef's call returned the owner's acknowledgement" \
  "$(query "select (select value::jsonb ->> 'acknowledgedBy' from race.result where label = 'chef')
              = (select value::jsonb ->> 'acknowledgedBy' from race.result where label = 'owner')")" t
check "ack-twice: with the same time" \
  "$(query "select (select value::jsonb ->> 'acknowledgedAt' from race.result where label = 'chef')
              = (select value::jsonb ->> 'acknowledgedAt' from race.result where label = 'owner')")" t
drop_db


# Session s1 runs $2 as role prefix $1 and parks before commit; session s2 then runs $4 as role prefix $3;
# once s2 is waiting for a lock (or has finished) the gate opens. Sets rc1 and rc2.
two_sessions_as() {
  PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $1 $2 $WAIT_GATE commit;" >"$WORK/s1.out" 2>&1 &
  local s1=$!
  parked s1 "$s1"
  PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $3 $4 commit;" >"$WORK/s2.out" 2>&1 &
  local s2=$!
  finished_or_blocked s2 "$s2"
  # 1 when s2 is waiting for a lock now (held by the parked s1), 0 when it has already finished.
  s2_blocked=$(query "select count(*) from pg_stat_activity where datname = '$DB' and application_name = 's2' and wait_event_type = 'Lock'")
  # 1 when what s2 waits for is an advisory lock (M12: the stock lock), not a row or a unique-index conflict.
  s2_advisory=$(query "select count(*) from pg_locks l join pg_stat_activity a on a.pid = l.pid where a.datname = '$DB' and a.application_name = 's2' and l.locktype = 'advisory' and not l.granted")
  query "insert into race.gate values (true)" >/dev/null
  rc1=0 rc2=0
  wait "$s1" || rc1=$?
  wait "$s2" || rc2=$?
}
stew_body() { # stew_body <shelf life hours>
  echo "{\"name\":\"Spezzatino (demo)\",\"outputQty\":6,\"outputUnit\":\"kg\",\"portionsPerBatch\":30,\"shelfLifeHours\":$1,\"prepTimeMin\":180,\"minPortions\":5,\"targetPortions\":30,\"lines\":[{\"ingredientId\":\"$BEEF\",\"qty\":5,\"unit\":\"kg\"}]}"
}
stew_version() { echo "select public.create_recipe_version('$STEW', 1, '$(stew_body "$1")'::jsonb);"; }
stew_versions() { query "select string_agg(version::text || ':' || shelf_life_hours, ',' order by version) from public.recipe where recipe_key = '$STEW'"; }
sub_body() { # sub_body <name> <the other sub's key>
  echo "{\"name\":\"$1\",\"outputQty\":1,\"outputUnit\":\"kg\",\"lines\":[{\"ingredientId\":\"$SEDANO\",\"qty\":1,\"unit\":\"kg\"},{\"recipeKey\":\"$2\",\"qty\":0.5,\"unit\":\"kg\"}]}"
}

CASE=version-twice
fresh_db version_twice
two_sessions_as "$OWNER" "$(stew_version 48)" "$CHEF" "$(stew_version 24)"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "version-twice: the owner's version commits" "$rc1" 0
check "version-twice: the chef's version from the same base fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "version-twice: with version_conflict" "$(failed_with "$WORK/s2.out" version_conflict)" yes
check "version-twice: exactly versions 1 and 2, and version 2 is the owner's (AT1)" "$(stew_versions)" "1:72,2:48"
check "version-twice: the key points at version 2" "$(query "select current_version from public.recipe_key where id = '$STEW'")" 2
drop_db

CASE=cycle-crossed
fresh_db cycle_crossed
two_sessions_as "$OWNER" "select public.create_recipe_version('$SUBA', 1, '$(sub_body 'Sub A (demo)' $SUBB)'::jsonb);" \
  "$OWNER" "select public.create_recipe_version('$SUBB', 1, '$(sub_body 'Sub B (demo)' $SUBA)'::jsonb);"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "cycle-crossed: A -> B commits" "$rc1" 0
check "cycle-crossed: B -> A fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "cycle-crossed: with recipe_cycle (AT2)" "$(failed_with "$WORK/s2.out" recipe_cycle)" yes
check "cycle-crossed: the stored graph has A -> B only" \
  "$(query "select string_agg(right(r.recipe_key::text, 1) || '>' || right(l.sub_recipe_key::text, 1), ' ') from public.recipe_line l join public.recipe r on r.id = l.recipe_id join public.recipe_key k on k.id = r.recipe_key and k.current_version = r.version where l.sub_recipe_key is not null")" "a>b"
check "cycle-crossed: B stays at version 1" "$(query "select current_version from public.recipe_key where id = '$SUBB'")" 1
drop_db

CASE=import-vs-version
fresh_db import_vs_version
IMPORT_ROW="[{\"name\":\"Spezzatino (demo)\",\"type\":\"batch\",\"outputQty\":6,\"outputUnit\":\"kg\",\"portionsPerBatch\":30,\"shelfLifeHours\":48,\"prepTimeMin\":180,\"minPortions\":5,\"targetPortions\":30,\"lines\":[{\"ingredient\":\"Manzo\",\"qty\":5,\"unit\":\"kg\"}]}]"
two_sessions_as "$ADMIN" "select public.import_recipes('$IMPORT_ROW'::jsonb, false);" "$CHEF" "$(stew_version 24)"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "import-vs-version: the import commits" "$rc1" 0
check "import-vs-version: the chef's version from base 1 fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "import-vs-version: with version_conflict" "$(failed_with "$WORK/s2.out" version_conflict)" yes
check "import-vs-version: versions 1 and 2 only, version 2 is the import's (AT1)" "$(stew_versions)" "1:72,2:48"
drop_db

CASE=confirm-then-import
fresh_db confirm_then_import
two_sessions_as "$OWNER" "select public.confirm_ingredient_allergens('$PEPE', '{glutine,latte}');" \
  "$ADMIN" "select public.import_ingredients('[{\"row\":2,\"name\":\"Pepe (demo)\",\"base_unit\":\"kg\",\"allergens\":[\"uova\"]}]'::jsonb);"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "confirm-then-import: the confirmation commits" "$rc1" 0
check "confirm-then-import: the import commits after waiting for the row" "$rc2" 0
check "confirm-then-import: Pepe has the import's list" "$(query "select allergens from public.ingredient where id = '$PEPE'")" "{uova}"
check "confirm-then-import: and is not confirmed (AT6)" \
  "$(query "select allergen_status || ' ' || (allergens_confirmed_at is null) || ' ' || (allergens_confirmed_by is null) from public.ingredient where id = '$PEPE'")" "declared true true"
drop_db

CASE=pay-twice
fresh_db pay_twice
query "insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, supplier_id, number_raw, invoice_date)
  values ('00000000-0000-4000-8000-000000000016', '$TENANT_A',
          '$TENANT_A/2026/00000000-0000-4000-8000-000000000016.pdf', 'application/pdf', 100, '$SUPPLIER_A', 'FT 16', '2026-11-10');
  insert into public.payable (id, tenant_id, invoice_id, supplier_id, gross_amount, credited_amount, amount, due_date,
                              due_date_source, created_by)
  values ('$PAY1', '$TENANT_A', '00000000-0000-4000-8000-000000000016', '$SUPPLIER_A', 100, 0, 100, '2026-12-10',
          'invoice', '$OWNER_USER')" >/dev/null
D1=$(query "select (now() at time zone 'Europe/Rome')::date")
D2=$(query "select (now() at time zone 'Europe/Rome')::date - 1")
two_sessions_as "$OWNER" "select public.set_payable_status('$PAY1', 'paid', '$D1');" \
  "$ADMIN" "select public.set_payable_status('$PAY1', 'paid', '$D2');"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "pay-twice: the owner's payment commits" "$rc1" 0
check "pay-twice: the admin's second payment fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "pay-twice: with payable_paid_locked" "$(failed_with "$WORK/s2.out" payable_paid_locked)" yes
check "pay-twice: one status_changed audit row" \
  "$(query "select count(*) from public.audit_event where entity_id = '$PAY1' and action = 'payable.status_changed'")" 1
check "pay-twice: paid_on is the first date" "$(query "select paid_on from public.payable where id = '$PAY1'")" "$D1"
drop_db

# Payable reminders (M9): the hourly rules against a status change that holds the payable row.
add_payable() { # add_payable <n>: payable 9000...0<n> (100,00, due 2026-12-10, open) on a fake invoice
  query "insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, supplier_id, number_raw, invoice_date)
    values ('00000000-0000-4000-8000-0000000000$1', '$TENANT_A',
            '$TENANT_A/2026/00000000-0000-4000-8000-0000000000$1.pdf', 'application/pdf', 100, '$SUPPLIER_A', 'FT $1', '2026-11-10');
    insert into public.payable (id, tenant_id, invoice_id, supplier_id, gross_amount, credited_amount, amount, due_date,
                                due_date_source, created_by)
    values ('90000000-0000-4000-8000-0000000000$1', '$TENANT_A', '00000000-0000-4000-8000-0000000000$1', '$SUPPLIER_A',
            100, 0, 100, '2026-12-10', 'invoice', '$OWNER_USER')" >/dev/null
}
reminders_of() { query "select count(*) from public.alert where entity_id = '90000000-0000-4000-8000-0000000000$1' and kind = 'payable_due_7d'"; }
# Like two_sessions_as, but session 1 rolls back instead of committing.
two_sessions_rollback() {
  PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $1 $2 $WAIT_GATE rollback;" >"$WORK/s1.out" 2>&1 &
  local s1=$!
  parked s1 "$s1"
  PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $3 $4 commit;" >"$WORK/s2.out" 2>&1 &
  local s2=$!
  finished_or_blocked s2 "$s2"
  s2_blocked=$(query "select count(*) from pg_stat_activity where datname = '$DB' and application_name = 's2' and wait_event_type = 'Lock'")
  query "insert into race.gate values (true)" >/dev/null
  rc1=0 rc2=0
  wait "$s1" || rc1=$?
  wait "$s2" || rc2=$?
}
D7="2026-12-03T09:00Z"

CASE=pay-vs-rules
fresh_db pay_vs_rules
add_payable 17
two_sessions_as "$OWNER" "select public.set_payable_status('90000000-0000-4000-8000-000000000017', 'paid', (now() at time zone 'Europe/Rome')::date);" \
  "" "select app.run_alert_rules('$D7');"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "pay-vs-rules: the payment commits" "$rc1" 0
check "pay-vs-rules: the rules run commits" "$rc2" 0
check "pay-vs-rules: the rules did not wait for the locked payable (skip locked)" "$s2_blocked" 0
check "pay-vs-rules: and raised no reminder for it" "$(reminders_of 17)" 0
check "pay-vs-rules: the payable is paid" "$(query "select status from public.payable where id = '90000000-0000-4000-8000-000000000017'")" paid
query "select app.run_alert_rules('$D7')" >/dev/null
check "pay-vs-rules: a later run raises none either (AT1: paid)" "$(reminders_of 17)" 0
check "pay-vs-rules: every run is recorded ok" "$(query "select count(*) from app.job_run where job = 'alert-rules' and ok")" 2
drop_db

CASE=pay-rollback
fresh_db pay_rollback
add_payable 18
two_sessions_rollback "$OWNER" "select public.set_payable_status('90000000-0000-4000-8000-000000000018', 'paid', (now() at time zone 'Europe/Rome')::date);" \
  "" "select app.run_alert_rules('$D7');"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "pay-rollback: the rules run commits without waiting" "$rc2$s2_blocked" 00
check "pay-rollback: the payable is still open" "$(query "select status from public.payable where id = '90000000-0000-4000-8000-000000000018'")" open
check "pay-rollback: that run raised no reminder (the row was held)" "$(reminders_of 18)" 0
query "select app.run_alert_rules('$D7')" >/dev/null
check "pay-rollback: the next run raises the payable_due_7d reminder (catch-up)" "$(reminders_of 18)" 1
check "pay-rollback: dated D-7 (2026-12-03)" "$(query "select business_date from public.alert where kind = 'payable_due_7d'")" 2026-12-03
drop_db

# Price variance (M8). A plate version that adds an ingredient to a plate that does not use it yet.
plate_with() { # plate_with <plate key> <ingredient id>: version 2 of the plate, plus 0,2 kg of the ingredient
  echo "select public.create_recipe_version('$1', 1, '{\"name\":\"$2\",\"lines\":[{\"ingredientId\":\"1f000000-0000-4000-8000-000000000b04\",\"qty\":1,\"unit\":\"kg\"},{\"ingredientId\":\"$3\",\"qty\":0.2,\"unit\":\"kg\"}]}'::jsonb);"
}

CASE=variance-twice
fresh_db variance_twice
two_sessions_as "$OWNER" "$(approve 00000000-0000-4000-8000-000000000020)" \
  "$ADMIN" "$(approve 00000000-0000-4000-8000-000000000021)"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "variance-twice: the owner's approval commits" "$rc1" 0
check "variance-twice: the admin's approval commits" "$rc2" 0
check "variance-twice: the admin waited for the ingredient cost lock" "$s2_blocked" 1
check "variance-twice: both invoices are approved" \
  "$(query "select count(*) from public.invoice where id in ('00000000-0000-4000-8000-000000000020', '00000000-0000-4000-8000-000000000021') and status = 'approved'")" 2
check "variance-twice: exactly one price_variance alert (AT5)" "$(query "$PRICE_ALERTS")" 1
check "variance-twice: it is the first invoice's, +12 % against 10,00" \
  "$(query "select (payload ->> 'invoice_id') || ' ' || (payload ->> 'change_pct') from public.alert where kind = 'price_variance'")" \
  "00000000-0000-4000-8000-000000000020 12.0000"
check "variance-twice: the second invoice's baseline included the first (avg 10,40, +7,7 %)" \
  "$(query "select round(avg(unit_price), 4) from (select unit_price from public.price_history where ingredient_id = '1f000000-0000-4000-8000-000000000b01' and effective_on <= '2026-10-10' and invoice_line_id <> 'a2000000-0000-4000-8000-0000000021a1' order by effective_on desc, seq desc limit 3) x")" 10.4000
drop_db

CASE=approve-vs-version
fresh_db approve_vs_version
two_sessions_as "$CHEF" "$(plate_with $PLATE_P 'Piatto P (demo)' $VEAL_D)" \
  "$OWNER" "$(approve 00000000-0000-4000-8000-000000000022)"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "approve-vs-version: the chef's version commits" "$rc1" 0
check "approve-vs-version: the approval commits" "$rc2" 0
check "approve-vs-version: the approval waited for the recipe graph lock" "$s2_blocked" 1
check "approve-vs-version: plate P has versions 1 and 2" \
  "$(query "select string_agg(version::text, ',' order by version) from public.recipe where recipe_key = '$PLATE_P'")" "1,2"
check "approve-vs-version: one alert, +11 %" \
  "$(query "select count(*) || ' ' || min(payload ->> 'change_pct') from public.alert where kind = 'price_variance'")" "1 11.0000"
check "approve-vs-version: it lists plate P (T1)" \
  "$(query "select count(*) from public.alert a, jsonb_array_elements(a.payload -> 'recipes') e where a.kind = 'price_variance' and e ->> 'recipe_key' = '$PLATE_P'")" 1
check "approve-vs-version: with its new margin (read after the approval)" \
  "$(query "select (select (e ->> 'margin_eur')::numeric from public.alert a, jsonb_array_elements(a.payload -> 'recipes') e where a.kind = 'price_variance' and e ->> 'recipe_key' = '$PLATE_P')
              = (select round(p.gross_margin, 4) from app.plate_cost_rows('$TENANT_A', array['$PLATE_P']::uuid[], null, false) p)")" t
drop_db

CASE=version-after-approve
fresh_db version_after_approve
two_sessions_as "$OWNER" "$(approve 00000000-0000-4000-8000-000000000023)" \
  "$CHEF" "$(plate_with $PLATE_Q 'Piatto Q (demo)' $LAMB_D)"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "version-after-approve: the approval commits" "$rc1" 0
check "version-after-approve: the chef's version commits after waiting" "$rc2" 0
check "version-after-approve: the version waited for the approval's shared graph lock" "$s2_blocked" 1
check "version-after-approve: plate Q has versions 1 and 2" \
  "$(query "select string_agg(version::text, ',' order by version) from public.recipe where recipe_key = '$PLATE_Q'")" "1,2"
check "version-after-approve: one alert, +11 %" \
  "$(query "select count(*) || ' ' || min(payload ->> 'change_pct') from public.alert where kind = 'price_variance'")" "1 11.0000"
check "version-after-approve: it does not list plate Q" \
  "$(query "select count(*) from public.alert a, jsonb_array_elements(a.payload -> 'recipes') e where a.kind = 'price_variance' and e ->> 'recipe_key' = '$PLATE_Q'")" 0
check "version-after-approve: and lists no recipe at all" \
  "$(query "select payload ->> 'recipes_count' from public.alert where kind = 'price_variance'")" 0
drop_db


# Staff PIN login (M11). The service-role calls run as service_role, like the routes' privileged module.
SERVICE="set local role service_role;"
W=91000000-0000-4000-8000-000000000f01
D1=d0000000-0000-4000-8000-000000000f01
H1=$(printf '1%.0s' $(seq 1 64))
H2=$(printf '2%.0s' $(seq 1 64))
HC=$(printf 'c%.0s' $(seq 1 64))

CASE=pin-same-user
fresh_db pin_same_user
two_sessions_as "$SERVICE" "select public.pin_login_begin('$H1', '$W');" \
  "$SERVICE" "select public.pin_login_begin('$H2', '$W');"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "pin-same-user: the first begin commits" "$rc1" 0
check "pin-same-user: the second begin commits" "$rc2" 0
check "pin-same-user: the second waited for the user lock" "$s2_blocked" 1
check "pin-same-user: the first proceeds" "$(failed_with "$WORK/s1.out" proceed)" yes
check "pin-same-user: the second answers attempt_in_progress" "$(failed_with "$WORK/s2.out" attempt_in_progress)" yes
check "pin-same-user: exactly one pending attempt for W" \
  "$(query "select count(*) from public.auth_attempt where app_user_id = '$W' and outcome = 'pending'")" 1
drop_db

CASE=redeem-twice
fresh_db redeem_twice
IPH=$(printf '9%.0s' $(seq 1 64))
two_sessions_as "$SERVICE" "select public.redeem_enrolment_code('$HC', '$(printf '7%.0s' $(seq 1 64))', '$IPH');" \
  "$SERVICE" "select public.redeem_enrolment_code('$HC', '$(printf '8%.0s' $(seq 1 64))', '$IPH');"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "redeem-twice: the first redemption commits" "$rc1" 0
check "redeem-twice: the second commits (with a status)" "$rc2" 0
check "redeem-twice: the second waited for the code row" "$s2_blocked" 1
check "redeem-twice: the first is ok" "$(failed_with "$WORK/s1.out" '"status": "ok"')" yes
check "redeem-twice: the second answers code_used" "$(failed_with "$WORK/s2.out" code_used)" yes
check "redeem-twice: exactly one device is created from the code" \
  "$(query "select count(*) from public.venue_device where enrolment_id = 'e0000000-0000-4000-8000-000000000f01'")" 1
drop_db

CASE=finish-vs-revoke
fresh_db finish_vs_revoke
ATT=a7000000-0000-4000-8000-000000000f01
query "insert into public.auth_attempt (id, tenant_id, device_id, app_user_id) values
  ('$ATT', '$TENANT_A', '$D1', '$W')" >/dev/null
two_sessions_as "$SERVICE" "select public.pin_login_finish('$ATT', 'success', '5e000000-0000-4000-8000-000000000f01');" \
  "$OWNER" "select public.revoke_device('$D1');"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "finish-vs-revoke: the finish commits" "$rc1" 0
check "finish-vs-revoke: the revocation commits" "$rc2" 0
check "finish-vs-revoke: the revocation waited for the device row" "$s2_blocked" 1
check "finish-vs-revoke: the session exists and was ended by the revocation" \
  "$(query "select end_reason from public.staff_session where auth_session_id = '5e000000-0000-4000-8000-000000000f01'")" device_revoked
check "finish-vs-revoke: the device is revoked" "$(query "select revoked_at is not null from public.venue_device where id = '$D1'")" t
# Raw stock (M12). A stock fixture per case, inserted as the database owner into the case's own copy.
STK_ING=1a5a0000-0000-4000-8000-000000005a01
STK_LOT=10750000-0000-4000-8000-000000005a01
STK_LINE=a2500000-0000-4000-8000-000000005a01
STK_INV=e5000000-0000-4000-8000-000000005a01
CELLA=10000000-0000-4000-8000-0000000000a1
FREEZER=10000000-0000-4000-8000-0000000000a2
stock_setup() { # stock_setup <lot qty>: Freezer, the ingredient, and one lot (no expiry) with its receipt at Cella
  query "insert into public.location (id, tenant_id, name) values ('$FREEZER', '$TENANT_A', 'Freezer');
    insert into public.ingredient (id, tenant_id, name, base_unit) values ('$STK_ING', '$TENANT_A', 'Manzo muscolo (demo)', 'kg');
    insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, supplier_id)
      values ('$STK_INV', '$TENANT_A', '$TENANT_A/2026/$STK_INV.pdf', 'application/pdf', 100, 'review', '$SUPPLIER_A');
    insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price, line_amount, field_confidence, extracted)
      values ('$STK_LINE', '$TENANT_A', '$STK_INV', 1, 'Stock demo', 1, 10, 10, '{}', '{}');
    insert into public.raw_lot (id, tenant_id, ingredient_id, location_id, supplier_id, invoice_line_id, lot_code, received_on,
        qty_received, base_unit, source_qty, source_unit, base_factor, created_by)
      values ('$STK_LOT', '$TENANT_A', '$STK_ING', '$CELLA', '$SUPPLIER_A', '$STK_LINE', 'L-RACE', '2026-10-20', $1, 'kg', $1, 'kg', 1, '$OWNER_USER');
    insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, ref_type, ref_id, effective_on, created_by)
      values ('$TENANT_A', '$STK_ING', '$STK_LOT', '$CELLA', 'receipt', $1, 10, 'invoice_line', '$STK_LINE', '2026-10-20', '$OWNER_USER');" >/dev/null
}
as_run() { psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $1 $2 commit;" >/dev/null; }
waste_sql() { echo "select public.post_waste('$STK_ING', $1, 'kg', 'spoilage', '$2', null);"; }
bucket() { query "select coalesce(sum(qty), 0) from public.stock_movement where ingredient_id = '$STK_ING' and location_id = '$2' and raw_lot_id $1"; }
reversal_rows() { query "select count(*) from public.stock_movement where ingredient_id = '$STK_ING' and ref_type = 'reversal'"; }
reversal_ops() { query "select count(distinct ref_id) from public.stock_movement where ingredient_id = '$STK_ING' and ref_type = 'reversal'"; }
STK_ALERTS="select count(*) from public.alert where kind = 'negative_stock' and entity_id = '$STK_ING'"

CASE=fefo-same-lot
fresh_db fefo_same_lot
stock_setup 2
two_sessions_as "$CHEF" "$(waste_sql 1.5 $CELLA)" "$OWNER" "$(waste_sql 1.5 $CELLA)"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "fefo-same-lot: the chef's waste commits" "$rc1" 0
check "fefo-same-lot: the owner's waste commits" "$rc2" 0
check "fefo-same-lot: the owner waited for the stock lock" "$s2_blocked" 1
check "fefo-same-lot: the lot is 0, not -1" "$(bucket "= '$STK_LOT'" $CELLA)" 0.0000
check "fefo-same-lot: the missing 1 kg is one unlotted row" "$(bucket "is null" $CELLA)" -1.0000
check "fefo-same-lot: the total at Cella is -1" "$(bucket "is not distinct from raw_lot_id" $CELLA)" -1.0000
check "fefo-same-lot: exactly one negative_stock alert" "$(query "$STK_ALERTS")" 1
drop_db

CASE=reverse-twice
fresh_db reverse_twice
stock_setup 2
as_run "$CHEF" "$(waste_sql 1 $CELLA)"
W_ROW=$(query "select id from public.stock_movement where ingredient_id = '$STK_ING' and type = 'waste'")
two_sessions_as "$CHEF" "select public.reverse_movement('$W_ROW');" "$OWNER" "select public.reverse_movement('$W_ROW');"
check "reverse-twice: the chef's reversal commits" "$rc1" 0
check "reverse-twice: the owner waited for the stock lock" "$s2_blocked" 1
check "reverse-twice: on the advisory lock, not on the unique index backstop" "$s2_advisory" 1
check "reverse-twice: the owner's reversal fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "reverse-twice: with already_reversed" "$(failed_with "$WORK/s2.out" already_reversed)" yes
check "reverse-twice: one reversal operation" "$(reversal_ops)" 1
check "reverse-twice: one reversal row" "$(reversal_rows)" 1
check "reverse-twice: the lot is back to 2" "$(bucket "= '$STK_LOT'" $CELLA)" 2.0000
drop_db

CASE=reverse-vs-reverse
fresh_db reverse_vs_reverse
stock_setup 1
as_run "$CHEF" "$(waste_sql 2 $CELLA)"
ROW_LOT=$(query "select id from public.stock_movement where ingredient_id = '$STK_ING' and type = 'waste' and raw_lot_id is not null")
ROW_SHORT=$(query "select id from public.stock_movement where ingredient_id = '$STK_ING' and type = 'waste' and raw_lot_id is null")
two_sessions_as "$CHEF" "select public.reverse_movement('$ROW_LOT');" "$OWNER" "select public.reverse_movement('$ROW_SHORT');"
check "reverse-vs-reverse: the first reversal commits" "$rc1" 0
check "reverse-vs-reverse: the second waited for the stock lock" "$s2_blocked" 1
check "reverse-vs-reverse: on the advisory lock, not on the unique index backstop" "$s2_advisory" 1
check "reverse-vs-reverse: the second fails with already_reversed" "$([ "$rc2" != 0 ] && failed_with "$WORK/s2.out" already_reversed)" yes
check "reverse-vs-reverse: exactly two reversal rows" "$(reversal_rows)" 2
check "reverse-vs-reverse: of one operation" "$(reversal_ops)" 1
REV_ROW=$(query "select id from public.stock_movement where ingredient_id = '$STK_ING' and ref_type = 'reversal' limit 1")
rc=0; as_run "$OWNER" "select public.reverse_movement('$REV_ROW');" 2>"$WORK/s3.out" || rc=$?
check "reverse-vs-reverse: reversing a reversal row fails" "$([ "$rc" != 0 ] && echo failed || echo committed)" failed
check "reverse-vs-reverse: with movement_is_reversal" "$(failed_with "$WORK/s3.out" movement_is_reversal)" yes
drop_db

CASE=transfer-vs-waste
fresh_db transfer_vs_waste
stock_setup 2
two_sessions_as "$CHEF" "select public.post_transfer('$STK_ING', 2, 'kg', '$CELLA', '$FREEZER', null);" "$OWNER" "$(waste_sql 1 $CELLA)"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "transfer-vs-waste: the transfer commits" "$rc1" 0
check "transfer-vs-waste: the waste commits" "$rc2" 0
check "transfer-vs-waste: the waste waited for the stock lock" "$s2_blocked" 1
check "transfer-vs-waste: Freezer holds the 2 kg of the lot" "$(bucket "= '$STK_LOT'" $FREEZER)" 2.0000
check "transfer-vs-waste: Cella is at -1 (the waste found it empty)" "$(bucket "is not distinct from raw_lot_id" $CELLA)" -1.0000
check "transfer-vs-waste: as an unlotted shortfall row" "$(bucket "is null" $CELLA)" -1.0000
check "transfer-vs-waste: and one alert" "$(query "$STK_ALERTS")" 1
drop_db

CASE=reverse-transfer-vs-consume
fresh_db reverse_transfer_vs_consume
stock_setup 2
as_run "$CHEF" "select public.post_transfer('$STK_ING', 2, 'kg', '$CELLA', '$FREEZER', null);"
T_ROW=$(query "select id from public.stock_movement where ingredient_id = '$STK_ING' and type = 'transfer' limit 1")
two_sessions_as "$CHEF" "$(waste_sql 1.5 $FREEZER)" "$OWNER" "select public.reverse_movement('$T_ROW');"
check "reverse-transfer-vs-consume: the waste at Freezer commits" "$rc1" 0
check "reverse-transfer-vs-consume: the reversal waited for the stock lock" "$s2_blocked" 1
check "reverse-transfer-vs-consume: the reversal fails with transfer_already_used" "$([ "$rc2" != 0 ] && failed_with "$WORK/s2.out" transfer_already_used)" yes
check "reverse-transfer-vs-consume: nothing was reversed" "$(reversal_rows)" 0
check "reverse-transfer-vs-consume: Freezer holds 0,5 kg" "$(bucket "= '$STK_LOT'" $FREEZER)" 0.5000
drop_db

# Counts (M13). A count fixture per case, inserted as the database owner into the case's own copy: the stock of
# stock_setup (lot of 5 kg at Cella), flagged critical, and an open daily count at Cella started by the chef.
STK_ING2=1a5a0000-0000-4000-8000-000000005a02
STK_LOT2=10750000-0000-4000-8000-000000005a02
STK_LINE2=a2500000-0000-4000-8000-000000005a02
count_setup() { # count_setup [second]: critical ingredient(s) with 5 kg at Cella and an open daily count
  stock_setup 5
  query "update public.ingredient set is_critical = true where id = '$STK_ING';" >/dev/null
  if [ "${1:-}" = second ]; then
    query "insert into public.ingredient (id, tenant_id, name, base_unit, is_critical) values ('$STK_ING2', '$TENANT_A', 'Farina di mais (demo)', 'kg', true);
      insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price, line_amount, field_confidence, extracted)
        values ('$STK_LINE2', '$TENANT_A', '$STK_INV', 2, 'Stock demo 2', 1, 10, 10, '{}', '{}');
      insert into public.raw_lot (id, tenant_id, ingredient_id, location_id, supplier_id, invoice_line_id, lot_code, received_on,
          qty_received, base_unit, source_qty, source_unit, base_factor, created_by)
        values ('$STK_LOT2', '$TENANT_A', '$STK_ING2', '$CELLA', '$SUPPLIER_A', '$STK_LINE2', 'L-RACE2', '2026-10-20', 5, 'kg', 5, 'kg', 1, '$OWNER_USER');
      insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, ref_type, ref_id, effective_on, created_by)
        values ('$TENANT_A', '$STK_ING2', '$STK_LOT2', '$CELLA', 'receipt', 5, 10, 'invoice_line', '$STK_LINE2', '2026-10-20', '$OWNER_USER');" >/dev/null
  fi
  as_run "$CHEF" "select public.count_start('daily', '$CELLA');"
  SID=$(query "select id from public.count_session where status = 'open'")
}
count_line_sql() { echo "select public.count_record_lines('$SID', '[{\"ingredient_id\":\"$1\",\"qty\":$2,\"unit\":\"kg\"}]'::jsonb);"; }
count_close_sql() { echo "select public.count_close('$SID');"; }
count_row_sum() { query "select coalesce(sum(qty), 0) from public.stock_movement where ref_type = 'count_session' and ref_id = '$SID' and ingredient_id = '$STK_ING'"; }
line_expected() { query "select expected_qty from public.count_line where session_id = '$SID' and ingredient_id = '$STK_ING'"; }
on_hand() { query "select coalesce(sum(qty), 0) from public.stock_movement where ingredient_id = '$1' and location_id = '$CELLA'"; }

CASE=count-line-vs-waste
fresh_db count_line_vs_waste
count_setup
two_sessions_as "$CHEF" "$(count_line_sql $STK_ING 4.5)" "$OWNER" "$(waste_sql 1 $CELLA)"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "count-line-vs-waste: the line save commits" "$rc1" 0
check "count-line-vs-waste: the waste commits" "$rc2" 0
check "count-line-vs-waste: the waste waited for the stock lock" "$s2_advisory" 1
check "count-line-vs-waste: expected_qty is 5 (the line was entered first)" "$(line_expected)" 5.0000
as_run "$CHEF" "$(count_close_sql)"
check "count-line-vs-waste: the close posts -0,5" "$(count_row_sum)" -0.5000
check "count-line-vs-waste: the final total is 3,5" "$(on_hand $STK_ING)" 3.5000
drop_db

CASE=waste-vs-count-line
fresh_db waste_vs_count_line
count_setup
two_sessions_as "$OWNER" "$(waste_sql 1 $CELLA)" "$CHEF" "$(count_line_sql $STK_ING 4.5)"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "waste-vs-count-line: the waste commits" "$rc1" 0
check "waste-vs-count-line: the line save commits" "$rc2" 0
check "waste-vs-count-line: the line save waited for the stock lock" "$s2_advisory" 1
check "waste-vs-count-line: expected_qty is 4 (the waste had committed)" "$(line_expected)" 4.0000
as_run "$CHEF" "$(count_close_sql)"
check "waste-vs-count-line: the close posts +0,5" "$(count_row_sum)" 0.5000
check "waste-vs-count-line: the final total is 4,5" "$(on_hand $STK_ING)" 4.5000
drop_db

CASE=close-vs-waste
fresh_db close_vs_waste
count_setup
as_run "$CHEF" "$(count_line_sql $STK_ING 4.5)"
two_sessions_as "$CHEF" "$(count_close_sql)" "$OWNER" "$(waste_sql 1 $CELLA)"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "close-vs-waste: the close commits" "$rc1" 0
check "close-vs-waste: the waste commits" "$rc2" 0
check "close-vs-waste: the waste waited for the stock lock" "$s2_advisory" 1
check "close-vs-waste: the count rows sum -0,5" "$(count_row_sum)" -0.5000
check "close-vs-waste: the waste landed on top: final total 3,5" "$(on_hand $STK_ING)" 3.5000
drop_db

CASE=close-twice
fresh_db close_twice
count_setup
as_run "$CHEF" "$(count_line_sql $STK_ING 4.5)"
two_sessions_as "$CHEF" "$(count_close_sql)" "$OWNER" "$(count_close_sql)"
check "close-twice: the first close commits" "$rc1" 0
check "close-twice: the second waited for the session row" "$s2_blocked" 1
check "close-twice: the second close fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "close-twice: with count_closed" "$(failed_with "$WORK/s2.out" count_closed)" yes
check "close-twice: one count row" "$(query "select count(*) from public.stock_movement where ref_type = 'count_session' and ref_id = '$SID'")" 1
check "close-twice: one count_session.closed audit event" \
  "$(query "select count(*) from public.audit_event where action = 'count_session.closed' and entity_id = '$SID'")" 1
drop_db

CASE=close-vs-line
fresh_db close_vs_line
count_setup
as_run "$CHEF" "$(count_line_sql $STK_ING 4.5)"
two_sessions_as "$CHEF" "$(count_close_sql)" "$CHEF" "$(count_line_sql $STK_ING 3)"
check "close-vs-line: the close commits" "$rc1" 0
check "close-vs-line: the line save waited for the session row" "$s2_blocked" 1
check "close-vs-line: and not for the stock lock" "$s2_advisory" 0
check "close-vs-line: the line save fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "close-vs-line: with count_closed" "$(failed_with "$WORK/s2.out" count_closed)" yes
check "close-vs-line: the line keeps its earlier value" \
  "$(query "select counted_qty from public.count_line where session_id = '$SID' and ingredient_id = '$STK_ING'")" 4.5000
drop_db

CASE=line-vs-line
fresh_db line_vs_line
count_setup second
two_sessions_as "$CHEF" "$(count_line_sql $STK_ING 4.5)" "$CHEF" "set local lock_timeout = '3s'; $(count_line_sql $STK_ING2 4)"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "line-vs-line: the first save commits" "$rc1" 0
check "line-vs-line: the second save commits" "$rc2" 0
check "line-vs-line: the second did not wait for the first" "$s2_blocked" 0
check "line-vs-line: both lines are entered" \
  "$(query "select count(*) from public.count_line where session_id = '$SID' and counted_qty is not null")" 2
drop_db

CASE=invariants-vs-approve
fresh_db invariants_vs_approve
before_keys=$(query "select coalesce(string_agg(check_key, ','), '-') from app.ledger_checks_body('$TENANT_A', now())")
PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER $(approve $INV3) $WAIT_GATE commit;" >"$WORK/s1.out" 2>&1 &
s1=$!
parked s1 "$s1"
PGAPPNAME=s2 psql -X -At -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "select app.run_ledger_invariants(); select coalesce(string_agg(check_key, ','), '-') from app.ledger_checks_body('$TENANT_A', now());" \
  >"$WORK/s2.out" 2>&1 &
s2=$!
finished_or_blocked s2 "$s2"
s2_blocked=$(query "select count(*) from pg_stat_activity where datname = '$DB' and application_name = 's2' and wait_event_type = 'Lock'")
rc2=0
wait "$s2" || rc2=$?
during_keys=$(tail -n 1 "$WORK/s2.out")
query "insert into race.gate values (true)" >/dev/null
rc1=0
wait "$s1" || rc1=$?
check "invariants-vs-approve: the approval commits" "$rc1" 0
check "invariants-vs-approve: the check did not wait for the parked approval" "$s2_blocked" 0
check "invariants-vs-approve: it finished" "$rc2" 0
check "invariants-vs-approve: the lots and receipts of the parked approval are invisible: nothing new is reported" \
  "$during_keys" "$before_keys"
check "invariants-vs-approve: the approval committed its lots" "$(approved_counts $INV3)" 1/2/2/2
check "invariants-vs-approve: after the commit the check finds the same as before (no drift)" \
  "$(query "select coalesce(string_agg(check_key, ','), '-') from app.ledger_checks_body('$TENANT_A', now())")" "$before_keys"
# Batch production (M14). A batch fixture per case, inserted as the database owner into the case's own copy: one
# location (Cella), two stock ingredients (beef 1a14..01 sorts before onion 1a14..02), a lot of each at Cella, a recipe
# with both (output 6 kg, 30 portions, 72 h) and a recipe with beef only (output 3 kg, 15 portions).
BT_INV=e1400000-0000-4000-8000-000000014001
BT_BEEF=1a140000-0000-4000-8000-000000140001
BT_ONION=1a140000-0000-4000-8000-000000140002
BT_LOT_BEEF=10714000-0000-4000-8000-000000140001
BT_LOT_ONION=10714000-0000-4000-8000-000000140002
BT_KEY_BOTH=ec140000-0000-4000-8000-000000140001
BT_REC_BOTH=ed140000-0000-4000-8000-000000140001
BT_KEY_BEEF=ec140000-0000-4000-8000-000000140002
BT_REC_BEEF=ed140000-0000-4000-8000-000000140002
bt_setup() { # bt_setup <beef lot qty>
  query "insert into public.ingredient (id, tenant_id, name, base_unit) values
      ('$BT_BEEF', '$TENANT_A', 'Manzo muscolo (demo)', 'kg'), ('$BT_ONION', '$TENANT_A', 'Cipolla (demo)', 'kg');
    insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, supplier_id)
      values ('$BT_INV', '$TENANT_A', '$TENANT_A/2026/$BT_INV.pdf', 'application/pdf', 100, 'review', '$SUPPLIER_A');
    insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price, line_amount, field_confidence, extracted)
      values ('a2140000-0000-4000-8000-000000140001', '$TENANT_A', '$BT_INV', 1, 'Manzo demo', 1, 10, 10, '{}', '{}'),
             ('a2140000-0000-4000-8000-000000140002', '$TENANT_A', '$BT_INV', 2, 'Cipolla demo', 1, 1, 1, '{}', '{}');
    insert into public.raw_lot (id, tenant_id, ingredient_id, location_id, supplier_id, invoice_line_id, lot_code, received_on,
        qty_received, base_unit, source_qty, source_unit, base_factor, created_by) values
      ('$BT_LOT_BEEF', '$TENANT_A', '$BT_BEEF', '$CELLA', '$SUPPLIER_A', 'a2140000-0000-4000-8000-000000140001', 'L-B1', '2026-10-20', $1, 'kg', $1, 'kg', 1, '$OWNER_USER'),
      ('$BT_LOT_ONION', '$TENANT_A', '$BT_ONION', '$CELLA', '$SUPPLIER_A', 'a2140000-0000-4000-8000-000000140002', 'L-O1', '2026-10-20', 2, 'kg', 2, 'kg', 1, '$OWNER_USER');
    insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, ref_type, ref_id, effective_on, created_by) values
      ('$TENANT_A', '$BT_BEEF', '$BT_LOT_BEEF', '$CELLA', 'receipt', $1, 10, 'invoice_line', 'a2140000-0000-4000-8000-000000140001', '2026-10-20', '$OWNER_USER'),
      ('$TENANT_A', '$BT_ONION', '$BT_LOT_ONION', '$CELLA', 'receipt', 2, 1, 'invoice_line', 'a2140000-0000-4000-8000-000000140002', '2026-10-20', '$OWNER_USER');
    insert into public.recipe_key (id, tenant_id, type, current_version, name_norm, created_by) values
      ('$BT_KEY_BOTH', '$TENANT_A', 'batch', 1, 'spezzatino lotti (demo)', '$OWNER_USER'),
      ('$BT_KEY_BEEF', '$TENANT_A', 'batch', 1, 'spezzatino lotti solo manzo (demo)', '$OWNER_USER');
    insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, output_qty, output_unit, portions_per_batch, shelf_life_hours, created_by) values
      ('$BT_REC_BOTH', '$TENANT_A', '$BT_KEY_BOTH', 1, '2026-10-01T00:00Z', 'Spezzatino lotti (demo)', 6, 'kg', 30, 72, '$OWNER_USER'),
      ('$BT_REC_BEEF', '$TENANT_A', '$BT_KEY_BEEF', 1, '2026-10-01T00:00Z', 'Spezzatino lotti solo manzo (demo)', 3, 'kg', 15, 72, '$OWNER_USER');
    insert into public.recipe_line (tenant_id, recipe_id, position, ingredient_id, qty, unit, created_by) values
      ('$TENANT_A', '$BT_REC_BOTH', 1, '$BT_BEEF', 5, 'kg', '$OWNER_USER'), ('$TENANT_A', '$BT_REC_BOTH', 2, '$BT_ONION', 1, 'kg', '$OWNER_USER'),
      ('$TENANT_A', '$BT_REC_BEEF', 1, '$BT_BEEF', 2.5, 'kg', '$OWNER_USER');" >/dev/null
}
bt_input() { echo "{\"ingredientId\":\"$1\",\"qty\":$2,\"unit\":\"kg\"}"; }
bt_produce() { # bt_produce <recipe id> <output> <input> [<input>...]
  local rec=$1 out=$2 inputs=
  shift 2
  for i in "$@"; do inputs="${inputs:+$inputs,}$i"; done
  echo "select public.produce_batch('$rec', $out, '[$inputs]'::jsonb);"
}
bt_codes() { query "select count(distinct lot_code) from public.batch"; }
bt_seqs() { query "select string_agg(lot_seq::text, ',' order by lot_seq) from public.batch"; }
BT_BUCKET="select coalesce(sum(qty), 0) from public.stock_movement where ingredient_id = '$BT_BEEF' and location_id = '$CELLA'"

CASE=produce-lot-seq
fresh_db produce_lot_seq
bt_setup 5
two_sessions_as "$CHEF" "$(bt_produce $BT_REC_BOTH 6 "$(bt_input $BT_BEEF 1)" "$(bt_input $BT_ONION 0)")" \
  "$OWNER" "$(bt_produce $BT_REC_BOTH 6 "$(bt_input $BT_BEEF 0)" "$(bt_input $BT_ONION 1)")"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "produce-lot-seq: the chef's production commits" "$rc1" 0
check "produce-lot-seq: the owner's production commits" "$rc2" 0
check "produce-lot-seq: the owner waited" "$s2_blocked" 1
check "produce-lot-seq: on an advisory lock (the lot lock: the two share no stock lock)" "$s2_advisory" 1
check "produce-lot-seq: two distinct lot codes" "$(bt_codes)" 2
check "produce-lot-seq: sequences 1 and 2" "$(bt_seqs)" "1,2"
check "produce-lot-seq: the chef's batch is -1" "$(query "select lot_seq from public.batch where produced_by = '$CHEF_USER'")" 1
check "produce-lot-seq: the owner's batch is -2" "$(query "select lot_seq from public.batch where produced_by = '$OWNER_USER'")" 2
drop_db

CASE=produce-same-lot
fresh_db produce_same_lot
bt_setup 2
two_sessions_as "$CHEF" "$(bt_produce $BT_REC_BEEF 3 "$(bt_input $BT_BEEF 1.5)")" \
  "$OWNER" "$(bt_produce $BT_REC_BEEF 3 "$(bt_input $BT_BEEF 1.5)")"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "produce-same-lot: the chef's production commits" "$rc1" 0
check "produce-same-lot: the owner's production commits" "$rc2" 0
check "produce-same-lot: the owner waited for the stock lock" "$s2_blocked" 1
check "produce-same-lot: on an advisory lock" "$s2_advisory" 1
check "produce-same-lot: the lot is 0, not -1" \
  "$(query "select coalesce(sum(qty), 0) from public.stock_movement where raw_lot_id = '$BT_LOT_BEEF'")" 0.0000
check "produce-same-lot: the missing 1 kg is one unlotted row" \
  "$(query "select coalesce(sum(qty), 0) from public.stock_movement where ingredient_id = '$BT_BEEF' and raw_lot_id is null")" -1.0000
check "produce-same-lot: the owner's batch has a lot slice of 0,5 and a shortfall slice of 1,0" \
  "$(query "select string_agg(coalesce(l.lot_code, 'null') || ' ' || bi.qty, ', ' order by coalesce(l.lot_code, 'null') collate \"C\")
      from public.batch_input bi join public.batch b on b.id = bi.batch_id left join public.raw_lot l on l.id = bi.raw_lot_id
     where b.produced_by = '$OWNER_USER'")" "L-B1 0.5000, null 1.0000"
check "produce-same-lot: the chef's batch took 1,5 from the lot" \
  "$(query "select bi.qty from public.batch_input bi join public.batch b on b.id = bi.batch_id where b.produced_by = '$CHEF_USER'")" 1.5000
check "produce-same-lot: exactly one negative_stock alert" \
  "$(query "select count(*) from public.alert where kind = 'negative_stock' and entity_id = '$BT_BEEF'")" 1
check "produce-same-lot: lot codes -1 and -2" "$(bt_seqs)" "1,2"
drop_db

CASE=produce-crossed-inputs
fresh_db produce_crossed_inputs
bt_setup 10
# h holds the stock lock of the beef (the smaller id). The owner's production (beef, onion) queues behind it, then the
# chef's (onion, beef). With one sorted lock call the chef also queues on the beef holding nothing; with locks taken in
# the order of the JSON the chef would hold the onion, and when h lets go the owner (first in the queue) would take the
# beef and wait for the onion: a deadlock.
PGAPPNAME=h psql -X -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "begin; select pg_advisory_xact_lock(hashtext('ingredient_stock'), hashtext('$TENANT_A$BT_BEEF')); $WAIT_GATE commit;" \
  >"$WORK/h.out" 2>&1 &
h=$!
parked h "$h"
PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "begin; $OWNER $(bt_produce $BT_REC_BOTH 6 "$(bt_input $BT_BEEF 1)" "$(bt_input $BT_ONION 1)") commit;" >"$WORK/s2.out" 2>&1 &
s2=$!
finished_or_blocked s2 "$s2"
PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "begin; $CHEF $(bt_produce $BT_REC_BOTH 6 "$(bt_input $BT_ONION 1)" "$(bt_input $BT_BEEF 1)") commit;" >"$WORK/s1.out" 2>&1 &
s1=$!
finished_or_blocked s1 "$s1"
query "insert into race.gate values (true)" >/dev/null
rc_h=0 rc1=0 rc2=0
wait "$h" || rc_h=$?
wait "$s1" || rc1=$?
wait "$s2" || rc2=$?
[ "$rc_h$rc1$rc2" = 000 ] || cat "$WORK/h.out" "$WORK/s1.out" "$WORK/s2.out" >&2
check "produce-crossed-inputs: the lock holder commits" "$rc_h" 0
check "produce-crossed-inputs: the owner's production commits" "$rc2" 0
check "produce-crossed-inputs: the chef's production commits (no deadlock)" "$rc1" 0
check "produce-crossed-inputs: no session was chosen as the deadlock victim" \
  "$(if grep -qi "deadlock detected" "$WORK/h.out" "$WORK/s1.out" "$WORK/s2.out"; then echo no; else echo yes; fi)" yes
check "produce-crossed-inputs: two batches, lot codes -1 and -2" "$(bt_seqs)" "1,2"
check "produce-crossed-inputs: the beef lost 2 kg" "$(query "$BT_BUCKET")" 8.0000
drop_db

# Batch actions (M15). A batch of 10 portions, made by the chef in a first committed transaction (1,7 kg of beef in the
# beef-only recipe: 3 kg are 15 portions, so 2 kg are 10).
ba_setup() {
  bt_setup 5
  as_run "$CHEF" "$(bt_produce $BT_REC_BEEF 2 "$(bt_input $BT_BEEF 1.7)")"
  BA_BATCH=$(query "select id from public.batch")
}
ba_remaining() { query "select coalesce(sum(portions), 0) from public.batch_movement where batch_id = '$1'"; }
ba_no_deadlock() { if grep -qi "deadlock detected" "$WORK/s1.out" "$WORK/s2.out"; then echo no; else echo yes; fi; }

CASE=discard-same-batch
fresh_db discard_same_batch
ba_setup
check "discard-same-batch: the fixture batch has 10 portions" "$(ba_remaining $BA_BATCH)" 10.0000
two_sessions_as "$CHEF" "select public.discard_batch('$BA_BATCH', 6, 'spoilage');" \
  "$OWNER" "select public.discard_batch('$BA_BATCH', 6, 'spoilage');"
check "discard-same-batch: the chef's discard commits" "$rc1" 0
check "discard-same-batch: the owner waited" "$s2_blocked" 1
check "discard-same-batch: on a row lock, not an advisory lock" "$s2_advisory" 0
check "discard-same-batch: the owner's discard fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "discard-same-batch: with portions_insufficient" "$(failed_with "$WORK/s2.out" portions_insufficient)" yes
check "discard-same-batch: 4 portions remain" "$(ba_remaining $BA_BATCH)" 4.0000
check "discard-same-batch: one discard row" "$(query "select count(*) from public.batch_movement where type = 'waste'")" 1
drop_db

CASE=split-vs-discard
fresh_db split_vs_discard
ba_setup
two_sessions_as "$CHEF" "select public.split_batch('$BA_BATCH', 4, 24, '$CELLA');" \
  "$OWNER" "select public.discard_batch('$BA_BATCH', 8, 'spoilage');"
check "split-vs-discard: the split commits" "$rc1" 0
check "split-vs-discard: the discard waited on the parent row" "$s2_blocked" 1
check "split-vs-discard: not on an advisory lock" "$s2_advisory" 0
check "split-vs-discard: the discard fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "split-vs-discard: with portions_insufficient (8 asked, 6 left)" "$(failed_with "$WORK/s2.out" portions_insufficient)" yes
check "split-vs-discard: the parent has 6" "$(ba_remaining $BA_BATCH)" 6.0000
CHILD=$(query "select id from public.batch where split_from_batch_id = '$BA_BATCH'")
check "split-vs-discard: the child has 4" "$(ba_remaining $CHILD)" 4.0000
check "split-vs-discard: the sum over both is still 10" "$(query "select sum(portions) from public.batch_movement")" 10.0000
drop_db

CASE=split-lot-seq
fresh_db split_lot_seq
ba_setup
two_sessions_as "$CHEF" "select public.split_batch('$BA_BATCH', 4, 24, '$CELLA');" \
  "$OWNER" "$(bt_produce $BT_REC_BEEF 2 "$(bt_input $BT_BEEF 1)")"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "split-lot-seq: the split commits" "$rc1" 0
check "split-lot-seq: the production commits" "$rc2" 0
check "split-lot-seq: the production waited" "$s2_blocked" 1
check "split-lot-seq: on an advisory lock (the lot lock: the two share no stock lock)" "$s2_advisory" 1
check "split-lot-seq: three distinct lot codes" "$(bt_codes)" 3
check "split-lot-seq: sequences 1, 2 and 3" "$(bt_seqs)" "1,2,3"
check "split-lot-seq: the split part is -2" "$(query "select lot_seq from public.batch where split_from_batch_id = '$BA_BATCH'")" 2
check "split-lot-seq: the owner's production is -3" "$(query "select lot_seq from public.batch where produced_by = '$OWNER_USER'")" 3
check "split-lot-seq: no session was chosen as the deadlock victim" "$(ba_no_deadlock)" yes
drop_db

CASE=staff-meal-twice
fresh_db staff_meal_twice
ba_setup
as_run "$CHEF" "select public.set_staff_meal_rule('$BT_KEY_BEEF', null, 2);"
RULE=$(query "select id from public.staff_meal_rule")
two_sessions_as "$CHEF" "select public.confirm_staff_meal('$RULE');" "$OWNER" "select public.confirm_staff_meal('$RULE');"
check "staff-meal-twice: the chef's confirmation commits" "$rc1" 0
check "staff-meal-twice: the owner waited" "$s2_blocked" 1
check "staff-meal-twice: on the unique index, not on an advisory lock" "$s2_advisory" 0
check "staff-meal-twice: the owner's confirmation fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "staff-meal-twice: with 23505 on staff_meal_confirmation_day_uq" "$(failed_with "$WORK/s2.out" staff_meal_confirmation_day_uq)" yes
check "staff-meal-twice: one confirmation" "$(query "select count(*) from public.staff_meal_confirmation")" 1
check "staff-meal-twice: one set of slices (one waste row of -2)" \
  "$(query "select count(*) || '/' || coalesce(sum(portions), 0) from public.batch_movement where ref_type = 'staff_meal'")" "1/-2.0000"
check "staff-meal-twice: 8 portions remain" "$(ba_remaining $BA_BATCH)" 8.0000
drop_db

# Hourly rules (M16, migrations 20261030100500 to 20261030100800; each rule checks whether today's alert exists, then raises it
# through app.raise_alert, whose insert is ON CONFLICT DO NOTHING on the dedup index alert_dedup_uq). Fixture, in the case's
# own copy: an onion lot of 1 kg expiring 2026-11-03 and a stew recipe (rule minimum 5 portions, no batch) over a beef lot of
# 12 kg, so one run raises two alerts: raw_lot_expiring and prep_due. The shared fixture's own stew (minimum 5 portions, no
# stock) adds a third, prep_raw_short.
#   rules-concurrent-runs: s1 runs app.run_alert_rules('2026-11-02T10:00:00Z') and parks before commit; s2 runs the same
#                          instant: its pre-check sees nothing (s1's rows are uncommitted), so it tries to insert the same
#                          alerts and waits on the dedup index (a row-level wait, not an advisory lock). After s1 commits
#                          s2 inserts nothing: one alert per item, s2's job_run.items is 0 (s1's is 3), no deadlock.
RU_ONION=1a160000-0000-4000-8000-000000160001
RU_BEEF=1a160000-0000-4000-8000-000000160002
RU_INV=e1600000-0000-4000-8000-000000016001
RU_LOT_ONION=10716000-0000-4000-8000-000000160001
RU_LOT_BEEF=10716000-0000-4000-8000-000000160002
RU_KEY=ec160000-0000-4000-8000-000000160001
RU_REC=ed160000-0000-4000-8000-000000160001
ru_setup() {
  query "insert into public.ingredient (id, tenant_id, name, base_unit) values
      ('$RU_ONION', '$TENANT_A', 'Cipolla (demo)', 'kg'), ('$RU_BEEF', '$TENANT_A', 'Manzo muscolo (demo)', 'kg');
    insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, supplier_id)
      values ('$RU_INV', '$TENANT_A', '$TENANT_A/2026/$RU_INV.pdf', 'application/pdf', 100, 'review', '$SUPPLIER_A');
    insert into public.invoice_line (id, tenant_id, invoice_id, position, raw_description, qty, unit_price, line_amount, field_confidence, extracted)
      values ('a2160000-0000-4000-8000-000000160001', '$TENANT_A', '$RU_INV', 1, 'Cipolla demo', 1, 1, 1, '{}', '{}'),
             ('a2160000-0000-4000-8000-000000160002', '$TENANT_A', '$RU_INV', 2, 'Manzo demo', 1, 10, 10, '{}', '{}');
    insert into public.raw_lot (id, tenant_id, ingredient_id, location_id, supplier_id, invoice_line_id, lot_code, expiry, received_on,
        qty_received, base_unit, source_qty, source_unit, base_factor, created_by) values
      ('$RU_LOT_ONION', '$TENANT_A', '$RU_ONION', '$CELLA', '$SUPPLIER_A', 'a2160000-0000-4000-8000-000000160001', 'L-RU1', '2026-11-03', '2026-10-20', 1, 'kg', 1, 'kg', 1, '$OWNER_USER'),
      ('$RU_LOT_BEEF', '$TENANT_A', '$RU_BEEF', '$CELLA', '$SUPPLIER_A', 'a2160000-0000-4000-8000-000000160002', 'L-RU2', null, '2026-10-20', 12, 'kg', 12, 'kg', 1, '$OWNER_USER');
    insert into public.stock_movement (tenant_id, ingredient_id, raw_lot_id, location_id, type, qty, unit_cost, ref_type, ref_id, effective_on, created_by) values
      ('$TENANT_A', '$RU_ONION', '$RU_LOT_ONION', '$CELLA', 'receipt', 1, 1, 'invoice_line', 'a2160000-0000-4000-8000-000000160001', '2026-10-20', '$OWNER_USER'),
      ('$TENANT_A', '$RU_BEEF', '$RU_LOT_BEEF', '$CELLA', 'receipt', 12, 10, 'invoice_line', 'a2160000-0000-4000-8000-000000160002', '2026-10-20', '$OWNER_USER');
    insert into public.recipe_key (id, tenant_id, type, current_version, name_norm, created_by, rule_min_portions)
      values ('$RU_KEY', '$TENANT_A', 'batch', 1, 'spezzatino regole (demo)', '$OWNER_USER', 5);
    insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, output_qty, output_unit, portions_per_batch, shelf_life_hours, created_by)
      values ('$RU_REC', '$TENANT_A', '$RU_KEY', 1, '2026-10-01T00:00Z', 'Spezzatino regole (demo)', 6, 'kg', 30, 72, '$OWNER_USER');
    insert into public.recipe_line (tenant_id, recipe_id, position, ingredient_id, qty, unit, created_by)
      values ('$TENANT_A', '$RU_REC', 1, '$RU_BEEF', 5, 'kg', '$OWNER_USER');" >/dev/null
}

CASE=rules-concurrent-runs
fresh_db rules_concurrent_runs
ru_setup
RUN_RULES="select app.run_alert_rules('2026-11-02T10:00:00Z');"
two_sessions_as "" "$RUN_RULES" "" "$RUN_RULES"
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "rules-concurrent-runs: the first run commits" "$rc1" 0
check "rules-concurrent-runs: the second run commits" "$rc2" 0
check "rules-concurrent-runs: the second run waited for the first" "$s2_blocked" 1
check "rules-concurrent-runs: on the dedup index, not on an advisory lock" "$s2_advisory" 0
check "rules-concurrent-runs: one raw_lot_expiring alert for the lot" \
  "$(query "select count(*) from public.alert where kind = 'raw_lot_expiring' and entity_id = '$RU_LOT_ONION'")" 1
check "rules-concurrent-runs: one prep_due alert for the recipe" \
  "$(query "select count(*) from public.alert where kind = 'prep_due' and entity_id = '$RU_KEY'")" 1
check "rules-concurrent-runs: one prep_raw_short for the fixture's own stew, and no other M16 alert" \
  "$(query "select count(*) from public.alert where kind in ('prep_due', 'prep_raw_short', 'purchase_due', 'raw_lot_expiring', 'batch_expiring')")" 3
check "rules-concurrent-runs: the first run counted three new alerts, the second none" \
  "$(query "select string_agg(items::text, ',' order by id) from app.job_run where job = 'alert-rules'")" "3,0"
check "rules-concurrent-runs: both runs are recorded ok" \
  "$(query "select string_agg(ok::text, ',' order by id) from app.job_run where job = 'alert-rules'")" "true,true"
check "rules-concurrent-runs: nothing was refused" "$(query "select count(*) from app.alert_refusal")" 0
check "rules-concurrent-runs: no deadlock" \
  "$(if grep -qi "deadlock detected" "$WORK/s1.out" "$WORK/s2.out"; then echo no; else echo yes; fi)" yes
drop_db

# Opening tables (M17, migration 20261031100500; open_table locks the dining_table row FOR UPDATE first, then looks for the client's
# session id and for an open session of the table; the partial unique index table_session_open_uq is the backstop). Fixture, in each
# case's own copy: two waiters (W1, W2) and two tables (T1, T2) of tenant A.
#   open-same-table:   W1 opens T1 with session S1 and is parked before commit; W2 opens T1 with session S2 and waits on the
#                      table row (a row lock, not an advisory lock). After W1 commits, W2 fails with table_already_open: one
#                      open session, S1 (plan T2: the second sees the committed session under read committed).
#   open-same-session: W2 sends the same session id S1 for T1 (a retry from another device): it waits, then answers
#                      created = false (idempotent replay); one session row.
#   open-two-tables:   W1 opens T1 and is parked; W2 opens T2 and must NOT wait: both commit, two open sessions.
#   open-same-session-two-tables:  W1 opens T1 with session S and is parked before commit; W2 opens T2 with the SAME S. Different
#                      tables, so no table lock is shared, and W2's lookup of S does not see the uncommitted row: its insert
#                      waits on the primary key. After W1 commits W2 gets unique_violation (table_session_pkey), the exception
#                      branch of open_table, and fails with session_id_conflict (not table_already_open). One row with id S.
OT_W1_AUTH=d0000000-0000-4000-8000-000000001701
OT_W2_AUTH=d0000000-0000-4000-8000-000000001702
OT_W1=d1000000-0000-4000-8000-000000001701
OT_W2=d1000000-0000-4000-8000-000000001702
OT_T1=13000000-0000-4000-8000-000000001701
OT_T2=13000000-0000-4000-8000-000000001702
OT_S1=14000000-0000-4000-8000-000000001701
OT_S2=14000000-0000-4000-8000-000000001702
WAITER1="set local role authenticated;
select set_config('request.jwt.claims', json_build_object('sub', '$OT_W1_AUTH',
  'role', 'authenticated', 'tenant_id', '$TENANT_A', 'app_role', 'waiter')::text, true);"
WAITER2="set local role authenticated;
select set_config('request.jwt.claims', json_build_object('sub', '$OT_W2_AUTH',
  'role', 'authenticated', 'tenant_id', '$TENANT_A', 'app_role', 'waiter')::text, true);"
ot_setup() {
  query "insert into auth.users (id, email) values ('$OT_W1_AUTH', 'waiter-1@example.test'), ('$OT_W2_AUTH', 'waiter-2@example.test');
    insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
      ('$OT_W1', '$TENANT_A', '$OT_W1_AUTH', 'waiter', 'Cameriere Demo'),
      ('$OT_W2', '$TENANT_A', '$OT_W2_AUTH', 'waiter', 'Cameriere Due Demo');
    insert into public.dining_table (id, tenant_id, name, position, created_by, updated_by) values
      ('$OT_T1', '$TENANT_A', 'Tavolo 1 (demo)', 1, '$OWNER_USER', '$OWNER_USER'),
      ('$OT_T2', '$TENANT_A', 'Tavolo 2 (demo)', 2, '$OWNER_USER', '$OWNER_USER');" >/dev/null
}
ot_no_deadlock() { if grep -qi "deadlock detected" "$WORK/s1.out" "$WORK/s2.out"; then echo no; else echo yes; fi; }

CASE=open-same-table
fresh_db open_same_table
ot_setup
two_sessions_as "$WAITER1" "select public.open_table('$OT_T1', '$OT_S1', 4);" \
  "$WAITER2" "select public.open_table('$OT_T1', '$OT_S2', 2);"
check "open-same-table: the first opening commits" "$rc1" 0
check "open-same-table: the second opening waited for the first" "$s2_blocked" 1
check "open-same-table: on the table row, not on an advisory lock" "$s2_advisory" 0
check "open-same-table: the second opening fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "open-same-table: with table_already_open" "$(failed_with "$WORK/s2.out" table_already_open)" yes
check "open-same-table: one open session on the table" \
  "$(query "select count(*) from public.table_session where dining_table_id = '$OT_T1' and closed_at is null")" 1
check "open-same-table: it is the first waiter's" \
  "$(query "select id || '/' || opened_by || '/' || covers from public.table_session where dining_table_id = '$OT_T1'")" "$OT_S1/$OT_W1/4"
check "open-same-table: no deadlock" "$(ot_no_deadlock)" yes
drop_db

CASE=open-same-session
fresh_db open_same_session
ot_setup
two_sessions_as "$WAITER1" "select public.open_table('$OT_T1', '$OT_S1', 4);" \
  "$WAITER2" "insert into race.result select 's2', public.open_table('$OT_T1', '$OT_S1', 4)::text;"
check "open-same-session: the first opening commits" "$rc1" 0
check "open-same-session: the retry waited for the first" "$s2_blocked" 1
check "open-same-session: on the table row, not on an advisory lock" "$s2_advisory" 0
check "open-same-session: the retry commits" "$rc2" 0
check "open-same-session: and answers created = false (replay)" "$(query "select value::jsonb ->> 'created' from race.result where label = 's2'")" false
check "open-same-session: the replay shows the original opener" \
  "$(query "select value::jsonb -> 'session' -> 'waiter' ->> 'id' from race.result where label = 's2'")" "$OT_W1"
check "open-same-session: one session row" "$(query "select count(*) from public.table_session where dining_table_id = '$OT_T1'")" 1
check "open-same-session: no deadlock" "$(ot_no_deadlock)" yes
drop_db

CASE=open-two-tables
fresh_db open_two_tables
ot_setup
two_sessions_as "$WAITER1" "select public.open_table('$OT_T1', '$OT_S1', 4);" \
  "$WAITER2" "select public.open_table('$OT_T2', '$OT_S2', 2);"
check "open-two-tables: the first opening commits" "$rc1" 0
check "open-two-tables: the second opening commits" "$rc2" 0
check "open-two-tables: the second did not wait (different tables)" "$s2_blocked" 0
check "open-two-tables: two open sessions" "$(query "select count(*) from public.table_session where closed_at is null")" 2
check "open-two-tables: one per table" \
  "$(query "select string_agg(dining_table_id::text || '=' || id::text, ',' order by dining_table_id) from public.table_session")" "$OT_T1=$OT_S1,$OT_T2=$OT_S2"
check "open-two-tables: no deadlock" "$(ot_no_deadlock)" yes
drop_db

CASE=open-same-session-two-tables
fresh_db open_same_session_two_tables
ot_setup
two_sessions_as "$WAITER1" "select public.open_table('$OT_T1', '$OT_S1', 4);" \
  "$WAITER2" "select public.open_table('$OT_T2', '$OT_S1', 2);"
check "open-same-session-two-tables: the first opening commits" "$rc1" 0
check "open-same-session-two-tables: the second waited (on the primary key)" "$s2_blocked" 1
check "open-same-session-two-tables: not on an advisory lock" "$s2_advisory" 0
check "open-same-session-two-tables: the second opening fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "open-same-session-two-tables: with session_id_conflict" "$(failed_with "$WORK/s2.out" session_id_conflict)" yes
check "open-same-session-two-tables: not as table_already_open" "$(failed_with "$WORK/s2.out" table_already_open)" no
check "open-same-session-two-tables: exactly one row with the id" \
  "$(query "select count(*) from public.table_session where id = '$OT_S1'")" 1
check "open-same-session-two-tables: it is the first waiter's, on T1" \
  "$(query "select dining_table_id || '/' || opened_by || '/' || covers from public.table_session where id = '$OT_S1'")" "$OT_T1/$OT_W1/4"
check "open-same-session-two-tables: T2 stays free" "$(query "select count(*) from public.table_session where dining_table_id = '$OT_T2'")" 0
check "open-same-session-two-tables: no deadlock" "$(ot_no_deadlock)" yes
drop_db

# Order entry (M18, migrations 20261101100300 and 20261101100400; add_order_line takes the session row FOR SHARE, then the live
# batch rows of the dish FOR SHARE, then reads the availability in a new statement; update_order_line takes the session FOR SHARE and
# the line FOR UPDATE; discard_batch takes the batch row FOR UPDATE). Fixture, in each case's own copy: the M17 waiters and tables
# (ot_setup), the M15 batch of 10 portions (ba_setup) of the beef-only recipe, a stew plate that uses 1 porz of it, a stew menu
# item (14,00), open sessions S1 (table T1) and S2 (table T2) and a draft line L1 of 1 portion on S1 entered by W1 at 10:00.
#   edit-later-first:   W1 edits L1 at 10:02 (note) and is parked before commit; W2 edits it at 10:01 (qty 2) and waits on the line
#                       row. After W1 commits, W2 gets the result {conflict: {reason: stale}} (no error, nothing written); L1 has W1's note and qty 1 (nothing of W2's).
#   edit-earlier-first: W1 edits L1 at 10:01 (qty 2) and is parked; W2 edits it at 10:02 (note) and waits; after the commit both
#                       are applied: qty 2 (W1's) and W2's note, updated by W2 at 10:02.
#   add-vs-discard:     the chef discards all 10 portions and is parked (it holds the batch row FOR UPDATE); W1 adds the stew and
#                       waits on that row. After the commit the add fails with item_unavailable (it reads the availability AFTER
#                       its lock, plan T2); no line was written.
#   add-then-discard:   W1 adds the stew and is parked (it holds the batch row FOR SHARE); the chef's discard waits on the batch
#                       row; after the commit the line exists and the batch is discarded.
#   add-same-line:      W1 adds with the line id N and is parked; W2 adds with the same id N and waits on the primary-key index
#                       (not an advisory lock); after the commit W2 answers created = false (replay); one row.
#   adds-no-wait:       W1 adds the stew on S1 and is parked; W2 adds the stew on S2 and must NOT wait (shared locks do not
#                       conflict): both commit, two new lines.
OE_PLATE=ec180000-0000-4000-8000-000000180001
OE_PLATE_REC=ed180000-0000-4000-8000-000000180001
OE_ITEM=11180000-0000-4000-8000-000000180001
OE_S1=14180000-0000-4000-8000-000000180001
OE_S2=14180000-0000-4000-8000-000000180002
OE_L1=e1180000-0000-4000-8000-000000180001
OE_LN=e1180000-0000-4000-8000-000000180002
OE_LM=e1180000-0000-4000-8000-000000180003
oe_setup() {
  ot_setup
  ba_setup
  query "insert into public.recipe_key (id, tenant_id, type, current_version, name_norm, created_by)
      values ('$OE_PLATE', '$TENANT_A', 'plate', 1, 'spezzatino con polenta ordini (demo)', '$OWNER_USER');
    insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, created_by)
      values ('$OE_PLATE_REC', '$TENANT_A', '$OE_PLATE', 1, '2026-10-01T00:00Z', 'Spezzatino con polenta (demo)', '$OWNER_USER');
    insert into public.recipe_line (tenant_id, recipe_id, position, sub_recipe_key, qty, unit, created_by)
      values ('$TENANT_A', '$OE_PLATE_REC', 1, '$BT_KEY_BEEF', 1, 'porz', '$OWNER_USER');
    insert into public.menu_item (id, tenant_id, name, category, course_default, recipe_key, created_by, updated_by)
      values ('$OE_ITEM', '$TENANT_A', 'Spezzatino con polenta (demo)', 'Secondi', 'secondi', '$OE_PLATE', '$OWNER_USER', '$OWNER_USER');
    insert into public.menu_item_price (tenant_id, menu_item_id, price, vat_rate, valid_from, created_by)
      values ('$TENANT_A', '$OE_ITEM', 14, 10, '2026-10-01T00:00Z', '$OWNER_USER');
    insert into public.table_session (id, tenant_id, dining_table_id, table_name, covers, opened_by, business_date, created_by, updated_by) values
      ('$OE_S1', '$TENANT_A', '$OT_T1', 'Tavolo 1 (demo)', 4, '$OWNER_USER', '2026-10-24', '$OWNER_USER', '$OWNER_USER'),
      ('$OE_S2', '$TENANT_A', '$OT_T2', 'Tavolo 2 (demo)', 2, '$OWNER_USER', '2026-10-24', '$OWNER_USER', '$OWNER_USER');
    insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, unit_price, vat_rate, price_source, client_updated_at, created_by, updated_by)
      values ('$OE_L1', '$TENANT_A', '$OE_S1', '$OE_ITEM', 'secondi', 1, 14, 10, 'menu', '2026-10-24T10:00:00Z', '$OT_W1', '$OT_W1');" >/dev/null
}
oe_add() { # oe_add <session> <line id>
  echo "select public.add_order_line('$1', '{\"lineId\":\"$2\",\"menuItemId\":\"$OE_ITEM\",\"clientUpdatedAt\":\"2026-10-24T10:00:00Z\"}'::jsonb);"
}
oe_upd() { # oe_upd <instant> <json fields>
  echo "select public.update_order_line('$OE_L1', '{\"clientUpdatedAt\":\"$1\",$2}'::jsonb);"
}
oe_line() { query "select qty || '/' || coalesce(note, 'null') || '/' || updated_by || '/' || to_char(client_updated_at at time zone 'utc', 'HH24:MI') from public.order_line where id = '$OE_L1'"; }

CASE=edit-later-first
fresh_db edit_later_first
oe_setup
two_sessions_as "$WAITER1" "$(oe_upd 2026-10-24T10:02:00Z '"note":"ben cotto"')" "$WAITER2" "$(oe_upd 2026-10-24T10:01:00Z '"qty":2')"
check "edit-later-first: W1's edit at 10:02 commits" "$rc1" 0
check "edit-later-first: W2's earlier edit waited on the line row" "$s2_blocked" 1
check "edit-later-first: not on an advisory lock" "$s2_advisory" 0
check "edit-later-first: W2's edit does not raise (a conflict is a result)" "$rc2" 0
check "edit-later-first: it answers with a conflict" "$(failed_with "$WORK/s2.out" '"conflict"')" yes
check "edit-later-first: whose reason is stale" "$(failed_with "$WORK/s2.out" '"reason": "stale"')" yes
check "edit-later-first: no ERROR line, so no DETAIL in the logs" "$(failed_with "$WORK/s2.out" 'ERROR')" no
check "edit-later-first: the line has W1's note, qty 1 and W1 as editor, at 10:02" "$(oe_line)" "1.0/ben cotto/$OT_W1/10:02"
check "edit-later-first: no deadlock" "$(ot_no_deadlock)" yes
drop_db

CASE=edit-earlier-first
fresh_db edit_earlier_first
oe_setup
two_sessions_as "$WAITER1" "$(oe_upd 2026-10-24T10:01:00Z '"qty":2')" "$WAITER2" "$(oe_upd 2026-10-24T10:02:00Z '"note":"ben cotto"')"
check "edit-earlier-first: W1's edit at 10:01 commits" "$rc1" 0
check "edit-earlier-first: W2's later edit waited on the line row" "$s2_blocked" 1
check "edit-earlier-first: not on an advisory lock" "$s2_advisory" 0
check "edit-earlier-first: W2's edit commits" "$rc2" 0
check "edit-earlier-first: the line has W1's qty, W2's note, W2 as editor, at 10:02" "$(oe_line)" "2.0/ben cotto/$OT_W2/10:02"
check "edit-earlier-first: no deadlock" "$(ot_no_deadlock)" yes
drop_db

CASE=add-vs-discard
fresh_db add_vs_discard
oe_setup
check "add-vs-discard: the fixture batch has 10 portions" "$(ba_remaining $BA_BATCH)" 10.0000
two_sessions_as "$CHEF" "select public.discard_batch('$BA_BATCH', 10, 'spoilage');" "$WAITER1" "$(oe_add $OE_S1 $OE_LN)"
check "add-vs-discard: the chef's discard commits" "$rc1" 0
check "add-vs-discard: the waiter's add waited on the batch row" "$s2_blocked" 1
check "add-vs-discard: on a row lock, not an advisory lock" "$s2_advisory" 0
check "add-vs-discard: the add fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "add-vs-discard: with item_unavailable" "$(failed_with "$WORK/s2.out" item_unavailable)" yes
check "add-vs-discard: for no_portions" "$(failed_with "$WORK/s2.out" no_portions)" yes
check "add-vs-discard: no new line was written (only L1 is there)" "$(query "select count(*) from public.order_line")" 1
check "add-vs-discard: the batch is discarded" "$(query "select state from public.batch where id = '$BA_BATCH'")" discarded
check "add-vs-discard: no deadlock" "$(ot_no_deadlock)" yes
drop_db

CASE=add-then-discard
fresh_db add_then_discard
oe_setup
two_sessions_as "$WAITER1" "$(oe_add $OE_S1 $OE_LN)" "$CHEF" "select public.discard_batch('$BA_BATCH', 10, 'spoilage');"
check "add-then-discard: the waiter's add commits" "$rc1" 0
check "add-then-discard: the chef's discard waited on the batch row (held FOR SHARE by the add)" "$s2_blocked" 1
check "add-then-discard: on a row lock, not an advisory lock" "$s2_advisory" 0
check "add-then-discard: the discard commits" "$rc2" 0
check "add-then-discard: the line exists" "$(query "select count(*) from public.order_line where id = '$OE_LN'")" 1
check "add-then-discard: the batch is discarded" "$(query "select state from public.batch where id = '$BA_BATCH'")" discarded
check "add-then-discard: all 10 portions were discarded" "$(ba_remaining $BA_BATCH)" 0.0000
check "add-then-discard: no deadlock" "$(ot_no_deadlock)" yes
drop_db

CASE=add-same-line
fresh_db add_same_line
oe_setup
two_sessions_as "$WAITER1" "$(oe_add $OE_S1 $OE_LN)" "$WAITER1" "insert into race.result select 's2', public.add_order_line('$OE_S1', '{\"lineId\":\"$OE_LN\",\"menuItemId\":\"$OE_ITEM\",\"clientUpdatedAt\":\"2026-10-24T10:00:00Z\"}'::jsonb)::text;"
check "add-same-line: the first add commits" "$rc1" 0
check "add-same-line: the second add waited on the primary-key index" "$s2_blocked" 1
check "add-same-line: not on an advisory lock" "$s2_advisory" 0
check "add-same-line: the second add commits" "$rc2" 0
check "add-same-line: and answers created = false (replay)" "$(query "select value::jsonb ->> 'created' from race.result where label = 's2'")" false
check "add-same-line: one row for the line id" "$(query "select count(*) from public.order_line where id = '$OE_LN'")" 1
check "add-same-line: no deadlock" "$(ot_no_deadlock)" yes
drop_db

CASE=adds-no-wait
fresh_db adds_no_wait
oe_setup
two_sessions_as "$WAITER1" "$(oe_add $OE_S1 $OE_LN)" "$WAITER2" "$(oe_add $OE_S2 $OE_LM)"
check "adds-no-wait: the first add commits" "$rc1" 0
check "adds-no-wait: the second add commits" "$rc2" 0
check "adds-no-wait: the second did not wait (shared locks do not conflict)" "$s2_blocked" 0
check "adds-no-wait: two new lines, one per session" \
  "$(query "select string_agg(id::text || '=' || table_session_id::text, ',' order by id) from public.order_line where id <> '$OE_L1'")" "$OE_LN=$OE_S1,$OE_LM=$OE_S2"
check "adds-no-wait: no deadlock" "$(ot_no_deadlock)" yes
drop_db

# Firing and voids (M19, migrations 20261106100200 and 20261106100300; fire_course takes the session row FOR SHARE, its lines FOR UPDATE
# in id order, the ingredient stock locks, then the batch rows of the plates' keys FOR UPDATE; void_line takes the session FOR SHARE and
# the line FOR UPDATE, then the stock locks and the batch rows). Fixture, in each case's own copy: the M17 waiters and tables (ot_setup),
# the M14 stock with 20 kg of beef (bt_setup), two stew batches A (BA_BATCH) and B (FR_B) of 10 portions each (1,7 kg productions of the
# beef-only recipe, A first so A expires first), a stew plate = 1 porz of that recipe + 100 g of onion (the stock lock the fire takes), a stew
# menu item, open sessions S1 and S2 and two draft lines L1 and L2 of 1 portion on S1.
#   fire-twice:       W1 fires L1 and L2 and is parked; W2 fires the same two and waits on the line rows; after the commit W2's reply
#                     skips both (already_fired); one consume set (2 rows), nothing fired twice.
#   fire-vs-edit:     W2 edits L1 to qty 2 and is parked; W1 fires L1 and waits on the line row; the fire takes the line as it is
#                     once locked: 2 portions are taken, not 1.
#   edit-vs-fire:     W1 fires L1 and is parked; W2's edit of L1 waits on the line row and then answers {conflict: fired}; qty stays 1.
#   fire-vs-discard:  the chef discards all of A and is parked (it holds A FOR UPDATE); W1 fires L1 and waits on the batch row; after
#                     the commit the fire takes its portion from B (plan T1: A is discarded when the candidates are read).
#   discard-vs-fire:  W1 fires L1 and is parked (it holds A and B FOR UPDATE; A has 9 left); the chef discards 10 of A and waits on
#                     the batch row; after the commit the discard fails with portions_insufficient.
#   void-vs-fire:     W2 voids the draft L1 and is parked; W1 fires L1 and waits on the line row, then skips it (voided); no movement.
#   fire-then-void:   W1 fires L1 and is parked; W2 voids L1 and waits on the line row; after the commit the void finds the fired line:
#                     one reversal and one waste row per consume row, and a mirrored pair for the onion.
#   add-vs-fire:      one portion is left (A 1, B discarded); W1 fires L1 and is parked (A FOR UPDATE); W2 adds the stew on S2 and waits
#                     on A (FOR SHARE); after the commit the add fails with item_unavailable (no_portions): no line written.
#   fire-crossed:     a second plate uses a ragù batch; W1 fires (stew, ragù) on S1 and is parked; W2 fires (ragù, stew) on S2; lines were
#                     created in opposite orders. The stock lock of the onion serialises them first and the batches are locked in id
#                     order, so both commit and no deadlock is reported.
#   fire-vs-produce:  the chef produces a batch of the beef-and-onion recipe and is parked holding the stock locks of beef and onion;
#                     W1 fires L1 (needs onion) and waits on the stock lock (an advisory lock); it commits after the production.
FR_L2=e1190000-0000-4000-8000-000000190002
FR_L3=e1190000-0000-4000-8000-000000190003
FR_LR1=e1190000-0000-4000-8000-000000190011
FR_LR2=e1190000-0000-4000-8000-000000190012
FR_LS2=e1190000-0000-4000-8000-000000190013
FR_RAGU_PLATE=ec190000-0000-4000-8000-000000190001
FR_RAGU_REC=ed190000-0000-4000-8000-000000190001
FR_RAGU_ITEM=11190000-0000-4000-8000-000000190001
FR_B=
fr_setup() {
  ot_setup
  bt_setup 20
  as_run "$CHEF" "$(bt_produce $BT_REC_BEEF 2 "$(bt_input $BT_BEEF 1.7)")"
  BA_BATCH=$(query "select id from public.batch order by lot_seq limit 1")
  as_run "$CHEF" "$(bt_produce $BT_REC_BEEF 2 "$(bt_input $BT_BEEF 1.7)")"
  FR_B=$(query "select id from public.batch order by lot_seq desc limit 1")
  query "insert into public.recipe_key (id, tenant_id, type, current_version, name_norm, created_by)
      values ('$OE_PLATE', '$TENANT_A', 'plate', 1, 'spezzatino con polenta fuoco (demo)', '$OWNER_USER'),
             ('$FR_RAGU_PLATE', '$TENANT_A', 'plate', 1, 'tagliatelle al ragu fuoco (demo)', '$OWNER_USER');
    insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, created_by) values
      ('$OE_PLATE_REC', '$TENANT_A', '$OE_PLATE', 1, '2026-10-01T00:00Z', 'Spezzatino con polenta (demo)', '$OWNER_USER'),
      ('$FR_RAGU_REC', '$TENANT_A', '$FR_RAGU_PLATE', 1, '2026-10-01T00:00Z', 'Tagliatelle al ragu (demo)', '$OWNER_USER');
    insert into public.recipe_line (tenant_id, recipe_id, position, sub_recipe_key, ingredient_id, qty, unit, created_by) values
      ('$TENANT_A', '$OE_PLATE_REC', 1, '$BT_KEY_BEEF', null, 1, 'porz', '$OWNER_USER'),
      ('$TENANT_A', '$OE_PLATE_REC', 2, null, '$BT_ONION', 100, 'g', '$OWNER_USER'),
      ('$TENANT_A', '$FR_RAGU_REC', 1, '$BT_KEY_BOTH', null, 1, 'porz', '$OWNER_USER');
    insert into public.menu_item (id, tenant_id, name, category, course_default, recipe_key, created_by, updated_by) values
      ('$OE_ITEM', '$TENANT_A', 'Spezzatino con polenta (demo)', 'Secondi', 'secondi', '$OE_PLATE', '$OWNER_USER', '$OWNER_USER'),
      ('$FR_RAGU_ITEM', '$TENANT_A', 'Tagliatelle al ragu (demo)', 'Primi', 'primi', '$FR_RAGU_PLATE', '$OWNER_USER', '$OWNER_USER');
    insert into public.menu_item_price (tenant_id, menu_item_id, price, vat_rate, valid_from, created_by) values
      ('$TENANT_A', '$OE_ITEM', 14, 10, '2026-10-01T00:00Z', '$OWNER_USER'),
      ('$TENANT_A', '$FR_RAGU_ITEM', 11, 10, '2026-10-01T00:00Z', '$OWNER_USER');
    insert into public.table_session (id, tenant_id, dining_table_id, table_name, covers, opened_by, business_date, created_by, updated_by) values
      ('$OE_S1', '$TENANT_A', '$OT_T1', 'Tavolo 1 (demo)', 4, '$OWNER_USER', '2026-10-24', '$OWNER_USER', '$OWNER_USER'),
      ('$OE_S2', '$TENANT_A', '$OT_T2', 'Tavolo 2 (demo)', 2, '$OWNER_USER', '2026-10-24', '$OWNER_USER', '$OWNER_USER');
    insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, unit_price, vat_rate, price_source, client_updated_at, created_by, updated_by) values
      ('$OE_L1', '$TENANT_A', '$OE_S1', '$OE_ITEM', 'secondi', 1, 14, 10, 'menu', '2026-10-24T10:00:00Z', '$OT_W1', '$OT_W1'),
      ('$FR_L2', '$TENANT_A', '$OE_S1', '$OE_ITEM', 'secondi', 1, 14, 10, 'menu', '2026-10-24T10:00:00Z', '$OT_W1', '$OT_W1');" >/dev/null
}
fr_fire() { # fr_fire <session> <line id>...
  local s=$1 ids=
  shift
  for i in "$@"; do ids="${ids:+$ids,}\"$i\""; done
  echo "select public.fire_course('$s', '{\"lineIds\":[$ids]}'::jsonb);"
}
fr_fire_result() { # like fr_fire, stored for the reply
  local s=$1 ids=
  shift
  for i in "$@"; do ids="${ids:+$ids,}\"$i\""; done
  echo "insert into race.result select 's2', public.fire_course('$s', '{\"lineIds\":[$ids]}'::jsonb)::text;"
}
fr_void() { echo "select public.void_line('$1', '{\"reason\":\"kitchen_error\",\"clientUpdatedAt\":\"2026-10-24T10:30:00Z\"}'::jsonb);"; }
fr_consumed() { query "select coalesce(sum(-portions), 0) from public.batch_movement where type = 'consume' and ref_type = 'order_line' and reverses_id is null and ref_id = '$1'"; }
fr_on() { query "select coalesce(sum(-portions), 0) from public.batch_movement where type = 'consume' and ref_type = 'order_line' and reverses_id is null and batch_id = '$1'"; }
fr_no_deadlock() { if grep -qi "deadlock detected" "$WORK/s1.out" "$WORK/s2.out"; then echo no; else echo yes; fi; }

CASE=fire-twice
fresh_db fire_twice
fr_setup
two_sessions_as "$WAITER1" "$(fr_fire $OE_S1 $OE_L1 $FR_L2)" "$WAITER2" "$(fr_fire_result $OE_S1 $OE_L1 $FR_L2)"
check "fire-twice: W1's fire commits" "$rc1" 0
check "fire-twice: W2's identical fire waited on the line rows" "$s2_blocked" 1
check "fire-twice: on a row lock, not an advisory lock" "$s2_advisory" 0
check "fire-twice: W2's fire commits" "$rc2" 0
check "fire-twice: it fired nothing" "$(query "select jsonb_array_length(value::jsonb -> 'fired') from race.result where label = 's2'")" 0
check "fire-twice: and skipped both lines as already_fired" \
  "$(query "select count(*) from race.result r, jsonb_array_elements(r.value::jsonb -> 'skipped') e where e ->> 'reason' = 'already_fired'")" 2
check "fire-twice: one consume row per line (nothing depleted twice)" "$(query "select count(*) from public.batch_movement where type = 'consume'")" 2
check "fire-twice: A gave both portions" "$(fr_on $BA_BATCH)" 2.0000
check "fire-twice: two cost rows" "$(query "select count(*) from public.order_line_cost")" 2
check "fire-twice: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=fire-vs-edit
fresh_db fire_vs_edit
fr_setup
two_sessions_as "$WAITER2" "$(oe_upd 2026-10-24T10:01:00Z '"qty":2')" "$WAITER1" "$(fr_fire $OE_S1 $OE_L1)"
check "fire-vs-edit: W2's edit commits" "$rc1" 0
check "fire-vs-edit: W1's fire waited on the line row" "$s2_blocked" 1
check "fire-vs-edit: not on an advisory lock" "$s2_advisory" 0
check "fire-vs-edit: the fire commits" "$rc2" 0
check "fire-vs-edit: the line is fired" "$(query "select state from public.order_line where id = '$OE_L1'")" fired
check "fire-vs-edit: it fired as edited: 2 portions, not 1" "$(fr_consumed $OE_L1)" 2.0000
check "fire-vs-edit: the cost is per the edited quantity (2 plates)" "$(query "select count(*) from public.order_line_cost where order_line_id = '$OE_L1'")" 1
check "fire-vs-edit: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=edit-vs-fire
fresh_db edit_vs_fire
fr_setup
two_sessions_as "$WAITER1" "$(fr_fire $OE_S1 $OE_L1)" "$WAITER2" "$(oe_upd 2026-10-24T10:01:00Z '"qty":2')"
check "edit-vs-fire: W1's fire commits" "$rc1" 0
check "edit-vs-fire: W2's edit waited on the line row" "$s2_blocked" 1
check "edit-vs-fire: the edit does not raise (a conflict is a result)" "$rc2" 0
check "edit-vs-fire: it answers conflict fired" "$(failed_with "$WORK/s2.out" '"reason": "fired"')" yes
check "edit-vs-fire: the quantity is still 1 and 1 portion was taken" "$(query "select qty from public.order_line where id = '$OE_L1'")|$(fr_consumed $OE_L1)" "1.0|1.0000"
check "edit-vs-fire: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# P2-0b A3 (sell by weight): a weight edit and a fire of the same weighted draft line. update_order_line locks the line FOR UPDATE like a qty edit, so
# the two serialise on the line row: either the fire sees the edited weight (and fires the line as edited) or the edit gets {conflict: fired}; never
# both, no deadlock. Fixture: fr_setup plus a weighted item (5,50 per etto, 400 g reference, mapped to the stew plate) and a draft weighted line of 1200 g on S1.
FR_WITEM=11190000-0000-4000-8000-000000190021
FR_LW=e1190000-0000-4000-8000-000000190021
FR_WPLATE=ec190000-0000-4000-8000-000000190021
FR_WPLATE_REC=ed190000-0000-4000-8000-000000190021
fr_weight_setup() {
  fr_setup
  query "insert into public.recipe_key (id, tenant_id, type, current_version, name_norm, created_by)
      values ('$FR_WPLATE', '$TENANT_A', 'plate', 1, 'spezzatino a peso fuoco (demo)', '$OWNER_USER');
    insert into public.recipe (id, tenant_id, recipe_key, version, valid_from, name, created_by)
      values ('$FR_WPLATE_REC', '$TENANT_A', '$FR_WPLATE', 1, '2026-10-01T00:00Z', 'Spezzatino a peso (demo)', '$OWNER_USER');
    insert into public.recipe_line (tenant_id, recipe_id, position, sub_recipe_key, ingredient_id, qty, unit, created_by) values
      ('$TENANT_A', '$FR_WPLATE_REC', 1, '$BT_KEY_BEEF', null, 1, 'porz', '$OWNER_USER'),
      ('$TENANT_A', '$FR_WPLATE_REC', 2, null, '$BT_ONION', 100, 'g', '$OWNER_USER');
    insert into public.menu_item (id, tenant_id, name, category, course_default, recipe_key, created_by, updated_by)
      values ('$FR_WITEM', '$TENANT_A', 'Spezzatino a peso (demo)', 'Secondi', 'secondi', '$FR_WPLATE', '$OWNER_USER', '$OWNER_USER');
    insert into public.menu_item_price (tenant_id, menu_item_id, price, price_unit, portion_weight_g, vat_rate, valid_from, created_by)
      values ('$TENANT_A', '$FR_WITEM', 5.5, 'etto', 400, 10, '2026-10-01T00:00Z', '$OWNER_USER');
    insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, unit_price, vat_rate, price_source, client_updated_at, weight_g, price_per_100g, portion_weight_g, created_by, updated_by)
      values ('$FR_LW', '$TENANT_A', '$OE_S1', '$FR_WITEM', 'secondi', 1, 66.00, 10, 'menu', '2026-10-24T10:00:00Z', 1200, 5.50, 400, '$OT_W1', '$OT_W1');" >/dev/null
}
fr_wupd() { # fr_wupd <instant> <grams>
  echo "select public.update_order_line('$FR_LW', '{\"clientUpdatedAt\":\"$1\",\"weightG\":$2}'::jsonb);"
}
fr_wline() { query "select state || '/' || weight_g || '/' || unit_price from public.order_line where id = '$FR_LW'"; }

CASE=weight_edit_vs_fire
fresh_db weight_edit_then_fire
fr_weight_setup
two_sessions_as "$WAITER2" "$(fr_wupd 2026-10-24T10:01:00Z 1300)" "$WAITER1" "$(fr_fire $OE_S1 $FR_LW)"
check "weight_edit_vs_fire (a): W2's weight edit commits" "$rc1" 0
check "weight_edit_vs_fire (a): W1's fire waited on the line row" "$s2_blocked" 1
check "weight_edit_vs_fire (a): not on an advisory lock" "$s2_advisory" 0
check "weight_edit_vs_fire (a): the fire commits" "$rc2" 0
check "weight_edit_vs_fire (a): the line fired as edited: 1300 g at 71,50" "$(fr_wline)" "fired/1300/71.50"
check "weight_edit_vs_fire (a): it depleted the edited weight: 1300 / 400 = 3,25 portions" "$(fr_consumed $FR_LW)" 3.2500
check "weight_edit_vs_fire (a): no deadlock" "$(fr_no_deadlock)" yes
drop_db

fresh_db weight_fire_then_edit
fr_weight_setup
two_sessions_as "$WAITER1" "$(fr_fire $OE_S1 $FR_LW)" "$WAITER2" "$(fr_wupd 2026-10-24T10:01:00Z 1300)"
check "weight_edit_vs_fire (b): W1's fire commits" "$rc1" 0
check "weight_edit_vs_fire (b): W2's weight edit waited on the line row" "$s2_blocked" 1
check "weight_edit_vs_fire (b): the edit does not raise (a conflict is a result)" "$rc2" 0
check "weight_edit_vs_fire (b): it answers conflict fired" "$(failed_with "$WORK/s2.out" '"reason": "fired"')" yes
check "weight_edit_vs_fire (b): the weight and the price are the ones fired" "$(fr_wline)" "fired/1200/66.00"
check "weight_edit_vs_fire (b): it depleted the fired weight: 1200 / 400 = 3 portions" "$(fr_consumed $FR_LW)" 3.0000
check "weight_edit_vs_fire (b): no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=fire-vs-discard
fresh_db fire_vs_discard
fr_setup
check "fire-vs-discard: A has 10 portions" "$(ba_remaining $BA_BATCH)" 10.0000
two_sessions_as "$CHEF" "select public.discard_batch('$BA_BATCH', 10, 'spoilage');" "$WAITER1" "$(fr_fire $OE_S1 $OE_L1)"
check "fire-vs-discard: the chef's discard commits" "$rc1" 0
check "fire-vs-discard: the fire waited on the batch row" "$s2_blocked" 1
check "fire-vs-discard: on a row lock, not an advisory lock" "$s2_advisory" 0
check "fire-vs-discard: the fire commits" "$rc2" 0
check "fire-vs-discard: A (discarded) gave nothing" "$(fr_on $BA_BATCH)" 0
check "fire-vs-discard: the portion came from B" "$(fr_on $FR_B)" 1.0000
check "fire-vs-discard: no shortage alert (the portion existed)" "$(query "select count(*) from public.alert where kind = 'negative_stock' and entity_type = 'recipe_key'")" 0
check "fire-vs-discard: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=discard-vs-fire
fresh_db discard_vs_fire
fr_setup
two_sessions_as "$WAITER1" "$(fr_fire $OE_S1 $OE_L1)" "$CHEF" "select public.discard_batch('$BA_BATCH', 10, 'spoilage');"
check "discard-vs-fire: W1's fire commits" "$rc1" 0
check "discard-vs-fire: the chef's discard waited on A's row" "$s2_blocked" 1
check "discard-vs-fire: on a row lock, not an advisory lock" "$s2_advisory" 0
check "discard-vs-fire: the discard fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "discard-vs-fire: with portions_insufficient (it reads the portions after its lock)" "$(failed_with "$WORK/s2.out" portions_insufficient)" yes
check "discard-vs-fire: A has 9 portions left" "$(ba_remaining $BA_BATCH)" 9.0000
check "discard-vs-fire: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=void-vs-fire
fresh_db void_vs_fire
fr_setup
two_sessions_as "$WAITER2" "$(fr_void $OE_L1)" "$WAITER1" "$(fr_fire_result $OE_S1 $OE_L1)"
check "void-vs-fire: W2's void of the draft commits" "$rc1" 0
check "void-vs-fire: W1's fire waited on the line row" "$s2_blocked" 1
check "void-vs-fire: the fire commits" "$rc2" 0
check "void-vs-fire: it skipped the line as voided" "$(query "select e ->> 'reason' from race.result r, jsonb_array_elements(r.value::jsonb -> 'skipped') e")" voided
check "void-vs-fire: nothing was fired" "$(query "select jsonb_array_length(value::jsonb -> 'fired') from race.result where label = 's2'")" 0
check "void-vs-fire: no movement in either ledger" \
  "$(query "select (select count(*) from public.batch_movement where ref_type in ('order_line', 'order_void')) + (select count(*) from public.stock_movement where ref_type in ('order_line', 'order_void'))")" 0
check "void-vs-fire: no cost row" "$(query "select count(*) from public.order_line_cost")" 0
check "void-vs-fire: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=fire-then-void
fresh_db fire_then_void
fr_setup
two_sessions_as "$WAITER1" "$(fr_fire $OE_S1 $OE_L1)" "$WAITER2" "$(fr_void $OE_L1)"
check "fire-then-void: W1's fire commits" "$rc1" 0
check "fire-then-void: W2's void waited on the line row" "$s2_blocked" 1
check "fire-then-void: the void commits" "$rc2" 0
check "fire-then-void: the line is voided and was fired" "$(query "select state || '/' || (fired_at is not null) from public.order_line where id = '$OE_L1'")" "voided/true"
check "fire-then-void: batch rows: consume, reversal, waste" \
  "$(query "select string_agg(type::text || ':' || ref_type, ',' order by ref_type, type::text) from public.batch_movement where ref_id = '$OE_L1'")" "consume:order_line,consume:order_void,waste:order_void"
check "fire-then-void: onion rows: consumption, reversal, waste" \
  "$(query "select string_agg(type::text || ':' || ref_type, ',' order by ref_type, type::text) from public.stock_movement where ref_id = '$OE_L1'")" "consumption:order_line,consumption:order_void,waste:order_void"
check "fire-then-void: A is not restored (9 portions)" "$(ba_remaining $BA_BATCH)" 9.0000
check "fire-then-void: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=add-vs-fire
fresh_db add_vs_fire
fr_setup
as_run "$CHEF" "select public.discard_batch('$BA_BATCH', 9, 'spoilage');"
as_run "$CHEF" "select public.discard_batch('$FR_B', 10, 'spoilage');"
check "add-vs-fire: one portion is left in all" "$(ba_remaining $BA_BATCH)" 1.0000
two_sessions_as "$WAITER1" "$(fr_fire $OE_S1 $OE_L1)" "$WAITER2" "$(oe_add $OE_S2 $OE_LN)"
check "add-vs-fire: W1's fire commits" "$rc1" 0
check "add-vs-fire: W2's add waited on A's row (FOR SHARE against FOR UPDATE)" "$s2_blocked" 1
check "add-vs-fire: on a row lock, not an advisory lock" "$s2_advisory" 0
check "add-vs-fire: the add fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "add-vs-fire: with item_unavailable (it reads the portions after its lock)" "$(failed_with "$WORK/s2.out" item_unavailable)" yes
check "add-vs-fire: no line was written" "$(query "select count(*) from public.order_line where id = '$OE_LN'")" 0
check "add-vs-fire: A gave its last portion" "$(ba_remaining $BA_BATCH)" 0.0000
check "add-vs-fire: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=fire-crossed
fresh_db fire_crossed
fr_setup
as_run "$CHEF" "$(bt_produce $BT_REC_BOTH 6 "$(bt_input $BT_BEEF 5)" "$(bt_input $BT_ONION 1)")"
query "insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, unit_price, vat_rate, price_source, client_updated_at, created_by, updated_by) values
    ('$FR_LR1', '$TENANT_A', '$OE_S1', '$FR_RAGU_ITEM', 'primi', 1, 11, 10, 'menu', '2026-10-24T10:00:00Z', '$OT_W1', '$OT_W1'),
    ('$FR_LS2', '$TENANT_A', '$OE_S2', '$OE_ITEM', 'secondi', 1, 14, 10, 'menu', '2026-10-24T10:00:00Z', '$OT_W2', '$OT_W2'),
    ('$FR_LR2', '$TENANT_A', '$OE_S2', '$FR_RAGU_ITEM', 'primi', 1, 11, 10, 'menu', '2026-10-24T10:00:00Z', '$OT_W2', '$OT_W2');" >/dev/null
two_sessions_as "$WAITER1" "$(fr_fire $OE_S1 $OE_L1 $FR_LR1)" "$WAITER2" "$(fr_fire $OE_S2 $FR_LR2 $FR_LS2)"
check "fire-crossed: the first fire (stew, ragù) commits" "$rc1" 0
check "fire-crossed: the second fire (ragù, stew) commits" "$rc2" 0
check "fire-crossed: the second queued behind the first (the onion stock lock)" "$s2_blocked" 1
check "fire-crossed: four lines are fired" "$(query "select count(*) from public.order_line where fired_at is not null")" 4
check "fire-crossed: four cost rows" "$(query "select count(*) from public.order_line_cost")" 4
check "fire-crossed: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=fire-vs-produce
fresh_db fire_vs_produce
fr_setup
two_sessions_as "$CHEF" "$(bt_produce $BT_REC_BOTH 6 "$(bt_input $BT_BEEF 5)" "$(bt_input $BT_ONION 1)")" "$WAITER1" "$(fr_fire $OE_S1 $OE_L1)"
check "fire-vs-produce: the chef's production commits" "$rc1" 0
check "fire-vs-produce: the fire waited" "$s2_blocked" 1
check "fire-vs-produce: on the onion stock lock (an advisory lock)" "$s2_advisory" 1
check "fire-vs-produce: the fire commits after it" "$rc2" 0
check "fire-vs-produce: the line is fired and its onion taken (0,1 kg)" "$(query "select -sum(qty) from public.stock_movement where ref_id = '$OE_L1' and type = 'consumption'")" 0.1000
check "fire-vs-produce: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# Review fix (migration 20261106100700): a batch produced WHILE a fire runs. The fire locks the batches it may touch before it
# depletes anything (app.lock_fire_batches) and depletes only from those (app.deplete_line_batches gets the locked ids), so a batch
# that commits in between is not consumed without a row lock (that would be unserialised against a discard and a deadlock against
# another fire). A test-only trigger on batch_movement parks the fire right after its first consume (the ragù line, processed
# first); the chef produces the stew while it waits; the stew key is depleted (both batches discarded), so its line is a shortage.
#   fire-vs-produce-mid-fire:  the new stew batch N is untouched by that fire (the shortage goes on the newest non-discarded batch
#                              it had locked, B); the NEXT fire of a stew line consumes from N.
FR_LRM=e1190000-0000-4000-8000-000000190021
FR_LSM=e1190000-0000-4000-8000-000000190022
FR_LSN=e1190000-0000-4000-8000-000000190023

CASE=fire-vs-produce-mid-fire
fresh_db fire_vs_produce_mid_fire
fr_setup
as_run "$CHEF" "$(bt_produce $BT_REC_BOTH 6 "$(bt_input $BT_BEEF 5)" "$(bt_input $BT_ONION 1)")"
as_run "$CHEF" "select public.discard_batch('$BA_BATCH', 10, 'spoilage');"
as_run "$CHEF" "select public.discard_batch('$FR_B', 10, 'spoilage');"
query "create table race.gate2 (open boolean);
  create function race.pause_after_ragu() returns trigger language plpgsql as \$f\$
  begin
    if new.type = 'consume' and new.ref_type = 'order_line' and new.ref_id = '$FR_LRM' then
      while not exists (select 1 from race.gate2) loop perform pg_sleep(0.02); end loop;
    end if;
    return new;
  end \$f\$;
  create trigger race_pause_after_ragu before insert on public.batch_movement for each row execute function race.pause_after_ragu();
  insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, unit_price, vat_rate, price_source, client_updated_at, created_by, updated_by) values
    ('$FR_LRM', '$TENANT_A', '$OE_S1', '$FR_RAGU_ITEM', 'primi', 1, 11, 10, 'menu', '2026-10-24T10:00:00Z', '$OT_W1', '$OT_W1'),
    ('$FR_LSM', '$TENANT_A', '$OE_S1', '$OE_ITEM', 'secondi', 1, 14, 10, 'menu', '2026-10-24T10:00:00Z', '$OT_W1', '$OT_W1'),
    ('$FR_LSN', '$TENANT_A', '$OE_S2', '$OE_ITEM', 'secondi', 1, 14, 10, 'menu', '2026-10-24T10:00:00Z', '$OT_W2', '$OT_W2');" >/dev/null
# s1 fires the ragù line and the stew line in one call and parks inside the transaction after the ragù consume.
PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $WAITER1 $(fr_fire $OE_S1 $FR_LRM $FR_LSM) commit;" >"$WORK/s1.out" 2>&1 &
s1=$!
parked s1 "$s1"
# While it waits, the chef produces a new stew batch and commits.
as_run "$CHEF" "$(bt_produce $BT_REC_BEEF 2 "$(bt_input $BT_BEEF 1.7)")"
FR_N=$(query "select id from public.batch where recipe_key = '$BT_KEY_BEEF' order by lot_seq desc limit 1")
query "insert into race.gate2 values (true)" >/dev/null
rc1=0
wait "$s1" || rc1=$?
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "fire-vs-produce-mid-fire: the fire commits" "$rc1" 0
check "fire-vs-produce-mid-fire: N is a new batch (not A, not B)" "$([ "$FR_N" != "$BA_BATCH" ] && [ "$FR_N" != "$FR_B" ] && echo yes || echo no)" yes
check "fire-vs-produce-mid-fire: the new batch is untouched by that fire" "$(fr_on $FR_N)" 0
check "fire-vs-produce-mid-fire: the stew shortage went on the batch the fire had locked (B, the newest non-discarded it saw)" "$(fr_on $FR_B)" 1.0000
check "fire-vs-produce-mid-fire: N still holds its 10 portions" "$(ba_remaining $FR_N)" 10.0000
S1=$WORK/s1.out
check "fire-vs-produce-mid-fire: a negative_stock alert for the stew key was raised" \
  "$(query "select count(*) from public.alert where kind = 'negative_stock' and entity_type = 'recipe_key' and entity_id = '$BT_KEY_BEEF'")" 1
as_run "$WAITER2" "$(fr_fire $OE_S2 $FR_LSN)"
check "fire-vs-produce-mid-fire: the next fire uses N" "$(fr_on $FR_N)" 1.0000
check "fire-vs-produce-mid-fire: no deadlock" "$(grep -qi 'deadlock detected' "$S1" && echo no || echo yes)" yes
drop_db

# Offline queue (M20, migration 20261109100100; apply_op takes an advisory lock on (tenant, op id) FIRST, before anything the procedures lock,
# then calls the unchanged procedure and records the op in applied_op in the same transaction). Fixture, in each case's own copy: the M19
# fire fixture (fr_setup: W1/W2, S1/S2, two stew batches, draft lines L1 and L2 of 1 portion on S1).
#   sync-same-op:            W1's apply_op(add line N, op O) is parked after its advisory lock and its insert; W2's phone resends the same
#                            op O and waits on that advisory lock (not on a row); after the commit it answers `duplicate` with the stored
#                            reply. One line N, one applied_op row.
#   sync-same-fire:          the same for a fire op [L1, L2]: the retry waits on the advisory lock, then answers `duplicate`; one consume
#                            row per line (nothing depleted twice), two cost rows, one applied_op row.
#   sync-vs-online-edit:     W1's apply_op(edit L1 qty 2 at 10:02) is parked holding the line row; W2's ONLINE update_order_line(L1, qty 3
#                            at 10:01) waits on that row (apply_op adds no new cycle with the online path) and then answers
#                            {conflict: stale}; L1 has qty 2.
#   sync-fire-vs-online-fire: W1's apply_op(fire [L1, L2]) is parked; W2's ONLINE fire_course of the same lines waits on the line rows and
#                            then skips both as already_fired; one consume set.
SY_OP_ADD=0e200000-0000-4000-8000-000000200001
SY_OP_FIRE=0e200000-0000-4000-8000-000000200002
SY_OP_EDIT=0e200000-0000-4000-8000-000000200003
SY_OP_FIRE2=0e200000-0000-4000-8000-000000200004
SY_LN=e1200000-0000-4000-8000-000000200001
sy_op() { # sy_op <op id> <seq> <kind> <clientTs> <payload json>
  echo "{\"opId\":\"$1\",\"seq\":$2,\"kind\":\"$3\",\"clientTs\":\"$4\",\"userId\":\"$OT_W1\",\"payload\":$5}"
}
sy_apply() { echo "select public.apply_op('$(sy_op "$@")'::jsonb);"; }
sy_apply_result() { echo "insert into race.result select 's2', public.apply_op('$(sy_op "$@")'::jsonb)::text;"; }
sy_add_payload() { echo "{\"sessionId\":\"$OE_S1\",\"lineId\":\"$SY_LN\",\"menuItemId\":\"$OE_ITEM\"}"; }
sy_fire_payload() { echo "{\"sessionId\":\"$OE_S1\",\"lineIds\":[\"$OE_L1\",\"$FR_L2\"]}"; }
sy_ops() { query "select count(*) from public.applied_op"; }

CASE=sync-same-op
fresh_db sync_same_op
fr_setup
two_sessions_as "$WAITER1" "$(sy_apply $SY_OP_ADD 1 add_line 2026-10-24T10:00:00Z "$(sy_add_payload)")" \
  "$WAITER1" "$(sy_apply_result $SY_OP_ADD 1 add_line 2026-10-24T10:00:00Z "$(sy_add_payload)")"
check "sync-same-op: the first op commits" "$rc1" 0
check "sync-same-op: the resent op waited" "$s2_blocked" 1
check "sync-same-op: on the advisory lock of (tenant, op id)" "$s2_advisory" 1
check "sync-same-op: the resent op commits" "$rc2" 0
check "sync-same-op: and answers duplicate" "$(query "select value::jsonb ->> 'status' from race.result where label = 's2'")" duplicate
check "sync-same-op: the stored status is applied" "$(query "select value::jsonb -> 'stored' ->> 'status' from race.result where label = 's2'")" applied
check "sync-same-op: one line N" "$(query "select count(*) from public.order_line where id = '$SY_LN'")" 1
check "sync-same-op: one applied_op row" "$(sy_ops)" 1
check "sync-same-op: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=sync-same-fire
fresh_db sync_same_fire
fr_setup
two_sessions_as "$WAITER1" "$(sy_apply $SY_OP_FIRE 1 fire 2026-10-24T10:05:00Z "$(sy_fire_payload)")" \
  "$WAITER1" "$(sy_apply_result $SY_OP_FIRE 1 fire 2026-10-24T10:05:00Z "$(sy_fire_payload)")"
check "sync-same-fire: the first fire op commits" "$rc1" 0
check "sync-same-fire: the resent fire op waited" "$s2_blocked" 1
check "sync-same-fire: on the advisory lock of (tenant, op id)" "$s2_advisory" 1
check "sync-same-fire: the resent op commits" "$rc2" 0
check "sync-same-fire: and answers duplicate" "$(query "select value::jsonb ->> 'status' from race.result where label = 's2'")" duplicate
check "sync-same-fire: one consume row per line (nothing depleted twice)" "$(query "select count(*) from public.batch_movement where type = 'consume'")" 2
check "sync-same-fire: A gave both portions" "$(fr_on $BA_BATCH)" 2.0000
check "sync-same-fire: two cost rows" "$(query "select count(*) from public.order_line_cost")" 2
check "sync-same-fire: one applied_op row" "$(sy_ops)" 1
check "sync-same-fire: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=sync-vs-online-edit
fresh_db sync_vs_online_edit
fr_setup
two_sessions_as "$WAITER1" "$(sy_apply $SY_OP_EDIT 1 edit_line 2026-10-24T10:02:00Z "{\"lineId\":\"$OE_L1\",\"qty\":2}")" \
  "$WAITER2" "insert into race.result select 's2', public.update_order_line('$OE_L1', '{\"clientUpdatedAt\":\"2026-10-24T10:01:00Z\",\"qty\":3}'::jsonb)::text;"
check "sync-vs-online-edit: the queued edit commits" "$rc1" 0
check "sync-vs-online-edit: the online edit waited on the line row" "$s2_blocked" 1
check "sync-vs-online-edit: not on an advisory lock" "$s2_advisory" 0
check "sync-vs-online-edit: the online edit commits (a conflict is a result)" "$rc2" 0
check "sync-vs-online-edit: it answers conflict stale" "$(query "select value::jsonb -> 'conflict' ->> 'reason' from race.result where label = 's2'")" stale
check "sync-vs-online-edit: the line has qty 2" "$(query "select qty from public.order_line where id = '$OE_L1'")" 2.0
check "sync-vs-online-edit: one applied_op row" "$(sy_ops)" 1
check "sync-vs-online-edit: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=sync-fire-vs-online-fire
fresh_db sync_fire_vs_online_fire
fr_setup
two_sessions_as "$WAITER1" "$(sy_apply $SY_OP_FIRE2 1 fire 2026-10-24T10:05:00Z "$(sy_fire_payload)")" \
  "$WAITER2" "$(fr_fire_result $OE_S1 $OE_L1 $FR_L2)"
check "sync-fire-vs-online-fire: the queued fire commits" "$rc1" 0
check "sync-fire-vs-online-fire: the online fire waited on the line rows" "$s2_blocked" 1
check "sync-fire-vs-online-fire: not on an advisory lock" "$s2_advisory" 0
check "sync-fire-vs-online-fire: the online fire commits" "$rc2" 0
check "sync-fire-vs-online-fire: it fired nothing" "$(query "select jsonb_array_length(value::jsonb -> 'fired') from race.result where label = 's2'")" 0
check "sync-fire-vs-online-fire: and skipped both lines as already_fired" \
  "$(query "select count(*) from race.result r, jsonb_array_elements(r.value::jsonb -> 'skipped') e where e ->> 'reason' = 'already_fired'")" 2
check "sync-fire-vs-online-fire: one consume set (2 rows)" "$(query "select count(*) from public.batch_movement where type = 'consume'")" 2
check "sync-fire-vs-online-fire: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# Bill and close (M21, migrations 20261110100200 and 20261110100300; close_table takes the session row FOR UPDATE and nothing after it, every line
# writer holds the session FOR SHARE, enter_day_close takes an advisory lock on (tenant, business date)). Fixture, in each case's own copy: the M19
# fire fixture (fr_setup: W1/W2, S1/S2, two stew batches, draft lines L1 and L2 of 14,00 on S1, no coperto). A close needs a bill with no draft, so
# the cases that close S1 first fire L1 and L2 (as W1, committed), or fire L2 in the parked session.
#   add-vs-close:             W1's add on S1 is parked (it holds the session FOR SHARE); W2's close waits on the session row, then finds the new
#                             line, a DRAFT, and answers unsent_lines (plan §3.3: "bill_changed, or unsent_lines for a draft"; the plan's step 10 text
#                             said bill_changed, which an added draft cannot produce because the draft check comes first). S1 stays open.
#   close-vs-add:             W1's close is parked (FOR UPDATE); W2's add waits on the session row, then answers session_closed: no line N.
#   fire-vs-close:            W1 fires the last draft L2 and is parked; W2's close (token of the state after that fire) waits, then succeeds:
#                             closed, total 28,00 (both fired lines).
#   close-table-twice:              two closes with the same body: the second waits on the row lock, then answers changed false; one closed row.
#   close-table-twice-other-number: the second close has another receipt number: session_closed; the first number stays.
#   covers-vs-close:          W1 changes the covers 4 -> 5 and is parked (FOR UPDATE); W2's close, with the token of 4 covers, waits, then gets
#                             bill_changed; S1 stays open.
#   day-close-table-twice (T3):     two owners' enter_day_close with the same total for one date: the second waits on the advisory lock (not on a
#                             row), then answers changed false; one row.
CL_LN=e1210000-0000-4000-8000-000000210001
cl_token() { query "select app.session_bill_json('$TENANT_A', '$OE_S1', null) ->> 'billToken'"; }
cl_close() { # cl_close <label> <token> [receipt number]
  echo "insert into race.result select '$1', public.close_table('$OE_S1', '{\"receiptType\":\"scontrino\",\"receiptNumber\":\"${3:-0012-0034}\",\"paymentType\":\"card\",\"billToken\":\"$2\"}'::jsonb)::text;"
}
cl_fired_setup() { # S1 with L1 and L2 fired
  fr_setup
  as_run "$WAITER1" "$(fr_fire $OE_S1 $OE_L1 $FR_L2)"
}
cl_closed() { query "select closed_at is not null from public.table_session where id = '$OE_S1'"; }

CASE=add-vs-close
fresh_db add_vs_close
cl_fired_setup
CL_TOKEN=$(cl_token)
two_sessions_as "$WAITER1" "$(oe_add $OE_S1 $CL_LN)" "$WAITER2" "$(cl_close s2 "$CL_TOKEN")"
check "add-vs-close: the add commits" "$rc1" 0
check "add-vs-close: the close waited on the session row (FOR UPDATE against FOR SHARE)" "$s2_blocked" 1
check "add-vs-close: on a row lock, not an advisory lock" "$s2_advisory" 0
check "add-vs-close: the close is refused" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "add-vs-close: with unsent_lines (the added line is a draft)" "$(failed_with "$WORK/s2.out" unsent_lines)" yes
check "add-vs-close: the table is still open" "$(cl_closed)" f
check "add-vs-close: the new line is there" "$(query "select count(*) from public.order_line where id = '$CL_LN'")" 1
check "add-vs-close: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=close-vs-add
fresh_db close_vs_add
cl_fired_setup
CL_TOKEN=$(cl_token)
two_sessions_as "$WAITER1" "$(cl_close s1 "$CL_TOKEN")" "$WAITER2" "$(oe_add $OE_S1 $CL_LN)"
check "close-vs-add: the close commits" "$rc1" 0
check "close-vs-add: the add waited on the session row (FOR SHARE against FOR UPDATE)" "$s2_blocked" 1
check "close-vs-add: on a row lock, not an advisory lock" "$s2_advisory" 0
check "close-vs-add: the add fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "close-vs-add: with session_closed" "$(failed_with "$WORK/s2.out" session_closed)" yes
check "close-vs-add: the table is closed" "$(cl_closed)" t
check "close-vs-add: the late line is absent" "$(query "select count(*) from public.order_line where id = '$CL_LN'")" 0
check "close-vs-add: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=fire-vs-close
fresh_db fire_vs_close
fr_setup
as_run "$WAITER1" "$(fr_fire $OE_S1 $OE_L1)"
# The token of the state after L2 is fired: found in a transaction that is rolled back (the token has no timestamp in it).
CL_TOKEN=$(psql -X -At -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $WAITER1 $(fr_fire $OE_S1 $FR_L2) reset role; select app.session_bill_json('$TENANT_A', '$OE_S1', null) ->> 'billToken'; rollback;" | tail -1)
check "fire-vs-close: the rolled-back fire left L2 a draft" "$(query "select state from public.order_line where id = '$FR_L2'")" draft
two_sessions_as "$WAITER1" "$(fr_fire $OE_S1 $FR_L2)" "$WAITER2" "$(cl_close s2 "$CL_TOKEN")"
check "fire-vs-close: the fire commits" "$rc1" 0
check "fire-vs-close: the close waited on the session row" "$s2_blocked" 1
check "fire-vs-close: on a row lock, not an advisory lock" "$s2_advisory" 0
check "fire-vs-close: the close commits after it" "$rc2" 0
check "fire-vs-close: the table is closed" "$(cl_closed)" t
check "fire-vs-close: the frozen total holds both fired lines (28,00)" "$(query "select total from public.table_session where id = '$OE_S1'")" 28.00
check "fire-vs-close: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=close-table-twice
fresh_db close_twice
cl_fired_setup
CL_TOKEN=$(cl_token)
two_sessions_as "$WAITER1" "$(cl_close s1 "$CL_TOKEN")" "$WAITER2" "$(cl_close s2 "$CL_TOKEN")"
check "close-table-twice: the first close commits" "$rc1" 0
check "close-table-twice: the second waited on the session row" "$s2_blocked" 1
check "close-table-twice: it commits too (a replay)" "$rc2" 0
check "close-table-twice: the first answers changed true" "$(query "select value::jsonb ->> 'changed' from race.result where label = 's1'")" true
check "close-table-twice: the second answers changed false" "$(query "select value::jsonb ->> 'changed' from race.result where label = 's2'")" false
check "close-table-twice: closed once, by the first waiter" "$(query "select closed_by from public.table_session where id = '$OE_S1'")" "$OT_W1"
check "close-table-twice: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=close-table-twice-other-number
fresh_db close_twice_other_number
cl_fired_setup
CL_TOKEN=$(cl_token)
two_sessions_as "$WAITER1" "$(cl_close s1 "$CL_TOKEN" 0012-0034)" "$WAITER2" "$(cl_close s2 "$CL_TOKEN" 0012-0099)"
check "close-table-twice-other-number: the first close commits" "$rc1" 0
check "close-table-twice-other-number: the second waited on the session row" "$s2_blocked" 1
check "close-table-twice-other-number: the second fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "close-table-twice-other-number: with session_closed" "$(failed_with "$WORK/s2.out" session_closed)" yes
check "close-table-twice-other-number: the first number stays" "$(query "select receipt_number from public.table_session where id = '$OE_S1'")" 0012-0034
check "close-table-twice-other-number: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=covers-vs-close
fresh_db covers_vs_close
cl_fired_setup
CL_TOKEN=$(cl_token)
two_sessions_as "$WAITER1" "select public.update_table_session('$OE_S1', '{\"covers\": 5}'::jsonb);" "$WAITER2" "$(cl_close s2 "$CL_TOKEN")"
check "covers-vs-close: the covers change commits" "$rc1" 0
check "covers-vs-close: the close waited on the session row (FOR UPDATE against FOR UPDATE)" "$s2_blocked" 1
check "covers-vs-close: on a row lock, not an advisory lock" "$s2_advisory" 0
check "covers-vs-close: the close fails" "$([ "$rc2" != 0 ] && echo failed || echo committed)" failed
check "covers-vs-close: with bill_changed" "$(failed_with "$WORK/s2.out" bill_changed)" yes
check "covers-vs-close: the table is still open with 5 covers" "$(query "select closed_at is null and covers = 5 from public.table_session where id = '$OE_S1'")" t
check "covers-vs-close: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=day-close-table-twice
fresh_db day_close_twice
DC_SQL="insert into race.result select 'LABEL', public.enter_day_close('{\"registerTotal\":\"1222.00\"}'::jsonb)::text;"
two_sessions_as "$OWNER" "${DC_SQL/LABEL/s1}" "$ADMIN" "${DC_SQL/LABEL/s2}"
check "day-close-table-twice: the first entry commits" "$rc1" 0
check "day-close-table-twice: the second waited" "$s2_blocked" 1
check "day-close-table-twice: on the advisory lock of (tenant, date), not on a row" "$s2_advisory" 1
check "day-close-table-twice: the second commits too" "$rc2" 0
check "day-close-table-twice: the first answers changed true" "$(query "select value::jsonb ->> 'changed' from race.result where label = 's1'")" true
check "day-close-table-twice: the second answers changed false" "$(query "select value::jsonb ->> 'changed' from race.result where label = 's2'")" false
check "day-close-table-twice: one row" "$(query "select count(*) from public.day_close")" 1
check "day-close-table-twice: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# KPI rollup and dashboard opens (M22, migrations 20261112100100 and 20261112100600; app.rollup_daily_kpi takes one transaction-level advisory lock
# right after it records its job run, and writes with `on conflict do nothing`; public.record_dashboard_open is one `insert ... on conflict do update`).
#   rollup-twice:  W1 closes a table (the M21 fixture), then two rollups for the same instant, three days later, run in two sessions. The first has
#                  written its rows and is parked before commit, still holding the advisory lock; the second waits on that ADVISORY lock (not on a
#                  row), then finds every date written and inserts 0. One row per date, no duplicate, both job runs ok.
#   open-twice:    the owner's two phones open Oggi at once. The first is parked after its insert (it holds the new row); the second waits on that
#                  transaction (a row-level wait, not an advisory lock), then increments the same row: opens 1 and 2, one row.
CASE=rollup-twice
fresh_db rollup_twice
cl_fired_setup
CL_TOKEN=$(cl_token)
as_run "$WAITER1" "$(cl_close w1 "$CL_TOKEN")"
RU_AT=$(query "select (now() + interval '3 days')::text")
RU_SQL="insert into race.result select 'LABEL', app.rollup_daily_kpi('$RU_AT')::text;"
two_sessions_as "" "${RU_SQL/LABEL/s1}" "" "${RU_SQL/LABEL/s2}"
check "rollup-twice: the first rollup commits" "$rc1" 0
check "rollup-twice: the second waited" "$s2_blocked" 1
check "rollup-twice: on the advisory lock, not on a row" "$s2_advisory" 1
check "rollup-twice: the second commits too" "$rc2" 0
check "rollup-twice: the first inserted rows" "$(query "select (value::int > 1) from race.result where label = 's1'")" t
check "rollup-twice: the second inserted none" "$(query "select value from race.result where label = 's2'")" 0
check "rollup-twice: one row per business date" "$(query "select count(*) = count(distinct business_date) and count(*) > 1 from public.daily_kpi")" t
check "rollup-twice: the rows are the first rollup's" "$(query "select count(*) from public.daily_kpi where job_run_id = (select min(id) from app.job_run where job = 'kpi-rollup')")" "$(query "select count(*) from public.daily_kpi")"
check "rollup-twice: both job runs are ok" "$(query "select count(*) from app.job_run where job = 'kpi-rollup' and ok")" 2
check "rollup-twice: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=open-twice
fresh_db open_twice
OP_SQL="insert into race.result select 'LABEL', public.record_dashboard_open()::text;"
two_sessions_as "$OWNER" "${OP_SQL/LABEL/s1}" "$OWNER" "${OP_SQL/LABEL/s2}"
check "open-twice: the first open commits" "$rc1" 0
check "open-twice: the second waited" "$s2_blocked" 1
check "open-twice: on the row, not on an advisory lock" "$s2_advisory" 0
check "open-twice: the second commits too" "$rc2" 0
check "open-twice: the first answers opens 1" "$(query "select value::jsonb ->> 'opens' from race.result where label = 's1'")" 1
check "open-twice: the second answers opens 2" "$(query "select value::jsonb ->> 'opens' from race.result where label = 's2'")" 2
check "open-twice: one row" "$(query "select count(*) from public.dashboard_open")" 1
check "open-twice: with opens 2" "$(query "select opens from public.dashboard_open")" 2
check "open-twice: no deadlock" "$(fr_no_deadlock)" yes
# Kitchen done marks (M19b, migration 20261111100300; every kitchen write of one comanda takes its advisory lock, a line mark then the line FOR SHARE;
# plan §3.3, ADR-024). Fixture, in each case's own copy: the M21 one (S1 with L1 and L2 fired in one call = one comanda "secondi", W1/W2, a chef and an
# owner). Chef = kitchen device 1, owner = kitchen device 2.
#   kitchen-mark-twice:       the chef marks L1 done and is parked; the owner marks L1 done and waits on the comanda's advisory lock; then it answers
#                             changed false. One done row (AT3, AT6).
#   kitchen-mark-last-two:    the chef marks L1 (parked); the owner marks L2, the other open line, and waits on the advisory lock; after the commit both
#                             lines are done and there is exactly ONE closed auto row, written by the owner (AT4, AT6; T2).
#   kitchen-close-twice:      two kitchen_set_ticket closed on the comanda: the second waits on the advisory lock, then answers changed false. One row.
#   kitchen-mark-vs-close:    L1 is done; the chef marks L2, the last line (it auto-closes) and is parked; the owner's manual close waits on the advisory lock,
#                             then answers changed false (already closed). One closed row, cause auto.
#   kitchen-void-vs-mark:     W1's void of L1 is parked (line row FOR UPDATE); the chef's mark of L1 takes the comanda lock (no wait) and then waits on the line
#                             row (FOR SHARE against FOR UPDATE, T4); after the commit it sees the void and answers changed false. No event.
#   kitchen-mark-vs-void:     the chef's mark of L1 is parked (line FOR SHARE); W1's void waits on the line row; after the commit the line is voided and the
#                             board shows it voided and not done.
#   kitchen-mark-vs-close-table: W1's close of S1 is parked (session FOR UPDATE); the chef marks L1 done (L2 stays open, so the write is a line event) and is
#                             NOT blocked. After the close the board has no comanda of S1; the event is recorded and invisible.
#   kitchen-mark-vs-fire-replay: the chef's mark of L1 is parked (line FOR SHARE); a replayed fire of L1 waits on the line row, then skips it as already_fired.
#   kitchen-close-vs-close-table: (added by tdd-guide, not in the plan) W1's close of S1 is parked (session FOR UPDATE); the chef's manual close of the comanda
#                             writes a ticket event, whose foreign key to table_session takes FOR KEY SHARE: it WAITS on the session row (plan §3.3 said a kitchen
#                             write never waits on close_table; that holds for line events only). No cycle: close_table takes no kitchen lock. After the commit the
#                             event is recorded and invisible (the board has no comanda of S1).
#   kitchen-close-table-vs-close: the reverse (review fix): the chef's manual close is parked uncommitted (it holds FOR KEY SHARE on the session row through the
#                             event's foreign key); W1's close_table takes the session FOR UPDATE and WAITS on it. Both commit, no cycle: the kitchen takes the
#                             advisory lock first and nothing after the session row, and close_table takes no kitchen lock.
kt_mark() { # kt_mark <label> <line> <true|false>: stores the reply
  echo "insert into race.result select '$1', public.kitchen_mark_line('$2', '{\"done\": $3}'::jsonb)::text;"
}
# Comanda per uscita (step 13): the comanda key is {sessionId, firedAt = the ticket instant, uscita}; it was {course, segue} until M6.
kt_fired_at() { query "select to_char(app.line_ticket_at(l.tenant_id, l) at time zone 'utc', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') from public.order_line l where l.id = '$OE_L1'"; }
kt_uscita() { query "select uscita from public.order_line where id = '$OE_L1'"; }
kt_set() { # kt_set <label> <true|false>: close or reopen the comanda of L1 and L2, stores the reply
  echo "insert into race.result select '$1', public.kitchen_set_ticket('{\"sessionId\":\"$OE_S1\",\"firedAt\":\"$(kt_fired_at)\",\"uscita\":$(kt_uscita),\"closed\":$2}'::jsonb)::text;"
}
kt_events() { query "select coalesce(string_agg(subject || ':' || action || ':' || cause, ',' order by seq), '-') from public.kitchen_event"; }
kt_reply() { query "select value::jsonb ->> '$2' from race.result where label = '$1'"; }
kt_board() { # kt_board <key> <line>: a field of the line in the board now
  query "select e ->> '$1' from jsonb_array_elements(app.kitchen_ticket_rows('$TENANT_A', clock_timestamp()) -> 'tickets') t, jsonb_array_elements(t -> 'lines') e where e ->> 'id' = '$2'"
}

CASE=kitchen-mark-twice
fresh_db kitchen_mark_twice
cl_fired_setup
two_sessions_as "$CHEF" "$(kt_mark s1 $OE_L1 true)" "$OWNER" "$(kt_mark s2 $OE_L1 true)"
check "kitchen-mark-twice: the first mark commits" "$rc1" 0
check "kitchen-mark-twice: the second waited" "$s2_blocked" 1
check "kitchen-mark-twice: on the comanda's advisory lock" "$s2_advisory" 1
check "kitchen-mark-twice: it commits too" "$rc2" 0
check "kitchen-mark-twice: the first answers changed true" "$(kt_reply s1 changed)" true
check "kitchen-mark-twice: the second answers changed false" "$(kt_reply s2 changed)" false
check "kitchen-mark-twice: one done row, no close (L2 is open)" "$(kt_events)" "line:done:tap"
check "kitchen-mark-twice: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=kitchen-mark-last-two
fresh_db kitchen_mark_last_two
cl_fired_setup
two_sessions_as "$CHEF" "$(kt_mark s1 $OE_L1 true)" "$OWNER" "$(kt_mark s2 $FR_L2 true)"
check "kitchen-mark-last-two: the chef's mark commits" "$rc1" 0
check "kitchen-mark-last-two: the owner's mark waited" "$s2_blocked" 1
check "kitchen-mark-last-two: on the comanda's advisory lock, not on a row" "$s2_advisory" 1
check "kitchen-mark-last-two: it commits" "$rc2" 0
check "kitchen-mark-last-two: the chef did not close (L2 was open)" "$(kt_reply s1 autoClosed)" false
check "kitchen-mark-last-two: the owner closed (it saw L1 done)" "$(kt_reply s2 autoClosed)" true
check "kitchen-mark-last-two: two done rows and exactly one closed auto, in commit order" "$(kt_events)" "line:done:tap,line:done:tap,ticket:closed:auto"
check "kitchen-mark-last-two: the close was written by the owner" "$(query "select created_by from public.kitchen_event where subject = 'ticket'")" "$OWNER_USER"
check "kitchen-mark-last-two: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=kitchen-close-twice
fresh_db kitchen_close_twice
cl_fired_setup
two_sessions_as "$CHEF" "$(kt_set s1 true)" "$OWNER" "$(kt_set s2 true)"
check "kitchen-close-twice: the first close commits" "$rc1" 0
check "kitchen-close-twice: the second waited" "$s2_blocked" 1
check "kitchen-close-twice: on the advisory lock" "$s2_advisory" 1
check "kitchen-close-twice: it commits too" "$rc2" 0
check "kitchen-close-twice: the first answers changed true" "$(kt_reply s1 changed)" true
check "kitchen-close-twice: the second answers changed false" "$(kt_reply s2 changed)" false
check "kitchen-close-twice: one closed row" "$(kt_events)" "ticket:closed:tap"
check "kitchen-close-twice: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=kitchen-mark-vs-close
fresh_db kitchen_mark_vs_close
cl_fired_setup
as_run "$CHEF" "$(kt_mark s0 $OE_L1 true)"
two_sessions_as "$CHEF" "$(kt_mark s1 $FR_L2 true)" "$OWNER" "$(kt_set s2 true)"
check "kitchen-mark-vs-close: the mark of the last line commits" "$rc1" 0
check "kitchen-mark-vs-close: the manual close waited" "$s2_blocked" 1
check "kitchen-mark-vs-close: on the advisory lock" "$s2_advisory" 1
check "kitchen-mark-vs-close: it commits" "$rc2" 0
check "kitchen-mark-vs-close: the mark closed the comanda by itself" "$(kt_reply s1 autoClosed)" true
check "kitchen-mark-vs-close: the manual close found it closed: changed false" "$(kt_reply s2 changed)" false
check "kitchen-mark-vs-close: one closed row, cause auto" "$(kt_events)" "line:done:tap,line:done:tap,ticket:closed:auto"
check "kitchen-mark-vs-close: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=kitchen-void-vs-mark
fresh_db kitchen_void_vs_mark
cl_fired_setup
two_sessions_as "$WAITER1" "$(fr_void $OE_L1)" "$CHEF" "$(kt_mark s2 $OE_L1 true)"
check "kitchen-void-vs-mark: the void commits" "$rc1" 0
check "kitchen-void-vs-mark: the mark waited" "$s2_blocked" 1
check "kitchen-void-vs-mark: on the line row (FOR SHARE against FOR UPDATE), not on the advisory lock" "$s2_advisory" 0
check "kitchen-void-vs-mark: it commits" "$rc2" 0
check "kitchen-void-vs-mark: it saw the void: changed false" "$(kt_reply s2 changed)" false
check "kitchen-void-vs-mark: no kitchen event" "$(kt_events)" "-"
check "kitchen-void-vs-mark: the line is voided and was fired" "$(query "select state || '/' || (fired_at is not null) from public.order_line where id = '$OE_L1'")" "voided/true"
check "kitchen-void-vs-mark: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=kitchen-mark-vs-void
fresh_db kitchen_mark_vs_void
cl_fired_setup
two_sessions_as "$CHEF" "$(kt_mark s1 $OE_L1 true)" "$WAITER1" "$(fr_void $OE_L1)"
check "kitchen-mark-vs-void: the mark commits" "$rc1" 0
check "kitchen-mark-vs-void: the void waited on the line row" "$s2_blocked" 1
check "kitchen-mark-vs-void: it commits" "$rc2" 0
check "kitchen-mark-vs-void: the mark happened first" "$(kt_events)" "line:done:tap"
check "kitchen-mark-vs-void: the line is voided" "$(query "select state from public.order_line where id = '$OE_L1'")" voided
check "kitchen-mark-vs-void: the board shows it voided" "$(kt_board voided $OE_L1)" true
check "kitchen-mark-vs-void: and not done" "$(kt_board done $OE_L1)" false
check "kitchen-mark-vs-void: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=kitchen-mark-vs-close-table
fresh_db kitchen_mark_vs_close_table
cl_fired_setup
CL_TOKEN=$(cl_token)
two_sessions_as "$WAITER1" "$(cl_close s1 "$CL_TOKEN")" "$CHEF" "$(kt_mark s2 $OE_L1 true)"
check "kitchen-mark-vs-close-table: the close commits" "$rc1" 0
check "kitchen-mark-vs-close-table: the mark did NOT wait for it" "$s2_blocked" 0
check "kitchen-mark-vs-close-table: the mark commits" "$rc2" 0
check "kitchen-mark-vs-close-table: the table is closed" "$(cl_closed)" t
check "kitchen-mark-vs-close-table: the mark is recorded" "$(kt_events)" "line:done:tap"
check "kitchen-mark-vs-close-table: the board has no comanda of that table" \
  "$(query "select count(*) from jsonb_array_elements(app.kitchen_ticket_rows('$TENANT_A', clock_timestamp()) -> 'tickets') t where t ->> 'sessionId' = '$OE_S1'")" 0
check "kitchen-mark-vs-close-table: nor a closed one" \
  "$(query "select count(*) from jsonb_array_elements(app.kitchen_ticket_rows('$TENANT_A', clock_timestamp()) -> 'closedTickets') t where t ->> 'sessionId' = '$OE_S1'")" 0
check "kitchen-mark-vs-close-table: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=kitchen-mark-vs-fire-replay
fresh_db kitchen_mark_vs_fire_replay
cl_fired_setup
two_sessions_as "$CHEF" "$(kt_mark s1 $OE_L1 true)" "$WAITER1" "$(fr_fire_result $OE_S1 $OE_L1)"
check "kitchen-mark-vs-fire-replay: the mark commits" "$rc1" 0
check "kitchen-mark-vs-fire-replay: the replayed fire waited on the line row" "$s2_blocked" 1
check "kitchen-mark-vs-fire-replay: it commits" "$rc2" 0
check "kitchen-mark-vs-fire-replay: it fired nothing" "$(query "select jsonb_array_length(value::jsonb -> 'fired') from race.result where label = 's2'")" 0
check "kitchen-mark-vs-fire-replay: and skipped the line as already_fired" \
  "$(query "select count(*) from race.result r, jsonb_array_elements(r.value::jsonb -> 'skipped') e where e ->> 'reason' = 'already_fired'")" 1
check "kitchen-mark-vs-fire-replay: the mark stands" "$(kt_events)" "line:done:tap"
check "kitchen-mark-vs-fire-replay: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=kitchen-close-vs-close-table
fresh_db kitchen_close_vs_close_table
cl_fired_setup
CL_TOKEN=$(cl_token)
two_sessions_as "$WAITER1" "$(cl_close s1 "$CL_TOKEN")" "$CHEF" "$(kt_set s2 true)"
check "kitchen-close-vs-close-table: the table close commits" "$rc1" 0
check "kitchen-close-vs-close-table: the manual close waited (the ticket event's foreign key to the session row)" "$s2_blocked" 1
check "kitchen-close-vs-close-table: on a row lock, not an advisory lock" "$s2_advisory" 0
check "kitchen-close-vs-close-table: it commits after it, no error" "$rc2" 0
check "kitchen-close-vs-close-table: the table is closed" "$(cl_closed)" t
check "kitchen-close-vs-close-table: the event is recorded" "$(kt_events)" "ticket:closed:tap"
check "kitchen-close-vs-close-table: the board has no comanda of that table" \
  "$(query "select count(*) from jsonb_array_elements(app.kitchen_ticket_rows('$TENANT_A', clock_timestamp()) -> 'closedTickets') t where t ->> 'sessionId' = '$OE_S1'")" 0
check "kitchen-close-vs-close-table: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=kitchen-close-table-vs-close
fresh_db kitchen_close_table_vs_close
cl_fired_setup
CL_TOKEN=$(cl_token)
two_sessions_as "$CHEF" "$(kt_set s1 true)" "$WAITER1" "$(cl_close s2 "$CL_TOKEN")"
check "kitchen-close-table-vs-close: the kitchen close commits" "$rc1" 0
check "kitchen-close-table-vs-close: close_table waited (its session FOR UPDATE against the ticket event's FOR KEY SHARE)" "$s2_blocked" 1
check "kitchen-close-table-vs-close: on a row lock, not an advisory lock" "$s2_advisory" 0
check "kitchen-close-table-vs-close: it commits after it, no error" "$rc2" 0
check "kitchen-close-table-vs-close: the table is closed" "$(cl_closed)" t
check "kitchen-close-table-vs-close: the kitchen event is recorded" "$(kt_events)" "ticket:closed:tap"
check "kitchen-close-table-vs-close: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# Push today (M23, migration 20261114100200; public.push_menu_item takes the menu_item row FOR UPDATE, re-reads it after any wait, and writes the columns and the
# menu_push row in the same transaction; the row's created_at is never earlier than the item's newest log row). Fixture, in each case's own copy: the M18 order
# fixture (oe_setup: the stew plate OE_ITEM at 14,00, a live stew batch). Both sessions are the owner (the admin would be the same function).
#   push-twice-same:       the owner pushes the stew at 12,00 and is parked before commit; a second tap with the same body waits on the item row (a row lock,
#                          not an advisory lock), then finds the state already in force and writes nothing: changed false. Exactly one start row.
#   push-twice-different:  the same, but the second tap asks for 11,00: it waits, then writes a second start row. Two start rows, in the order of the locks, and
#                          menu_item.push_price is the later one (11,00), equal to the newest log row.
push_sql() { # push_sql <label> <json body>
  echo "insert into race.result select '$1', public.push_menu_item('$OE_ITEM', '$2'::jsonb)::text;"
}
CASE=push-twice-same
fresh_db push_twice_same
oe_setup
two_sessions_as "$OWNER" "$(push_sql s1 '{"pushed":true,"pushPrice":12}')" "$OWNER" "$(push_sql s2 '{"pushed":true,"pushPrice":12}')"
check "push-twice-same: the first push commits" "$rc1" 0
check "push-twice-same: the second waited" "$s2_blocked" 1
check "push-twice-same: on the item row, not on an advisory lock" "$s2_advisory" 0
check "push-twice-same: the second commits too" "$rc2" 0
check "push-twice-same: the first changed the state" "$(query "select value::jsonb ->> 'changed' from race.result where label = 's1'")" true
check "push-twice-same: the second changed nothing" "$(query "select value::jsonb ->> 'changed' from race.result where label = 's2'")" false
check "push-twice-same: one start row" "$(query "select count(*) from public.menu_push where menu_item_id = '$OE_ITEM' and action = 'start'")" 1
check "push-twice-same: no other row" "$(query "select count(*) from public.menu_push where menu_item_id = '$OE_ITEM'")" 1
check "push-twice-same: the columns equal the row" "$(query "select (i.push_until = m.push_until and i.push_price = m.push_price)::text from public.menu_item i, public.menu_push m where i.id = '$OE_ITEM' and m.menu_item_id = i.id")" true
check "push-twice-same: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=push-twice-different
fresh_db push_twice_different
oe_setup
two_sessions_as "$OWNER" "$(push_sql s1 '{"pushed":true,"pushPrice":12}')" "$OWNER" "$(push_sql s2 '{"pushed":true,"pushPrice":11}')"
check "push-twice-different: the first push commits" "$rc1" 0
check "push-twice-different: the second waited" "$s2_blocked" 1
check "push-twice-different: on the item row, not on an advisory lock" "$s2_advisory" 0
check "push-twice-different: the second commits too" "$rc2" 0
check "push-twice-different: both changed the state" "$(query "select string_agg(label || ':' || (value::jsonb ->> 'changed'), ',' order by label) from race.result")" "s1:true,s2:true"
check "push-twice-different: two start rows" "$(query "select count(*) from public.menu_push where menu_item_id = '$OE_ITEM' and action = 'start'")" 2
check "push-twice-different: the first lock's row comes first" "$(query "select string_agg(push_price::text, ',' order by created_at, id) from public.menu_push where menu_item_id = '$OE_ITEM'")" "12.00,11.00"
check "push-twice-different: the columns equal the later row (11,00)" "$(query "select push_price::text from public.menu_item where id = '$OE_ITEM'")" 11.00
check "push-twice-different: and the newest row" "$(query "select (select push_price::text from public.menu_push where menu_item_id = '$OE_ITEM' order by created_at desc, id desc limit 1)")" 11.00
check "push-twice-different: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# Service periods (M25c, migration 20261120100300; public.set_service_periods takes one transaction-level advisory lock per tenant right after the shape check, reads the
# version in force after it and stamps the new version with clock_timestamp() after it).
#   services-save:  the owner saves three services (a new Aperitivo, Pranzo, Cena) and is parked before commit, holding the advisory lock; the admin saves two
#                   services (Pranzo, Cena from 17:00) meanwhile and waits on that ADVISORY lock (not on a row); after the commit the admin's save reads the
#                   owner's version (its keys pranzo and cena are in force) and writes the second one. Two rows in seq order, created_at in the same order,
#                   each reply equal to its own list, no deadlock.
SV_SQL="insert into race.result select 'LABEL', public.set_service_periods('BODY'::jsonb)::text;"
CASE=services-save
fresh_db services_save
SV_BODY1='{"periods":[{"key":null,"name":"Aperitivo","startsAt":"18:00"},{"key":"pranzo","name":"Pranzo","startsAt":"11:00"},{"key":"cena","name":"Cena","startsAt":"19:30"}]}'
SV_BODY2='{"periods":[{"key":"pranzo","name":"Pranzo","startsAt":"11:00"},{"key":"cena","name":"Cena","startsAt":"17:00"}]}'
SV_S1=${SV_SQL/LABEL/s1}
SV_S2=${SV_SQL/LABEL/s2}
two_sessions_as "$OWNER" "${SV_S1/BODY/$SV_BODY1}" "$ADMIN" "${SV_S2/BODY/$SV_BODY2}"
check "services-save: the owner's save commits" "$rc1" 0
check "services-save: the admin's save waited" "$s2_blocked" 1
check "services-save: on the advisory lock of the tenant, not on a row" "$s2_advisory" 1
check "services-save: the admin's save commits too" "$rc2" 0
check "services-save: two versions" "$(query "select count(*) from public.service_schedule")" 2
check "services-save: in lock order (seq and created_at agree)" "$(query "select string_agg(jsonb_array_length(periods)::text, ',' order by seq) from public.service_schedule")" "3,2"
check "services-save: created_at follows seq" "$(query "select (select created_at from public.service_schedule order by seq limit 1) <= (select created_at from public.service_schedule order by seq desc limit 1)")" t
check "services-save: the owner's reply is its own list" "$(query "select jsonb_array_length(value::jsonb -> 'periods') || ',' || (value::jsonb -> 'periods' -> 1 ->> 'name') from race.result where label = 's1'")" "3,Aperitivo"
check "services-save: the admin's reply is its own list" "$(query "select jsonb_array_length(value::jsonb -> 'periods') || ',' || (value::jsonb -> 'periods' -> 1 ->> 'startsAt') from race.result where label = 's2'")" "2,17:00"
check "services-save: both changed the state" "$(query "select string_agg(label || ':' || (value::jsonb ->> 'changed'), ',' order by label) from race.result")" "s1:true,s2:true"
check "services-save: the version in force is the admin's" "$(query "select jsonb_array_length(app.service_periods_at('$TENANT_A', clock_timestamp()))")" 2
check "services-save: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# Moving a table between services (M25c, migration 20261120100400; public.set_session_service takes the session row FOR SHARE and nothing else; close_table takes it FOR UPDATE).
#   override-vs-close:  W1's close is parked (FOR UPDATE); the owner's move waits on the session row (a row lock, not an advisory lock), then runs on the closed
#                       session: the move commits with changed true, the close is untouched (the table is closed), the override row is stamped after the
#                       close (created_at >= closed_at, since the clock is read after the lock). Neither fails, no deadlock.
#   close-vs-override:  the owner's move is parked (FOR SHARE); W1's close waits for it (FOR UPDATE against FOR SHARE), then closes: both commit, the table is closed,
#                       one override row, no deadlock.
sv_move() { # sv_move <label> <key>
  echo "insert into race.result select '$1', public.set_session_service('$OE_S1', '{\"serviceKey\":\"$2\"}'::jsonb)::text;"
}
# The key the fixture session does not have by its opening time, so the move is a change whatever the clock says.
sv_other() { query "select case when service_key = 'cena' then 'pranzo' else 'cena' end from app.session_service_one('$TENANT_A', '$OE_S1')"; }

CASE=override-vs-close
fresh_db override_vs_close
cl_fired_setup
CL_TOKEN=$(cl_token)
SV_OTHER=$(sv_other)
two_sessions_as "$WAITER1" "$(cl_close s1 "$CL_TOKEN")" "$OWNER" "$(sv_move s2 "$SV_OTHER")"
check "override-vs-close: the close commits" "$rc1" 0
check "override-vs-close: the move waited on the session row (FOR SHARE against FOR UPDATE)" "$s2_blocked" 1
check "override-vs-close: on a row lock, not an advisory lock" "$s2_advisory" 0
check "override-vs-close: the move commits after it, no error" "$rc2" 0
check "override-vs-close: the move changed the state" "$(query "select value::jsonb ->> 'changed' from race.result where label = 's2'")" true
check "override-vs-close: the table is closed" "$(cl_closed)" t
check "override-vs-close: one override row, the requested key" "$(query "select count(*) || ':' || min(service_key) from public.service_override where table_session_id = '$OE_S1'")" "1:$SV_OTHER"
check "override-vs-close: the move was stamped after the close" "$(query "select o.created_at >= s.closed_at from public.service_override o join public.table_session s on s.id = o.table_session_id where o.table_session_id = '$OE_S1'")" t
check "override-vs-close: the session now has the requested service" "$(query "select service_key from app.session_service_one('$TENANT_A', '$OE_S1')")" "$SV_OTHER"
check "override-vs-close: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=close-vs-override
fresh_db close_vs_override
cl_fired_setup
CL_TOKEN=$(cl_token)
SV_OTHER=$(sv_other)
two_sessions_as "$OWNER" "$(sv_move s1 "$SV_OTHER")" "$WAITER1" "$(cl_close s2 "$CL_TOKEN")"
check "close-vs-override: the move commits" "$rc1" 0
check "close-vs-override: the close waited on the session row (FOR UPDATE against FOR SHARE)" "$s2_blocked" 1
check "close-vs-override: on a row lock, not an advisory lock" "$s2_advisory" 0
check "close-vs-override: the close commits after it, no error" "$rc2" 0
check "close-vs-override: the table is closed" "$(cl_closed)" t
check "close-vs-override: one override row" "$(query "select count(*) from public.service_override where table_session_id = '$OE_S1'")" 1
check "close-vs-override: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# Reservation requests (reservations plan A3, migration 20261124100300; app.request_reservation_at takes one transaction-level advisory lock per (tenant, date,
# service) before it counts the slot, so the last place of a slot cannot be sold twice). Fixture, in each case's own copy: the Vault salt and Cena online 19:00-21:30
# with one reservation per slot. The sessions run as the migration owner (the app function is not callable by an API role); p_now is fixed.
#   resv_slot_limit:  s1 requests 20:00 and is parked before commit (it holds the advisory lock and has written its row); s2 requests the same slot and waits on
#                     that ADVISORY lock; after the commit s2 counts the slot, finds it full and fails with slot_unavailable (reason slot_limit). Exactly one
#                     reservation, one contact, one event and one outbox row; no deadlock.
resv_request() { # resv_request <label> <digit>: a request for 2026-11-20 20:00, party 2, with its own e-mail, phone and IP
  echo "insert into race.result select '$1', app.request_reservation_at('$TENANT_A', '{\"date\":\"2026-11-20\",\"serviceKey\":\"cena\",\"time\":\"20:00\",\"party\":2,\"name\":\"Cliente Demo\",\"phone\":\"+39 000 000000$2\",\"email\":\"cliente$2@example.com\",\"locale\":\"it\",\"privacyNoticeVersion\":\"v1\"}'::jsonb, '203.0.113.$2', '2026-11-08 10:00+00')::text;"
}
resv_setup() {
  query "delete from vault.secrets where name = 'reservation_hash_salt'" >/dev/null # the seed (B1) holds a fake value
  query "select vault.create_secret('race-salt-0123456789-abcdef', 'reservation_hash_salt')" >/dev/null
  query "select app.set_reservation_settings_at('$TENANT_A', '$OWNER_USER', '{\"services\":[{\"key\":\"cena\",\"online\":true,\"firstSeating\":\"19:00\",\"lastSeating\":\"21:30\",\"coversPerSlot\":null,\"reservationsPerSlot\":1,\"coversPerService\":null}]}', '2026-11-08 10:00+00')" >/dev/null
}

CASE=resv_slot_limit
fresh_db resv_slot_limit
resv_setup
two_sessions_as "" "$(resv_request s1 1)" "" "$(resv_request s2 2)"
check "resv_slot_limit: the first request commits" "$rc1" 0
check "resv_slot_limit: the second waited" "$s2_blocked" 1
check "resv_slot_limit: on the advisory lock of the slot" "$s2_advisory" 1
check "resv_slot_limit: the second request fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "resv_slot_limit: with slot_unavailable" "$(failed_with "$WORK/s2.out" slot_unavailable)" yes
check "resv_slot_limit: and the reason slot_limit" "$(failed_with "$WORK/s2.out" slot_limit)" yes
check "resv_slot_limit: exactly one reservation in the slot" "$(query "select count(*) from public.reservation where tenant_id = '$TENANT_A'")" 1
check "resv_slot_limit: with its contact, event and outbox row" "$(query "select (select count(*) from public.reservation_contact) || ',' || (select count(*) from public.reservation_event) || ',' || (select count(*) from public.reservation_email)")" "1,1,1"
check "resv_slot_limit: the first answer is received" "$(query "select value::jsonb ->> 'status' from race.result where label = 's1'")" received
check "resv_slot_limit: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# Staff actions on reservations (reservations plan A5, migration 20261124100500). Fixture, in each case's own copy: the M17 tables (ot_setup) and, for the seat case, the fired
# session of the close cases (cl_fired_setup: OE_S1 on OT_T1). The twins run as the migration owner with a fixed p_now.
#   resv_accept_same_table: two pending bookings overlap on 2026-11-20 20:00 to 22:00. s1 accepts the first onto OT_T1 and is parked before commit (it holds the booking row and the
#                           advisory lock of (tenant, business date)); s2 accepts the second onto the same table and waits on that ADVISORY lock; after the commit s2 finds the
#                           table held and fails with table_taken. One current assignment, the second booking still pending, no deadlock.
#   resv_seat_vs_close:     (a) s1 seats the booking on the open session OE_S1 and is parked (reservation row FOR UPDATE, session row FOR SHARE); the waiter's close_table waits on
#                           the session row (FOR UPDATE against FOR SHARE), then closes: both commit, the booking is seated and the table closed.
#                           (b) the close is parked (session FOR UPDATE); the seat takes the booking row and waits on the session row, then finds it closed and fails with
#                           session_closed: the booking stays accepted. No deadlock either way (close_table takes no reservation lock).
resv_mk() { # resv_mk <two digits> <status>: a booking of tenant A on 2026-11-20, 20:00 to 22:00, with its contact
  query "insert into public.reservation (tenant_id, id, status, business_date, service_key, starts_at, ends_at, party, privacy_notice_version, privacy_ack_at)
      values ('$TENANT_A', 'e1000000-0000-4000-8000-0000000000$1', '$2', '2026-11-20', 'cena', '2026-11-20 20:00+00', '2026-11-20 22:00+00', 2, 'v1', '2026-11-01 10:00+00');
    insert into public.reservation_contact (tenant_id, reservation_id, name, phone, email, locale)
      values ('$TENANT_A', 'e1000000-0000-4000-8000-0000000000$1', 'Cliente Demo', '3900000000$1', 'cliente$1@example.com', 'it');" >/dev/null
}
resv_accept() { # resv_accept <label> <two digits> <table>
  echo "insert into race.result select '$1', app.accept_reservation_at('$TENANT_A', '$OWNER_USER', 'owner', 'e1000000-0000-4000-8000-0000000000$2', '{\"tableIds\":[\"$3\"],\"groupId\":null}'::jsonb, '2026-11-10 10:00+00')::text;"
}
resv_seat() { # resv_seat <label> <two digits> <session>
  echo "insert into race.result select '$1', app.seat_reservation_at('$TENANT_A', '$OWNER_USER', 'owner', 'e1000000-0000-4000-8000-0000000000$2', '$3', '2026-11-20 20:00+00')::text;"
}

CASE=resv_accept_same_table
fresh_db resv_accept_same_table
ot_setup
resv_mk 01 pending
resv_mk 02 pending
two_sessions_as "" "$(resv_accept s1 01 $OT_T1)" "" "$(resv_accept s2 02 $OT_T1)"
check "resv_accept_same_table: the first accept commits" "$rc1" 0
check "resv_accept_same_table: the second waited" "$s2_blocked" 1
check "resv_accept_same_table: on the advisory lock of the day's tables" "$s2_advisory" 1
check "resv_accept_same_table: the second accept fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "resv_accept_same_table: with table_taken" "$(failed_with "$WORK/s2.out" table_taken)" yes
check "resv_accept_same_table: one current assignment, the first booking's" "$(query "select count(*) || ':' || min(right(reservation_id::text, 2)) from public.reservation_table where released_at is null")" "1:01"
check "resv_accept_same_table: the first booking is accepted, the second still pending" "$(query "select string_agg(right(id::text, 2) || '=' || status, ',' order by id) from public.reservation")" "01=accepted,02=pending"
check "resv_accept_same_table: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=resv_seat_vs_close
fresh_db resv_seat_vs_close
cl_fired_setup
resv_mk 03 accepted
query "insert into public.reservation_table (tenant_id, reservation_id, dining_table_id, assigned_at, assigned_by) values ('$TENANT_A', 'e1000000-0000-4000-8000-000000000003', '$OT_T1', '2026-11-10 10:00+00', '$OWNER_USER')" >/dev/null
CL_TOKEN=$(cl_token)
two_sessions_as "" "$(resv_seat s1 03 $OE_S1)" "$WAITER1" "$(cl_close s2 "$CL_TOKEN")"
check "resv_seat_vs_close (a): the seat commits" "$rc1" 0
check "resv_seat_vs_close (a): the close waited on the session row (FOR UPDATE against FOR SHARE)" "$s2_blocked" 1
check "resv_seat_vs_close (a): on a row lock, not an advisory lock" "$s2_advisory" 0
check "resv_seat_vs_close (a): the close commits after it" "$rc2" 0
check "resv_seat_vs_close (a): the booking is seated on that session" "$(query "select status || ':' || (table_session_id = '$OE_S1')::text from public.reservation where id = 'e1000000-0000-4000-8000-000000000003'")" "seated:true"
check "resv_seat_vs_close (a): the table is closed" "$(cl_closed)" t
check "resv_seat_vs_close (a): no deadlock" "$(fr_no_deadlock)" yes
drop_db

fresh_db resv_seat_vs_close_b
cl_fired_setup
resv_mk 03 accepted
query "insert into public.reservation_table (tenant_id, reservation_id, dining_table_id, assigned_at, assigned_by) values ('$TENANT_A', 'e1000000-0000-4000-8000-000000000003', '$OT_T1', '2026-11-10 10:00+00', '$OWNER_USER')" >/dev/null
CL_TOKEN=$(cl_token)
two_sessions_as "$WAITER1" "$(cl_close s1 "$CL_TOKEN")" "" "$(resv_seat s2 03 $OE_S1)"
check "resv_seat_vs_close (b): the close commits" "$rc1" 0
check "resv_seat_vs_close (b): the seat waited on the session row (FOR SHARE against FOR UPDATE)" "$s2_blocked" 1
check "resv_seat_vs_close (b): on a row lock, not an advisory lock" "$s2_advisory" 0
check "resv_seat_vs_close (b): the seat fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "resv_seat_vs_close (b): with session_closed" "$(failed_with "$WORK/s2.out" session_closed)" yes
check "resv_seat_vs_close (b): the booking stays accepted, with no session" "$(query "select status || ':' || (table_session_id is null)::text from public.reservation where id = 'e1000000-0000-4000-8000-000000000003'")" "accepted:true"
check "resv_seat_vs_close (b): the table is closed" "$(cl_closed)" t
check "resv_seat_vs_close (b): no deadlock" "$(fr_no_deadlock)" yes
drop_db

# Seating a combined booking against opening one of its tables (reservations review, migration 20261124100500). Booking 04 is accepted on OT_T1 and a free third table RJ_T3
# (the close-case fixture already has OE_S2 open on OT_T2); OE_S1 is open on OT_T1.
# app.seat_reservation_at locks the reservation row, the session FOR SHARE, then the dining_table rows of the unreleased assignment FOR UPDATE (id order), the lock public.open_table
# takes first on its table; open_table takes no reservation or session lock after it, so there is no cycle.
#   resv_seat_vs_open_joined: (a) the seat is parked after its table locks; the waiter's open_table(RJ_T3) waits on the dining_table ROW, then sees the table joined to the
#                             lead and fails with table_joined: T3 has no session. (b) open_table(RJ_T3) is parked (it holds the T3 row and has written its session); the seat
#                             waits on the T3 row, then finds T3 with a session of its own and releases it from the booking with a tables_split event: both commit, the booking is
#                             seated on OT_T1 with only T1 assigned. No deadlock either way.
RJ_T3=13000000-0000-4000-8000-000000001703
RJ_S3=14000000-0000-4000-8000-000000001703
resv_open() { # resv_open <label> <table> <session>: the waiter opens a table
  echo "insert into race.result select '$1', public.open_table('$2', '$3', 2)::text;"
}
resv_joined_setup() {
  cl_fired_setup
  query "insert into public.dining_table (id, tenant_id, name, position, created_by, updated_by) values ('$RJ_T3', '$TENANT_A', 'Tavolo 3 (demo)', 3, '$OWNER_USER', '$OWNER_USER')" >/dev/null
  resv_mk 04 accepted
  query "insert into public.reservation_table (tenant_id, reservation_id, dining_table_id, assigned_at, assigned_by)
      values ('$TENANT_A', 'e1000000-0000-4000-8000-000000000004', '$OT_T1', '2026-11-10 10:00+00', '$OWNER_USER'),
             ('$TENANT_A', 'e1000000-0000-4000-8000-000000000004', '$RJ_T3', '2026-11-10 10:00+00', '$OWNER_USER')" >/dev/null
}

CASE=resv_seat_vs_open_joined
fresh_db resv_seat_vs_open_joined_a
resv_joined_setup
two_sessions_as "" "$(resv_seat s1 04 $OE_S1)" "$WAITER2" "$(resv_open s2 $RJ_T3 $RJ_S3)"
check "resv_seat_vs_open_joined (a): the seat commits" "$rc1" 0
check "resv_seat_vs_open_joined (a): the open waited on the T3 row (FOR UPDATE against FOR UPDATE)" "$s2_blocked" 1
check "resv_seat_vs_open_joined (a): on a row lock, not an advisory lock" "$s2_advisory" 0
check "resv_seat_vs_open_joined (a): the open fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "resv_seat_vs_open_joined (a): with table_joined" "$(failed_with "$WORK/s2.out" table_joined)" yes
check "resv_seat_vs_open_joined (a): the booking is seated on OT_T1's session" "$(query "select status || ':' || (table_session_id = '$OE_S1')::text from public.reservation where id = 'e1000000-0000-4000-8000-000000000004'")" "seated:true"
check "resv_seat_vs_open_joined (a): T3 has no session" "$(query "select count(*) from public.table_session where dining_table_id = '$RJ_T3'")" 0
check "resv_seat_vs_open_joined (a): both tables stay assigned" "$(query "select count(*) from public.reservation_table where reservation_id = 'e1000000-0000-4000-8000-000000000004' and released_at is null")" 2
check "resv_seat_vs_open_joined (a): no deadlock" "$(fr_no_deadlock)" yes
drop_db

fresh_db resv_seat_vs_open_joined_b
resv_joined_setup
two_sessions_as "$WAITER2" "$(resv_open s1 $RJ_T3 $RJ_S3)" "" "$(resv_seat s2 04 $OE_S1)"
check "resv_seat_vs_open_joined (b): the open commits" "$rc1" 0
check "resv_seat_vs_open_joined (b): the seat waited on the T3 row (FOR UPDATE against FOR UPDATE)" "$s2_blocked" 1
check "resv_seat_vs_open_joined (b): on a row lock, not an advisory lock" "$s2_advisory" 0
check "resv_seat_vs_open_joined (b): the seat commits after it" "$rc2" 0
check "resv_seat_vs_open_joined (b): the booking is seated on OT_T1's session" "$(query "select status || ':' || (table_session_id = '$OE_S1')::text from public.reservation where id = 'e1000000-0000-4000-8000-000000000004'")" "seated:true"
check "resv_seat_vs_open_joined (b): T3 keeps its own open session" "$(query "select count(*) from public.table_session where dining_table_id = '$RJ_T3' and closed_at is null")" 1
check "resv_seat_vs_open_joined (b): only T1 is still assigned" "$(query "select string_agg(dining_table_id::text, ',') from public.reservation_table where reservation_id = 'e1000000-0000-4000-8000-000000000004' and released_at is null")" "$OT_T1"
check "resv_seat_vs_open_joined (b): one tables_split event, for T3" "$(query "select count(*) || ':' || min(data -> 'tableIds' ->> 0) from public.reservation_event where reservation_id = 'e1000000-0000-4000-8000-000000000004' and kind = 'tables_split'")" "1:$RJ_T3"
check "resv_seat_vs_open_joined (b): no deadlock" "$(fr_no_deadlock)" yes
drop_db

# The reservation mail outbox (reservations plan B3, migration 20261128100200). app.reservation_mail_claim_at takes due rows with FOR UPDATE SKIP LOCKED, so two claims at once
# never take the same row and never wait for each other. Fixture: three queued outbox rows of three bookings, all due at the fixed p_now; the sessions run as the migration owner.
#   resv_mail_claim: s1 claims two rows and is parked before commit (it holds their row locks); s2 claims two rows meanwhile, must not wait (skip locked), and gets only the
#                    third. Three distinct rows are sending with one attempt each, none handed out twice, no deadlock.
resv_mail_claim() { # resv_mail_claim <label> <limit>
  echo "insert into race.result select '$1', app.reservation_mail_claim_at($2, '2026-11-10 10:00+00')::text;"
}
CASE=resv_mail_claim
fresh_db resv_mail_claim
for n in 05 06 07; do
  resv_mk $n pending
  query "insert into public.reservation_email (tenant_id, id, reservation_id, kind, next_attempt_at)
      values ('$TENANT_A', 'e2000000-0000-4000-8000-0000000000$n', 'e1000000-0000-4000-8000-0000000000$n', 'received', '2026-11-10 09:00+00'::timestamptz + interval '$n seconds')" >/dev/null
done
two_sessions_as "" "$(resv_mail_claim s1 2)" "" "$(resv_mail_claim s2 2)"
check "resv_mail_claim: the first claim commits" "$rc1" 0
check "resv_mail_claim: the second claim commits" "$rc2" 0
check "resv_mail_claim: the second did not wait for the locked rows (skip locked)" "$s2_blocked" 0
check "resv_mail_claim: the first took two rows, the second the third" "$(query "select string_agg(label || '=' || jsonb_array_length(value::jsonb), ',' order by label) from race.result")" "s1=2,s2=1"
check "resv_mail_claim: three distinct rows were handed out, none twice" "$(query "select count(*) || ',' || count(distinct e ->> 'id') from race.result r, jsonb_array_elements(r.value::jsonb) e")" "3,3"
check "resv_mail_claim: all three are sending, one attempt each" "$(query "select count(*) from public.reservation_email where status = 'sending' and attempts = 1")" 3
check "resv_mail_claim: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# P2-1 A5 (F13): the PIN-change window. The old-PIN sign-in and the PIN change race 50 times; whatever the interleaving, no session opened with the old PIN survives.
CASE=pin_change_vs_old_pin_login
fresh_db pin_change_vs_old_pin_login
: >"$WORK/s1.out"
: >"$WORK/s2.out"
rc_all=0
for i in $(seq 1 50); do
  PCL_ATT=$(printf 'a7000000-0000-4000-8000-%012d' $((2000 + i)))
  PCL_SES=$(printf '5e000000-0000-4000-8000-%012d' $((2000 + i)))
  # Twenty refused sign-ins in an hour would lock the device (M11); each round starts with the device unlocked and its failure count reset.
  query "update public.venue_device set locked_at = null, unlocked_at = clock_timestamp() where id = '$D1'; insert into public.auth_attempt (id, tenant_id, device_id, app_user_id) values ('$PCL_ATT', '$TENANT_A', '$D1', '$W')" >/dev/null
  psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $SERVICE select public.pin_login_finish('$PCL_ATT', 'success', '$PCL_SES'); commit;" >>"$WORK/s1.out" 2>&1 &
  pcl1=$!
  psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER select public.record_pin_change('$W'); commit;" \
    -c "begin; $OWNER select public.finish_pin_change('$W', 'success'); commit;" >>"$WORK/s2.out" 2>&1 &
  pcl2=$!
  wait "$pcl1" || rc_all=1
  wait "$pcl2" || rc_all=1
done
[ "$rc_all" = 0 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "pin_change_vs_old_pin_login: all 100 calls committed" "$rc_all" 0
check "pin_change_vs_old_pin_login: no session of the old PIN is left open" "$(query "select count(*) from public.staff_session where app_user_id = '$W' and ended_at is null")" 0
check "pin_change_vs_old_pin_login: every sign-in was refused or ended by the change (50 in all)" \
  "$(query "select (select count(*) from public.auth_attempt where app_user_id = '$W' and outcome in ('failure', 'error')) + (select count(*) from public.staff_session where app_user_id = '$W' and end_reason = 'pin_reset')")" 50
check "pin_change_vs_old_pin_login: 50 attempts and 100 reset rows" \
  "$(query "select (select count(*) from public.auth_attempt where app_user_id = '$W' and outcome in ('failure', 'success', 'error')) || ',' || (select count(*) from public.auth_attempt where app_user_id = '$W' and outcome = 'pin_reset')")" "50,100"
check "pin_change_vs_old_pin_login: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# SP1 step 7 (lead decision Q-c and its lock-mode ruling, 2026-11-18; migration 20261206200400): the tenant-row lock. public.set_tenant_settings takes FOR NO KEY UPDATE on the
# tenant row before it reads or changes the sale VAT list; the sale VAT trigger (app.check_sale_vat_rate) takes FOR SHARE on the same row before it reads the list. Fixture, in each case's own copy:
# tenant A (five sale rates) with two menu items I1 and I2, each priced at 10 %.
#   sale-vat-off-vs-price-insert:  the owner switches 4 % off the sale list (parked before commit; it holds the tenant row FOR NO KEY UPDATE); a direct price insert at 4 % (as table
#                                  owner, so only the trigger stands in the way) waits on the tenant row inside the trigger, then meets the new list: vat_rate_invalid, no
#                                  price at 4 %. Without the trigger's lock the check reads the old list, the insert then waits on the foreign-key check and commits a price at a
#                                  switched-off rate (checked once with a mutated copy of the migration, MIGRATIONS_DIR).
#   sale-vat-off-vs-update-item:   the same through public.update_menu_item (price 3, vatRate 4): the second waits, then fails with vat_rate_invalid; the item keeps its 10 % price.
#   sale-vat-off-vs-set-coperto:   the same through public.set_sale_settings (coperto at 4 %): refused, no settings row. set_sale_settings takes the tenant row
#                                  FOR NO KEY UPDATE itself, so this case holds without the trigger's lock too (it checks the outcome, not the trigger).
#   update-item-vs-sale-vat-off:   the other order: update_menu_item at 4 % is parked (it holds FOR SHARE on the tenant row); the owner's switch-off waits for it, then commits. The
#                                  price at 4 % was written while 4 % was offered, so it stays; the list loses 4 %. Both commit, no deadlock.
#   menu-writers-no-wait:          two menu writers do not serialise on the lock: update_menu_item of I1 to 22 % is parked (a rate change, so the trigger holds FOR SHARE);
#                                  update_menu_item of I2 to 22 % (also a rate change) must NOT wait (FOR SHARE does not conflict with FOR SHARE): both commit.
#   settings-vs-fk-insert:         a settings change does not hold up the rest of the tenant: the switch-off is parked (FOR NO KEY UPDATE on the tenant row); an insert into
#                                  dining_table, whose foreign-key check takes FOR KEY SHARE on the tenant row, must NOT wait. With FOR UPDATE it would.
sv_setup() {
  query "insert into public.menu_item (id, tenant_id, name, category, course_default, position, created_by, updated_by) values
      ('5a1a0000-0000-4000-8000-000000000001', '$TENANT_A', 'Pane SV1 (demo)', 'Contorni', 'antipasti', 1, '$OWNER_USER', '$OWNER_USER'),
      ('5a1a0000-0000-4000-8000-000000000002', '$TENANT_A', 'Pane SV2 (demo)', 'Contorni', 'antipasti', 2, '$OWNER_USER', '$OWNER_USER');
    insert into public.menu_item_price (tenant_id, menu_item_id, price, vat_rate, valid_from, created_by) values
      ('$TENANT_A', '5a1a0000-0000-4000-8000-000000000001', 2, 10, '2026-10-01T00:00Z', '$OWNER_USER'),
      ('$TENANT_A', '5a1a0000-0000-4000-8000-000000000002', 2, 10, '2026-10-01T00:00Z', '$OWNER_USER')" >/dev/null
}
SV_I1=5a1a0000-0000-4000-8000-000000000001
SV_I2=5a1a0000-0000-4000-8000-000000000002
SV_OFF="select public.set_tenant_settings('{\"saleVatRates\":[0,5,10,22]}'::jsonb);"
sv_rates() { query "select array_to_string(app.sale_vat_rates('$TENANT_A'), ',')"; }
sv_at4() { query "select count(*) from public.menu_item_price where tenant_id = '$TENANT_A' and vat_rate = 4"; }

CASE=sale-vat-off-vs-price-insert
fresh_db sale_vat_off_vs_price_insert
sv_setup
two_sessions_as "$OWNER" "$SV_OFF" "" "insert into public.menu_item_price (tenant_id, menu_item_id, price, vat_rate, valid_from, created_by) values ('$TENANT_A', '$SV_I1', 3, 4, now(), '$OWNER_USER');"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "sale-vat-off-vs-price-insert: the switch-off commits" "$rc1" 0
check "sale-vat-off-vs-price-insert: the price insert waited for it" "$s2_blocked" 1
check "sale-vat-off-vs-price-insert: on a row lock (the tenant row), not an advisory lock" "$s2_advisory" 0
check "sale-vat-off-vs-price-insert: then it fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "sale-vat-off-vs-price-insert: with vat_rate_invalid" "$(failed_with "$WORK/s2.out" vat_rate_invalid)" yes
check "sale-vat-off-vs-price-insert: no price at 4 % exists" "$(sv_at4)" 0
check "sale-vat-off-vs-price-insert: the list is 0,5,10,22" "$(sv_rates)" "0,5,10,22"
check "sale-vat-off-vs-price-insert: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=sale-vat-off-vs-update-item
fresh_db sale_vat_off_vs_update_item
sv_setup
two_sessions_as "$OWNER" "$SV_OFF" "$OWNER" "select public.update_menu_item('$SV_I1', '{\"price\":3,\"vatRate\":4}'::jsonb);"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "sale-vat-off-vs-update-item: the switch-off commits" "$rc1" 0
check "sale-vat-off-vs-update-item: update_menu_item waited for it" "$s2_blocked" 1
check "sale-vat-off-vs-update-item: then it fails" "$([ "$rc2" != 0 ] && echo failed || echo succeeded)" failed
check "sale-vat-off-vs-update-item: with vat_rate_invalid" "$(failed_with "$WORK/s2.out" vat_rate_invalid)" yes
check "sale-vat-off-vs-update-item: no price at 4 % exists" "$(sv_at4)" 0
check "sale-vat-off-vs-update-item: the item keeps its single 10 % price" "$(query "select count(*) from public.menu_item_price where menu_item_id = '$SV_I1' and vat_rate = 10")" 1
check "sale-vat-off-vs-update-item: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=sale-vat-off-vs-set-coperto
fresh_db sale_vat_off_vs_set_coperto
sv_setup
two_sessions_as "$OWNER" "$SV_OFF" "$OWNER" "select public.set_sale_settings('{\"copertoAmount\":2,\"copertoVatRate\":4}'::jsonb);"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "sale-vat-off-vs-set-coperto: the switch-off commits" "$rc1" 0
check "sale-vat-off-vs-set-coperto: set_sale_settings waited for it" "$s2_blocked" 1
check "sale-vat-off-vs-set-coperto: then it fails with vat_rate_invalid" "$([ "$rc2" != 0 ] && failed_with "$WORK/s2.out" vat_rate_invalid || echo no)" yes
check "sale-vat-off-vs-set-coperto: no settings row was written" "$(query "select count(*) from public.sale_settings where tenant_id = '$TENANT_A'")" 0
check "sale-vat-off-vs-set-coperto: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=update-item-vs-sale-vat-off
fresh_db update_item_vs_sale_vat_off
sv_setup
two_sessions_as "$OWNER" "select public.update_menu_item('$SV_I1', '{\"price\":3,\"vatRate\":4}'::jsonb);" "$OWNER" "$SV_OFF"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
[ "$rc2" = 0 ] || cat "$WORK/s2.out" >&2
check "update-item-vs-sale-vat-off: the price update at 4 % commits" "$rc1" 0
check "update-item-vs-sale-vat-off: the switch-off waited for it (FOR NO KEY UPDATE against FOR SHARE)" "$s2_blocked" 1
check "update-item-vs-sale-vat-off: then it commits too" "$rc2" 0
check "update-item-vs-sale-vat-off: the price written while 4 % was offered stays" "$(sv_at4)" 1
check "update-item-vs-sale-vat-off: the list is 0,5,10,22" "$(sv_rates)" "0,5,10,22"
check "update-item-vs-sale-vat-off: one settings audit row" "$(query "select count(*) from public.audit_event where action = 'tenant.settings_changed'")" 1
check "update-item-vs-sale-vat-off: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=menu-writers-no-wait
fresh_db menu_writers_no_wait
sv_setup
two_sessions_as "$OWNER" "select public.update_menu_item('$SV_I1', '{\"vatRate\":22}'::jsonb);" "$OWNER" "select public.update_menu_item('$SV_I2', '{\"vatRate\":22}'::jsonb);"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
[ "$rc2" = 0 ] || cat "$WORK/s2.out" >&2
check "menu-writers-no-wait: the first update commits" "$rc1" 0
check "menu-writers-no-wait: the second did not wait (FOR SHARE locks do not conflict)" "$s2_blocked" 0
check "menu-writers-no-wait: the second commits" "$rc2" 0
check "menu-writers-no-wait: I1 and I2 are now at 22 %" "$(query "select count(*) from public.menu_item_price where menu_item_id in ('$SV_I1', '$SV_I2') and vat_rate = 22")" 2
check "menu-writers-no-wait: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=settings-vs-fk-insert
fresh_db settings_vs_fk_insert
sv_setup
two_sessions_as "$OWNER" "$SV_OFF" "" "insert into public.dining_table (id, tenant_id, name, position, created_by, updated_by) values ('5a1a0000-0000-4000-8000-0000000000d1', '$TENANT_A', 'Tavolo SV (demo)', 9, '$OWNER_USER', '$OWNER_USER');"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
[ "$rc2" = 0 ] || cat "$WORK/s2.out" >&2
check "settings-vs-fk-insert: the switch-off commits" "$rc1" 0
check "settings-vs-fk-insert: the insert did not wait (FOR KEY SHARE does not conflict with FOR NO KEY UPDATE)" "$s2_blocked" 0
check "settings-vs-fk-insert: the insert commits" "$rc2" 0
check "settings-vs-fk-insert: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# Opening stock (step 8 of docs/plans/2026-11-18-opening-stock.md). A fixture per case, as the database owner: one stock ingredient with no stock
# at Cella, and the owner's draft line of 25 kg at 0,80 there. The date of the carico is today's business date, or Cella's first receipt date if
# that is earlier (the fixture's invoices), so the date rule never answers first.
OP_ING=1a0e0000-0000-4000-8000-0000000000e1
OP_LINE=0d0e0000-0000-4000-8000-0000000000e1
OP_LINES="[{\"id\":\"$OP_LINE\",\"ingredientId\":\"$OP_ING\",\"qty\":25,\"unitCostEur\":0.8}]"
opening_setup() { # opening_setup: the ingredient, the owner's draft at Cella, and OP_DATE
  query "insert into public.ingredient (id, tenant_id, name, base_unit, is_stock) values ('$OP_ING', '$TENANT_A', 'Farina 00 carico (demo)', 'kg', true);" >/dev/null
  as_run "$OWNER" "select public.opening_draft_put('[{\"id\":\"$OP_LINE\",\"locationId\":\"$CELLA\",\"ingredientId\":\"$OP_ING\",\"qty\":25,\"unitCostEur\":0.8}]'::jsonb);"
  OP_DATE=$(query "select least(app.business_date('$TENANT_A', now()),
                                coalesce((select min(effective_on) from public.stock_movement where location_id = '$CELLA' and type = 'receipt'), 'infinity'::date))")
}
opening_sql() { echo "select public.post_opening_stock('$CELLA', '$OP_DATE', '$1', '$OP_LINES'::jsonb);"; }
opening_rows() { query "select (select count(*) from public.stock_opening) || '/' || (select count(*) from public.stock_movement where ingredient_id = '$OP_ING' and type = 'opening')"; }
op_count_line_sql() { echo "select public.count_record_lines('$SID', '[{\"ingredient_id\":\"$OP_ING\",\"qty\":$1,\"unit\":\"kg\"}]'::jsonb);"; }

CASE=opening-double-confirm
fresh_db opening_double_confirm
opening_setup
two_sessions_as "$OWNER" "$(opening_sql e0e00000-0000-4000-8000-0000000000e1)" "$OWNER" "$(opening_sql e0e00000-0000-4000-8000-0000000000e2)"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "opening-double-confirm: the first confirm commits" "$rc1" 0
check "opening-double-confirm: the second waited for the draft row locks" "$s2_blocked" 1
check "opening-double-confirm: and not for an advisory lock" "$s2_advisory" 0
check "opening-double-confirm: the second fails with opening_draft_changed" "$([ "$rc2" != 0 ] && failed_with "$WORK/s2.out" opening_draft_changed)" yes
check "opening-double-confirm: one operation, one movement" "$(opening_rows)" 1/1
check "opening-double-confirm: the draft is empty" "$(query "select count(*) from public.opening_draft_line")" 0
check "opening-double-confirm: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=opening-vs-count-close
fresh_db opening_vs_count_close
opening_setup
as_run "$CHEF" "select public.count_start('monthly', '$CELLA');"
SID=$(query "select id from public.count_session where status = 'open'")
as_run "$CHEF" "$(op_count_line_sql 0)"
two_sessions_as "$CHEF" "select public.count_close('$SID');" "$OWNER" "$(opening_sql e0e00000-0000-4000-8000-0000000000e3)"
[ "$rc1" = 0 ] || cat "$WORK/s1.out" >&2
check "opening-vs-count-close: the close commits" "$rc1" 0
check "opening-vs-count-close: the confirm waited for the stock lock" "$s2_advisory" 1
check "opening-vs-count-close: then it fails with opening_location_counted" "$([ "$rc2" != 0 ] && failed_with "$WORK/s2.out" opening_location_counted)" yes
check "opening-vs-count-close: no opening row" "$(opening_rows)" 0/0
check "opening-vs-count-close: the draft line is still there" "$(query "select count(*) from public.opening_draft_line")" 1
check "opening-vs-count-close: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=count-entry-vs-opening
fresh_db count_entry_vs_opening
opening_setup
PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER $(opening_sql e0e00000-0000-4000-8000-0000000000e4) $WAIT_GATE commit;" >"$WORK/s1.out" 2>&1 &
s1=$!
parked s1 "$s1"
# The confirm has passed its cut-off check (no count was open) and holds the stock lock. The chef starts a count: it commits.
as_run "$CHEF" "select public.count_start('monthly', '$CELLA');"
SID=$(query "select id from public.count_session where status = 'open'")
PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $CHEF $(op_count_line_sql 25) commit;" >"$WORK/s2.out" 2>&1 &
s2=$!
finished_or_blocked s2 "$s2"
s2_advisory=$(query "select count(*) from pg_locks l join pg_stat_activity a on a.pid = l.pid where a.datname = '$DB' and a.application_name = 's2' and l.locktype = 'advisory' and not l.granted")
query "insert into race.gate values (true)" >/dev/null
rc1=0 rc2=0
wait "$s1" || rc1=$?
wait "$s2" || rc2=$?
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "count-entry-vs-opening: the confirm commits" "$rc1" 0
check "count-entry-vs-opening: the count line waited for the stock lock" "$s2_advisory" 1
check "count-entry-vs-opening: then it commits" "$rc2" 0
check "count-entry-vs-opening: its expected_qty is 25 (the carico is in the snapshot)" \
  "$(query "select expected_qty from public.count_line where session_id = '$SID' and ingredient_id = '$OP_ING'")" 25.0000
check "count-entry-vs-opening: one operation, one movement" "$(opening_rows)" 1/1
check "count-entry-vs-opening: no deadlock" "$(fr_no_deadlock)" yes
drop_db

# Comanda per uscita (step 6): see the header.
FR_L3=e1190000-0000-4000-8000-000000190003
us_setup() { # us_setup: the M19 fixture; L1 in the 2nd uscita, L2 in the 1st, both sent with hold (L1 held)
  fr_setup
  query "update public.order_line set uscita = 2 where id = '$OE_L1'; update public.order_line set uscita = 1 where id = '$FR_L2';" >/dev/null
  as_run "$WAITER1" "select public.fire_course('$OE_S1', '{\"lineIds\":[\"$OE_L1\",\"$FR_L2\"],\"hold\":true}'::jsonb);"
}
us_call() { echo "insert into race.result select '$1', public.call_uscita('$OE_S1', '{\"uscita\":2}'::jsonb)::text;"; }
us_void() { echo "insert into race.result select '$1', public.void_line('$OE_L1', '{\"reason\":\"not_prepared\",\"clientUpdatedAt\":\"2026-10-24T10:30:00Z\"}'::jsonb)::text;"; }
us_reply() { query "select coalesce(value::jsonb -> 'conflict' ->> 'reason', 'changed:' || (value::jsonb ->> 'changed')) from race.result where label = '$1'"; }
us_calls() { query "select count(*) from public.uscita_call where table_session_id = '$OE_S1'"; }
us_reversals() { query "select count(*) from public.batch_movement where ref_id = '$OE_L1' and reverses_id is not null"; }

CASE=call-vs-not-prepared
fresh_db call_vs_not_prepared
us_setup
two_sessions_as "$WAITER1" "$(us_void s1)" "$WAITER2" "$(us_call s2)"
check "call-vs-not-prepared: the void commits" "$rc1" 0
check "call-vs-not-prepared: the call waited on the line row" "$s2_blocked" 1
check "call-vs-not-prepared: the call commits" "$rc2" 0
check "call-vs-not-prepared: the void reversed the portion" "$(us_reply s1)/$(us_reversals)" changed:true/1
check "call-vs-not-prepared: the call answers nothing_waiting, no row" "$(us_reply s2)/$(us_calls)" nothing_waiting/0
check "call-vs-not-prepared: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=not-prepared-vs-call
fresh_db not_prepared_vs_call
us_setup
two_sessions_as "$WAITER2" "$(us_call s1)" "$WAITER1" "$(us_void s2)"
check "not-prepared-vs-call: the call commits" "$rc1" 0
check "not-prepared-vs-call: the void waited on the line row" "$s2_blocked" 1
check "not-prepared-vs-call: the void commits" "$rc2" 0
check "not-prepared-vs-call: one call row" "$(us_reply s1)/$(us_calls)" changed:true/1
check "not-prepared-vs-call: the void answers uscita_called, no reversal" "$(us_reply s2)/$(us_reversals)" uscita_called/0
check "not-prepared-vs-call: no deadlock" "$(fr_no_deadlock)" yes
drop_db

CASE=two-calls
fresh_db two_calls
us_setup
two_sessions_as "$WAITER1" "$(us_call s1)" "$WAITER2" "$(us_call s2)"
check "two-calls: W1's call commits" "$rc1" 0
check "two-calls: W2's call waited on the line row" "$s2_blocked" 1
check "two-calls: W2's call commits" "$rc2" 0
check "two-calls: W1 changed, W2 already_called" "$(us_reply s1)/$(us_reply s2)" changed:true/already_called
check "two-calls: one row" "$(us_calls)" 1
check "two-calls: no deadlock" "$(fr_no_deadlock)" yes
drop_db

us_l3() { # us_l3: L3, a 2nd-uscita stew draft on S1
  query "insert into public.order_line (id, tenant_id, table_session_id, menu_item_id, course, qty, uscita, segue, unit_price, vat_rate, price_source, client_updated_at, created_by, updated_by)
    values ('$FR_L3', '$TENANT_A', '$OE_S1', '$OE_ITEM', 'secondi', 1, 2, true, 14, 10, 'menu', '2026-10-24T10:00:00Z', '$OT_W1', '$OT_W1');" >/dev/null
}
us_fire_l3() { echo "select public.fire_course('$OE_S1', '{\"lineIds\":[\"$FR_L3\"],\"hold\":true}'::jsonb);"; }
us_l3_after() { # held / which instant is later: fired (the fire committed after the call) or called
  query "select (select app.line_held(l.tenant_id, l))::text || '/' || case when l.fired_at > c.called_at then 'fired' else 'called' end
    from public.order_line l join public.uscita_call c on c.tenant_id = l.tenant_id and c.table_session_id = l.table_session_id and c.uscita = l.uscita
    where l.id = '$FR_L3'"
}

for order in fire-first call-first; do
  CASE=fire-hold-vs-call-$order
  fresh_db fire_hold_vs_call_${order//-/_}
  us_setup
  us_l3
  if [ "$order" = fire-first ]; then
    two_sessions_as "$WAITER1" "$(us_fire_l3)" "$WAITER2" "$(us_call s2)"
  else
    two_sessions_as "$WAITER2" "$(us_call s1)" "$WAITER1" "$(us_fire_l3)"
  fi
  check "fire-hold-vs-call ($order): both commit" "$rc1$rc2" 00
  check "fire-hold-vs-call ($order): L3 is fired" "$(query "select state from public.order_line where id = '$FR_L3'")" fired
  check "fire-hold-vs-call ($order): one call row" "$(us_calls)" 1
  # Neither session waits (the call's FOR UPDATE skips L3, still a draft in its snapshot), so the parked one commits second: with the
  # fire parked the call commits first and L3's ticket instant is called_at; with the call parked the fire is later and it is fired_at.
  [ "$order" = fire-first ] && want=false/called || want=false/fired
  check "fire-hold-vs-call ($order): L3 is not held; its ticket instant greatest(fired_at, called_at) is the expected one" "$(us_l3_after)" "$want"
  check "fire-hold-vs-call ($order): no deadlock" "$(fr_no_deadlock)" yes
  drop_db
done

CASE=backfill-lock
fresh_db backfill_lock
fr_setup
PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; select app.uscite_backfill_open_sessions(); $WAIT_GATE commit;" >"$WORK/s1.out" 2>&1 &
s1=$!
parked s1 "$s1"
plain=$(PGOPTIONS="${PGOPTIONS:-} -c lock_timeout=2s" query "select count(*) from public.order_line" 2>&1 || true)
PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; select id from public.order_line for share; commit;" >"$WORK/s2.out" 2>&1 &
s2=$!
finished_or_blocked s2 "$s2"
s2_blocked=$(query "select count(*) from pg_stat_activity where datname = '$DB' and application_name = 's2' and wait_event_type = 'Lock'")
query "insert into race.gate values (true)" >/dev/null
rc1=0 rc2=0
wait "$s1" || rc1=$?
wait "$s2" || rc2=$?
check "backfill-lock: a plain read answers while the backfill holds its lock" "$plain" 2
check "backfill-lock: a FOR SHARE read waits for it" "$s2_blocked" 1
check "backfill-lock: both commit" "$rc1$rc2" 00
drop_db

# SP3 step 3 fix (plan 3.1.4, lead's review): platform.staff and public.app_user are guarded against each other, and each guard serialises on the auth user before it
# checks the other table (without the lock, a staff row and a member row for one auth user could both commit under READ COMMITTED). The first session inserts and parks
# before commit; the second must wait for the first and then be refused. Staff first then member, and member first then staff, for platform_support and platform_admin.
SP3_X=a3000000-0000-4000-8000-0000000000f1
sp3_user() { query "insert into auth.users (id, email) values ('$SP3_X', 'person-f1@example.test')" >/dev/null; }
sp3_member() { echo "insert into public.app_user (tenant_id, auth_id, role, display_name) values ('$TENANT_A', '$SP3_X', '$1', 'Persona Demo');"; }
sp3_staff() { echo "insert into platform.staff (auth_id, role) values ('$SP3_X', '$1');"; }
sp3_rows() { query "select (select count(*) from platform.staff where auth_id = '$SP3_X') || ',' || (select count(*) from public.app_user where auth_id = '$SP3_X')"; }

CASE=sp3-staff-then-member
fresh_db sp3_staff_then_member
sp3_user
two_sessions_as "" "$(sp3_staff platform_support)" "" "$(sp3_member owner)"
check "sp3-staff-then-member: the staff insert commits" "$rc1" 0
check "sp3-staff-then-member: the member insert waited for the staff session" "$s2_blocked" 1
check "sp3-staff-then-member: the member insert is refused with platform_staff_member_role" "$(failed_with "$WORK/s2.out" platform_staff_member_role)" yes
check "sp3-staff-then-member: one staff row and no member row" "$(sp3_rows)" "1,0"
drop_db

CASE=sp3-member-then-staff
fresh_db sp3_member_then_staff
sp3_user
two_sessions_as "" "$(sp3_member owner)" "" "$(sp3_staff platform_support)"
check "sp3-member-then-staff: the member insert commits" "$rc1" 0
check "sp3-member-then-staff: the staff insert waited for the member session" "$s2_blocked" 1
check "sp3-member-then-staff: the staff insert is refused with platform_support_has_member_row" "$(failed_with "$WORK/s2.out" platform_support_has_member_row)" yes
check "sp3-member-then-staff: one member row and no staff row" "$(sp3_rows)" "0,1"
drop_db

CASE=sp3-admin-staff-then-chef
fresh_db sp3_admin_staff_then_chef
sp3_user
two_sessions_as "" "$(sp3_staff platform_admin)" "" "$(sp3_member chef)"
check "sp3-admin-staff-then-chef: the staff insert commits" "$rc1" 0
check "sp3-admin-staff-then-chef: the chef insert waited" "$s2_blocked" 1
check "sp3-admin-staff-then-chef: the chef insert is refused with platform_staff_member_role" "$(failed_with "$WORK/s2.out" platform_staff_member_role)" yes
check "sp3-admin-staff-then-chef: one staff row and no member row" "$(sp3_rows)" "1,0"
drop_db

CASE=sp3-chef-then-admin-staff
fresh_db sp3_chef_then_admin_staff
sp3_user
two_sessions_as "" "$(sp3_member chef)" "" "$(sp3_staff platform_admin)"
check "sp3-chef-then-admin-staff: the chef insert commits" "$rc1" 0
check "sp3-chef-then-admin-staff: the staff insert waited" "$s2_blocked" 1
check "sp3-chef-then-admin-staff: the staff insert is refused with platform_admin_member_role" "$(failed_with "$WORK/s2.out" platform_admin_member_role)" yes
check "sp3-chef-then-admin-staff: one member row and no staff row" "$(sp3_rows)" "0,1"
drop_db

# A role or auth_id update takes the lock of the old and the new auth user: moving a staff row onto a user while that user's member row is uncommitted waits and is refused.
CASE=sp3-staff-move-vs-member
fresh_db sp3_staff_move_vs_member
sp3_user
query "insert into auth.users (id, email) values ('a3000000-0000-4000-8000-0000000000f2', 'person-f2@example.test'); insert into platform.staff (auth_id, role) values ('a3000000-0000-4000-8000-0000000000f2', 'platform_support')" >/dev/null
two_sessions_as "" "$(sp3_member owner)" "" "update platform.staff set auth_id = '$SP3_X' where auth_id = 'a3000000-0000-4000-8000-0000000000f2';"
check "sp3-staff-move-vs-member: the member insert commits" "$rc1" 0
check "sp3-staff-move-vs-member: the staff update waited for the member session" "$s2_blocked" 1
check "sp3-staff-move-vs-member: the staff update is refused with platform_support_has_member_row" "$(failed_with "$WORK/s2.out" platform_support_has_member_row)" yes
check "sp3-staff-move-vs-member: the staff row stayed where it was" "$(query "select count(*) from platform.staff where auth_id = 'a3000000-0000-4000-8000-0000000000f2'")" 1
drop_db

# SP3 step 3 (lead's review): two guard calls whose auth_id changes CROSS. A crossing on one table cannot be built (app_user.auth_id is globally unique and platform.staff.auth_id is its
# primary key, so A to B with B to A collides at once), but the two guards share the lock rows: a staff row moving X to Y (staff guard: old X, new Y) and a member row moving Y to X
# (app_user guard: old Y, new X) both need the lock rows of X and Y. Both updates are refused by the guards (that is the point), but only after taking the locks. The window between the
# two inserts of one guard call is microseconds, so a test-only BEFORE INSERT trigger on platform.auth_lock (created in this scratch database only, never in a migration) sleeps before
# each row: both sessions then sit between their two inserts at the same time. With the lock rows inserted in the order (new, old) this is a deadlock every time (Postgres chooses a
# victim: "deadlock detected"); inserted in sorted order, the second session waits for the first and both finish. The fixture rows made their own lock rows, which are deleted first
# (once a lock row is committed the insert stage no longer waits).
CASE=sp3-crossing-auth-id-changes
fresh_db sp3_crossing_auth_id_changes
CX=c5000000-0000-4000-8000-000000000002
CY=c5000000-0000-4000-8000-000000000003
query "insert into auth.users (id, email) values ('$CX', 'cx@example.test'), ('$CY', 'cy@example.test');
       insert into platform.staff (auth_id, role, is_active) values ('$CX', 'platform_support', false);
       insert into public.app_user (tenant_id, auth_id, role, display_name) values ('$TENANT_A', '$CY', 'chef', 'Persona Demo');
       delete from platform.auth_lock;
       create function race.slow_lock_row() returns trigger language plpgsql as \$\$ begin perform pg_sleep(0.4); return new; end \$\$;
       create trigger slow_lock_row before insert on platform.auth_lock for each row execute function race.slow_lock_row()" >/dev/null
PGAPPNAME=s1 psql -X -q -d "$DB" -c "begin; $WAIT_GATE update platform.staff set auth_id = '$CY' where auth_id = '$CX'; commit;" >"$WORK/c1.out" 2>&1 &
c1=$!
PGAPPNAME=s2 psql -X -q -d "$DB" -c "begin; $WAIT_GATE update public.app_user set auth_id = '$CX' where auth_id = '$CY'; commit;" >"$WORK/c2.out" 2>&1 &
c2=$!
parked s1 "$c1"
parked s2 "$c2"
query "insert into race.gate values (true)" >/dev/null
wait "$c1" || true
wait "$c2" || true
check "sp3-crossing-auth-id-changes: no deadlock between the two guard calls" "$(cat "$WORK/c1.out" "$WORK/c2.out" | grep -c 'deadlock detected')" 0
check "sp3-crossing-auth-id-changes: the staff move was refused by the staff guard" "$(failed_with "$WORK/c1.out" platform_support_has_member_row)" yes
check "sp3-crossing-auth-id-changes: the member move was refused by the app_user guard" "$(failed_with "$WORK/c2.out" platform_staff_member_role)" yes
check "sp3-crossing-auth-id-changes: no row moved" "$(query "select (select count(*) from platform.staff where auth_id = '$CX') || ',' || (select count(*) from public.app_user where auth_id = '$CY')")" "1,1"
drop_db

# Merge ingredients (20261213100100_merge_ingredients.sql; code review 2026-12-13). approve_invoice locks invoice -> items -> cost locks
# -> recipe graph (shared); the merge locks invoices -> items -> recipe graph (exclusive) -> stock locks, and takes no cost lock.
#   merge-vs-approve: session h holds MAN-1 (Manzo's item). The merge of Manzo into Sedano starts and waits for MAN-1; the approval of
#                     invoice 3 (items VIT-1 and SED-1, Sedano's) then runs. With the graph taken first, the merge would hold the graph
#                     while waiting for MAN-1, the approval would hold SED-1 while waiting for the graph, and once h lets go the merge
#                     would wait for SED-1: a deadlock. With the graph after the items, both commit.
CASE=merge-vs-approve
fresh_db merge_vs_approve
PGAPPNAME=h psql -X -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "begin; select 1 from public.supplier_item where id = '$ITEM' for update; $WAIT_GATE commit;" \
  >"$WORK/h.out" 2>&1 &
h=$!
parked h "$h"
PGAPPNAME=s1 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" \
  -c "begin; $OWNER select public.merge_ingredients('$BEEF', '$SEDANO'); commit;" >"$WORK/s1.out" 2>&1 &
s1=$!
finished_or_blocked s1 "$s1"
PGAPPNAME=s2 psql -X -v ON_ERROR_STOP=1 -q -d "$DB" -c "begin; $OWNER $(approve $INV3) commit;" \
  >"$WORK/s2.out" 2>&1 &
s2=$!
finished_or_blocked s2 "$s2"
query "insert into race.gate values (true)" >/dev/null
rc_h=0 rc1=0 rc2=0
wait "$h" || rc_h=$?
wait "$s1" || rc1=$?
wait "$s2" || rc2=$?
[ "$rc1$rc2" = 00 ] || cat "$WORK/s1.out" "$WORK/s2.out" >&2
check "merge-vs-approve: the item holder commits" "$rc_h" 0
check "merge-vs-approve: the merge commits" "$rc1" 0
check "merge-vs-approve: the approval commits" "$rc2" 0
check "merge-vs-approve: no deadlock reported" "$(cat "$WORK/s1.out" "$WORK/s2.out" | grep -c 'deadlock detected')" 0
check "merge-vs-approve: Manzo is merged into Sedano and its item points at Sedano" \
  "$(query "select (select merged_into from public.ingredient where id = '$BEEF') || ',' || (select ingredient_id from public.supplier_item where id = '$ITEM')")" \
  "$SEDANO,$SEDANO"
drop_db

"${PSQL[@]}" -d postgres -c "drop database if exists $TEMPLATE" >/dev/null
if [ "$failures" -gt 0 ]; then
  echo "$failures race check(s) failed" >&2
  exit 1
fi
echo "all race checks passed"
