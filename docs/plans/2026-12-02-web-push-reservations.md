# Web push for new reservations (founder 2026-12-02)

Status: approved by the lead 2026-12-02 (conditions in §8). Branches `feat/web-push-reservations` (PR A) and `feat/web-push-client` (PR B).
ADR: `docs/adr/adr-051-web-push.md` (PR A), which reverses part of ADR-006 (in-app only).

## 1. Scope
- Owner and admin get a push when a new reservation is created, on each device where they turned notifications on.
- What triggers a push:
  - **online requests** (status `pending`): «Nuova richiesta di prenotazione»;
  - **staff bookings** (`source = 'staff'`) and **Claude bookings** (`'claude'`): «Nuova prenotazione».
  - All three notify. The person who created the booking is never notified (for Claude, that is the member whose grant made it).
  - These titles are marked // (da approvare).
- Nothing else is pushed: no accept, decline or cancel events, and no alerts.
- Targets:
  - iPhone Home-Screen PWA (iOS 16.4+);
  - Android Chrome and desktop browsers come with it, with no extra code.

## 2. Payload (minimal; the push services are third parties)
`{"v":1,"type":"reservation.new","venue":"<tenant name>","url":"/prenotazioni?data=YYYY-MM-DD"}`
- It never contains the guest's name, phone, party size, notes, time or costs.
- It is encrypted end to end (RFC 8291 aes128gcm), so Apple, Google and Mozilla see only the ciphertext, its length and the timing.
- Push headers: `TTL: 3600`, `Urgency: high`, `Topic` = a short hash, so a backlog of new bookings collapses to the last one.

## 3. Data (PR A, migration `20261209100000_web_push.sql`)
- **`public.push_subscription`**:
  - columns: `tenant_id`, `id`, `app_user_id`, `endpoint` (unique), `p256dh`, `auth`, `user_agent` (≤ 200 characters), `created_at`, `last_ok_at`, `failed_at`, `fail_count`;
  - RLS: a user sees only their own rows (tenant and app_user); there are no direct write grants.
- **Write procedures**: `public.push_subscribe(jsonb)` and `public.push_unsubscribe(endpoint)`.
  - Both are SECURITY DEFINER with `search_path=''`, and their first statement checks the role is owner or admin.
  - `push_subscribe` validates the endpoint: `https://` on a push-service host from an allowlist (`fcm.googleapis.com`, `updates.push.services.mozilla.com`, `*.push.apple.com`, `*.notify.windows.com`), at most 1024 characters. This blocks SSRF, because the cron job POSTs to that URL.
  - It also validates the keys (base64url, p256dh 65 bytes, auth 16 bytes).
  - If the endpoint already exists, it is upserted under the new user (a device changing hands), and the move is audited.
- **`public.push_outbox`**: one row per event: `tenant_id`, `id`, `kind`, `business_date`, `exclude_user`, `created_at`.
- **`public.push_delivery`**: one row per outbox row and subscription.
  - It is unique on (outbox, subscription), which makes delivery idempotent.
  - Status `queued | sending | sent | failed | gone`; also attempts, lease and error code.
  - Both outbox tables have RLS on with no policies and no grants, as `reservation_email` does.
- **How rows get written**: an AFTER INSERT trigger on `public.reservation` writes the outbox row plus its deliveries in the same transaction.
  - Deliveries go to the tenant's owner/admin subscriptions, minus `app.app_user_id()`, the creator.
  - One trigger covers all three paths, so none of the three create procedures has to change.
- **Claim and finish**: `app.push_due`, `app.push_claim_at` and `app.push_finish_at`, a copy of `reservation_mail_*`:
  - claim uses SKIP LOCKED with a 120 s lease;
  - backoff of 1, 5 and 15 minutes, with at most 4 attempts;
  - the role is checked again at claim, so a user who has since been demoted gets nothing.
  - `finish` with `gone` (the push service answered 404 or 410) **deletes the subscription**, and its deliveries cascade.
