# ADR-051: Web push as the first outbound notification channel, with a minimal payload

- **Status:** proposed
- **Date:** 2026-12-02 · **Decided by:** founder for scope (2026-12-02: owner and admin are told when a new reservation arrives, on the iPhone Home
  Screen app, opt-in per person and device); design by the server builder, approved by the lead on 2026-12-02 (with conditions).
- **Plan:** `docs/plans/2026-12-02-web-push-reservations.md`. Migration `20261209100000_web_push.sql`; pgTAP `460`.
- **Partly reverses:** ADR-006 (the alert pipeline is in-app only). Alerts stay in-app; only the reservation events of Decision 1 go out, and only as a push.
- **Builds on:** ADR-003 (tenant_id, RLS, roles in Postgres), ADR-022 (the service worker), ADR-032 (the reservation e-mail outbox), ADR-050 (Claude bookings).

## Context
- A request from the public booking page waits until someone opens Prenotazioni. The founder wants the owner's phone to ring.
- ADR-006 kept every alert in the app to avoid a third party holding venue data. Web push needs one: the browser's push service (Apple, Google,
  Mozilla, Microsoft). It is the only outbound channel that needs no app store, no phone number and no new provider contract.
- iOS 16.4+ allows web push only for a site added to the Home Screen, and only after a tap on a button (a user gesture).

## Decision
1. **One event, one channel.** A new reservation (an online request, a staff booking, a Claude booking) is pushed to every active owner and admin
   of the venue who turned notifications on, on each such browser, except the person who created it. Nothing else is pushed in v1.
   **Amended 2027-01-01 (founder):** a cancellation by the guest, through the public link, is pushed too, to the same people:
   `reservation.cancelled` for a confirmed booking, `reservation.request_cancelled` for a request not confirmed yet (told apart by an earlier
   `accepted` or `created_by_staff` event). The trigger reads the event `cancelled_by_customer`, which only the public cancel writes, so a decline,
   a no-show and the jobs stay silent. Same payload, topic and delivery rules. Migration `20270101100000_push_guest_cancellation.sql`; pgTAP `476`.
2. **The payload is minimal:** `{v, type, venue, url}`, where `url` is `/prenotazioni?data=YYYY-MM-DD`. No guest name, phone, party size, time,
   notes or cost. It is encrypted end to end (RFC 8291 aes128gcm), so a push service sees only the ciphertext, its size and the time. The
   notification text is built by the service worker from the type and the venue.
3. **A database outbox, in the reservation's transaction.** An AFTER INSERT trigger on the booking's first event (`public.reservation_event`, kind `requested` or `created_by_staff`, whose `created_by` names the creator; since 2027-01-01 also on `cancelled_by_customer`, which has none) writes `push_outbox` and one
   `push_delivery` per subscription. A booking that rolls back (the connector's prepare dry run) leaves nothing. A minute pg_cron job
   (`web-push`) calls `/api/cron/push` only when a delivery is due. Retries are bounded (1, 5 and 15 minutes, 4 attempts). A 404 or 410 from the
   push service deletes the subscription. Outbox rows older than 7 days are deleted by the next claim (so only while pushes still flow; idle rows wait for it).
4. **Subscriptions are per person, venue and browser** (`push_subscription`, unique on venue and endpoint). They are readable only by their
   owner (RLS) and written only through `push_subscribe` / `push_unsubscribe` (owner or admin, audited with the endpoint's host only). An
   endpoint must be https on an allowlisted push service: exact `fcm.googleapis.com` and `updates.push.services.mozilla.com`, or a host ending
   in `.push.apple.com` or `.notify.windows.com`. It is checked in Postgres and again before every request, because the cron POSTs to it (SSRF).
5. **No library.** VAPID (RFC 8292, an ES256 token per endpoint origin) and the encryption are about 150 lines on `node:crypto`. They are proven by
   the RFC 8291 Appendix A vector byte for byte and by an independent decrypt. The `web-push` package would add five transitive dependencies for the same work.
6. **Keys.** The VAPID private key lives only in Vercel (`VAPID_PRIVATE_KEY`, Sensitive); the public key is `NEXT_PUBLIC_VAPID_PUBLIC_KEY`, and
   `VAPID_SUBJECT` is the app's https URL. The founder makes them with `scripts/vapid-keys.ts`, which prints only the public key and writes the
   private one to a git-ignored file with mode 0600. The route refuses a public key that does not belong to the private one. The Supabase
   secret key is used only by the cron route (`withCron`), as before.

## Alternatives
- **E-mail to the owner:** already possible (Resend), but slow to notice during service and it would add another personal address to a third party.
- **SMS or WhatsApp:** a paid provider, phone numbers as data, a contract. Not for v1.
- **The `web-push` npm package:** maintained and fine, but five transitive dependencies (http_ece, jws, asn1.js, https-proxy-agent, minimist).
  Its crypto is the same RFC, and the vector test gives the same assurance.
- **Sending from the trigger with pg_net:** this would put the VAPID key in the database and make the send part of the reservation's transaction. Refused.
- **An immediate pg_net kick on every insert:** the lead chose a delay of at most about 60 s instead (2026-12-02), so the public booking path cannot wake the route at will.

## Consequences
- A new third party per subscription (the browser vendor's push service) receives an opaque, encrypted message per new booking or guest cancellation. The privacy notice should
  name web push as a channel the staff chose (founder step, with the next privacy review).
- Key rotation invalidates every subscription, so each device opts in again.
- Notifications arrive within about a minute. The service worker must show one for every push; iOS revokes the permission of a site that does not.
- Demo purge: the outbox and the deliveries are purged; subscriptions are device settings (not in the list), cleared by the cascade when a demo user goes.