- **Wrappers**: `public.push_claim` and `public.push_finish` are callable by `service_role` only.
- **pg_cron**:
  - `web-push` runs every minute, only when something is due (`app.call_cron_route('/api/cron/push') where app.push_due()`), so the delay is at most about 60 s;
  - outbox rows older than 7 days are deleted daily.
- **Lists and pins**:
  - `job_run` gains the job `web-push`;
  - the audit actions gain `push.subscribed` and `push.unsubscribed` (endpoint host only);
  - `push_delivery` and `push_outbox` join the demo purge list, but not the subscriptions (those are device settings);
  - the RLS, table and function pins are re-pinned on purpose.

## 4. Sending (PR A)
- **Encryption without a library**: `src/server/push/webpush.ts` does VAPID (an ES256 JWT, `aud` = the endpoint's origin, a 12 h expiry) and aes128gcm with `node:crypto` (ECDH P-256, HKDF, AES-128-GCM).
  - That is about 120 lines and adds no dependency.
  - The `web-push` npm package would bring in 5 transitive packages (http_ece, jws, asn1.js, https-proxy-agent, minimist) for the same work.
  - It is proven by the RFC 8291 Appendix A test vector (fixed keys and salt, so the ciphertext must match byte for byte) and by a JWT verify round trip.
- **The cron route**: `/api/cron/push` (`withCron`, as reservation-mail) claims up to 50 deliveries, sends with a 10 s timeout each, then calls finish:
  - 201 → `sent`;
  - 404 or 410 → `gone`;
  - 413 or 400 → `rejected`;
  - other answers → backoff.
  - It never follows redirects and logs codes only. The Supabase secret key is used only through `withCron`, which is already allowed.

## 5. Client (PR B)
- **`public/sw.js`**: adds only two listeners, and nothing about caching changes:
  - `push` → `showNotification(title from type, {body: venue, tag, data:{url}})`;
  - `notificationclick` → focus an open tab and navigate it, else `clients.openWindow(url)`. Same-origin paths only.
- **The «Notifiche» card** in `/impostazioni`, linked from Altro, shown to owner and admin:
  - «Attiva notifiche», «Disattiva» and «Invia una prova»;
  - on iOS outside standalone mode it shows «Aggiungi Costì alla schermata Home per ricevere le notifiche» instead of the button;
  - if permission was denied, it explains how to re-enable notifications in the browser settings.
- **APIs**:
  - `POST/DELETE /api/push/subscription` → the procedures;
  - `POST /api/push/test`: the user's own subscriptions only, at most 3 per 10 minutes, sent directly with the same module (the VAPID private key is server-only, and no Supabase secret key is needed).
  - The public key comes from `NEXT_PUBLIC_VAPID_PUBLIC_KEY`.
- **Tests**:
  - Vitest: SW push and click, the subscribe and test routes, the card's three states;
  - Playwright: the settings card with permission granted in Chromium.

## 6. Founder steps (no private key in any transcript)
1. On their own computer, run `node scripts/vapid-keys.mjs`.
   - It prints only the public key.
   - It writes the private key to `./.vapid-private` with mode 0600; that path is gitignored.
2. Add the private key to Vercel: `vercel env add VAPID_PRIVATE_KEY production < .vapid-private` (and again for preview if wanted), then `rm .vapid-private`.
3. Add two plain variables in Vercel:
   - `NEXT_PUBLIC_VAPID_PUBLIC_KEY` = the printed public key;
   - `VAPID_SUBJECT` = the app's https URL from client-facts.
4. Redeploy. Rotating the keys invalidates every subscription, so each device has to opt in again.

## 7. Tests (first) and acceptance
- pgTAP 460:
  - roles: chef and waiter get 42501, anon cannot execute;
  - RLS: own rows only, across tenants;
  - the endpoint allowlist and key validation;
  - the trigger for each of the three sources, and the creator excluded;
  - claim, lease and backoff, and `gone` deleting the subscription;
  - the 7-day retention, and the purge.
- AT (founder, on staging): an iPhone PWA receives the test push and a push for a new online request; tapping it opens /prenotazioni on that date.

## 8. The lead's OK (2026-12-02) and what changed in the build
- **Conditions:**
  - (a) A delay of at most 60 s is fine; there is no pg_net kick. The minute job calls the route only when a delivery is due (`where app.push_due()`).
  - (b) The allowlist is OK; hosts match exactly or by exact suffix, never by substring (`.push.apple.com`, `.notify.windows.com`).
  - 1: A booking that rolls back leaves no outbox row. pgTAP 460 counts the outbox inside the connector's prepare.
  - 2: An online request (no app user) notifies every active owner and admin subscriber. pgTAP 460.
  - 3: The crypto module never logs. Errors are codes; the cron logs ids, outcomes and codes only (Vitest checks the log).
  - 4: A no-CLI founder variant: open `.vapid-private` locally, paste its content into Vercel › Settings › Environment Variables
    (`VAPID_PRIVATE_KEY`, Production, Sensitive), then delete the file. Never through a chat.
- **Built differently from §3 (on purpose):**
  - Subscriptions are unique on (venue, endpoint), not on the endpoint alone, so one browser can follow two venues of the same person.
  - Subscriptions are not in the demo purge list (a device setting, like `tenant_vat_rate`): `app.tenant_has_operational_data` stays unchanged, and the
    foreign key to the user cascades when a demo user is deleted. pgTAP 194 names the exception.
  - The outbox retention runs at every claim (rows older than 7 days are deleted) instead of a second daily job, so there is one new cron job only.
  - Audit entity `app_user` with actions `app_user.push_subscribed` and `app_user.push_unsubscribed` (no new entity type).
  - At most 10 subscriptions per person and venue (`too_many_subscriptions`).
  - A repeat subscribe of the same browser writes no audit row; a browser that changes hands within the venue does (`moved`).
  - The founder script is `scripts/vapid-keys.ts` (`npx tsx scripts/vapid-keys.ts`, as the other founder scripts).
  - `push_unsubscribe` is open to any role (not owner/admin only): a person demoted since may still remove their own browser.
  - A browser moving to another person keeps the 10-per-person cap and drops its queued deliveries; two first subscribes at once end as one row (`on conflict`).
  - Push-service answers: 2xx sent; 404/410 gone; 401, 403, 408, 429 and 5xx retried; any other answer (a redirect, 400, 413) rejected for good.
  - The cron stops starting new rounds of sends after 40 s, so a run always finishes inside its 60 s.
  - The trigger sits on the booking's first event (`reservation_event`, kind `requested` or `created_by_staff`), not on `reservation`: the event's
    `created_by` names the creator on every path (null for the public request, the grant's member for Claude), where the session context did not.

## 9. PR B as built
- **`public/sw.js`**: `push` (title by type, the venue as the body, `tag` = type and link, a plain notification for an unreadable payload) and
  `notificationclick` (a same-origin path only, else /prenotazioni; it focuses an open window and navigates it, or opens one). Caching is unchanged.
- **`/impostazioni/notifiche`** (Impostazioni › «Notifiche», owner and admin): «Attiva notifiche» asks for the permission from the tap, subscribes,
  and saves; «Disattiva» and «Invia una prova». On iOS outside the Home Screen app it shows «Aggiungi Costì alla schermata Home per ricevere le
  notifiche». An already subscribed browser is saved again on load (idempotent).
- **Routes**:
  - `POST /api/push/subscription`: owner and admin;
  - `DELETE /api/push/subscription`: any role, own rows;
  - `POST /api/push/test`: owner and admin, the caller's own browsers (RLS), 3 per 10 minutes per server instance; a `gone` answer removes the browser.
- **Menu**: Impostazioni gains «Notifiche» and «Costi fissi» (`/costi/impostazioni`, gated by `canReadCosts` as the page). On that page the current
  pill is now «Costi fissi»; the «Torna ai costi» back link stays.
- **Tests (lean)**: SW push and click; one happy path per route plus the roles and the test limit; the card's support states; one Playwright path.
