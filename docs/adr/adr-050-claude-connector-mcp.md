# ADR-050 — The Claude connector (MCP): Supabase OAuth, a grant per person and client, read-only enforced in Postgres

- **Status:** proposed
- **Date:** 2026-11-28 · **Decided by:** founder for scope (2026-11-28: after SP3, before SP4/SP5; read-only; owner and admin; bookings as
  counts only; a per-tenant switch, off by default); design by the MCP planner, for the lead's approval.
- **Plan:** `docs/plans/2026-11-29-mcp-connector.md`. Migrations `20261208101300`–`101700`; pgTAP `448`–`453`.
- **Builds on:** ADR-003 (tenant_id, RLS, roles in Postgres), ADR-010 (PIN accounts), ADR-029 (30-day sessions), ADR-036 (second factor),
  ADR-037 (one identity, modes set by the hook), ADR-038 (memberships), ADR-039 (entitlements, SP5).

## Context
- The founder wants owners and admins to ask Claude about their venue from their own Claude account (custom connector, Claude Max
  included). The connector must use the person's own Costì login, carry tenant and role so that RLS applies, never use the secret key
  (`CLAUDE.md` rule 2), audit every call and rate-limit per tenant.
- MCP (2025-11-25) treats the server as an OAuth 2.1 resource server with a separate authorisation server, PKCE S256, Protected Resource
  Metadata (RFC 9728) and audience-bound tokens.
- Supabase Auth now has an OAuth 2.1 server (beta). Its access tokens are **ordinary Supabase JWTs** (`aud: authenticated`, plus
  `client_id`). They pass through our access-token hook, and they are **valid on PostgREST, Storage, Realtime and Auth directly**, not only
  on our MCP route.

## Decision
1. **Supabase Auth is the authorisation server.** One pre-registered public client for Claude (PKCE, no secret). Dynamic registration is
   off. Consent is our page `/oauth/consent`, at `aal2`.
2. **The tenant comes from a grant, not the session.** `public.connector_grant (auth_id, client_id, tenant_id, granted_at, expires_at =
   +30 days, revoked_at)` is written by `connector_grant` on the consent page. A new hook block, placed before the PIN branch and run only for
   events with a `client_id`, gives `tenant_id`, `app_role` and `connector: true` from the newest valid grant, only for an active e-mail
   membership with a role in `app.connector_roles()` (`owner`, `admin`) and only while the switch is on. It never falls through to the PIN,
   console or SP2 branches, whose text is unchanged.
3. **Read-only, enforced in Postgres.** A token is a connector token if it has the hook's `connector` claim **or** any `client_id`, so it
   fails closed. A PostgREST pre-request function (`connector_guard.pre_request`, in its own schema so `anon` and `platform_staff` can run
   it) does three things on every connector request: it re-checks the grant and the switch, it accepts only a path list (method and path,
   `/rpc/` included) generated from the tool registry, and it runs the transaction read-only. The one exception is
   `connector_call_begin`, which checks the switch, the grant, the role and the rate limits, and writes the call log. Every table no tool
   reads has a deny-by-default restrictive policy. The SECURITY DEFINER reads of personal data refuse connector tokens themselves. Storage
   refuses them by policy. `withApi` refuses connector tokens on every `/api` route. The MCP route
   accepts only tokens with our issuer, our client id and the `connector` claim.
4. **No new data logic.** Each MCP tool calls the same `src/server/*` service as its `/api` route, through a bearer-token client with the
   publishable key. Its output passes the route's schema, then a whitelist projection and a string sanitiser. Tool descriptions are static.
5. **The switch** is the append-only `public.tenant_connector_event`, read only through `app.connector_enabled(tenant)`, which SP5
   redefines as "feature `connector` enabled **and** the venue's own switch on".
6. **Transport:** stateless Streamable HTTP in one Vercel function (`mcp-handler` 2.4.0, `@modelcontextprotocol/server` 2.4.0, exact
   pins).

## Alternatives
- **Our own authorisation server in a route:** it needs the JWT signing secret, or a stored refresh token of the user, to reach Postgres as
  the user. That breaks rule 2 and adds a credential store. Rejected.
- **Use the secret key and filter in the route:** it bypasses RLS and breaks rule 2. Rejected.
- **Trust the MCP route to be the only reader:** the token is valid on the Data API, so a stolen token could write. Rejected in favour of
  Postgres guards.
- **A separate Postgres role for connector tokens** (as `platform_staff`): stronger isolation, but every read policy and grant would need a
  copy. Kept as the fallback if the pre-request hook is not allowed on hosted (plan L3).
- **Dynamic client registration on:** Claude's "automatic" option would work without pasting an id, but anyone could register clients
  shown on our consent page. Deferred (founder F1).
- **Tenant by `select_tenant` on the OAuth session:** the session does not exist at consent time. Rejected.

## Consequences
- Every PostgREST request pays one jsonb read in the pre-request function (measured in PR 2).
- The hook gains a block and a stripped claim; its md5 pin and branch guard move.
- We depend on a Supabase beta feature. The PR 0 spike (plan §2.3, C1–C9) must pass before any code. A failing C6 (Auth endpoints change
  sign-in data with an OAuth token) stops the plan.
- Revocation and the switch act on the next request, on `/api/mcp` and on the Data API directly (the pre-request grant check). An access
  token stays syntactically valid for up to 1 h, but it can no longer read anything.
- **Deviation from the MCP "no token passthrough" rule, accepted:** the route forwards the client's token to our own Supabase project. The
  rule targets forwarding to a *different* upstream API. Here the resource server and the data API are one system, the token was issued
  by our own authorisation server for our own client (`client_id` checked), and Postgres applies the same restrictions whichever door
  the token uses.
- Data sent to the venue's own Claude account falls under the venue's terms with Anthropic; the DPA and privacy notice must say so (plan
  F4).
- Revisit when: Supabase supports RFC 8707 `resource` or CIMD; chef/waiter access is wanted; write tools are proposed (a new ADR); SP5
  lands.

## Addendum 2026-11-29: L2 revised (aal1 OAuth tokens, finding C4)

**Finding (local OAuth run, gotrue v2.197.0; hosted confirmation in the PR 0 spike):** an OAuth access token is `aal1` even when the person
approved on the consent page at `aal2` (`amr` = `oauth_provider/authorization_code`). The hook event carries `client_id` inside `claims`, on
issue (`authentication_method` `oauth_provider/authorization_code`) and on refresh (`token_refresh`). For a user with a verified TOTP factor,
the same token is refused by Auth on password, e-mail and factor changes (`insufficient_aal`). Only `user_metadata` stays writable, and the app
never reads it (guard test). For a user **without** a factor, the token could change the password.

**Decision (lead V5, 2026-11-29), replacing L2 (a):**
- **A connector token has no tenant and no role, anywhere, at any aal.** The hook's connector branch gives no `tenant_id` or `app_role`
  claim. `app.tenant_id()`, `app.role()` and `app.app_user_id()` return null for any token that carries `client_id` or the `connector`
  claim, so every RLS policy and every definer procedure keyed on them denies. The reason: the token is a normal Supabase JWT, so whatever
  `app.role()` grants it is also reachable through PostgREST with the publishable key, outside the tool scope (guest data, for one).
- **The "second factor satisfied" rule lives only inside the connector RPCs** (`connector_call_begin`, the pre-request
  `connector_guard.pre_request` and the tool reads, all through `app.connector_grant_live()`). It holds when all of these are true:
  - a live, unexpired, unrevoked grant exists for `(auth.uid(), claims.client_id)`, and it was made at `aal2` (`connector_grant` refuses aal1);
  - the switch is on;
  - the role is in `app.connector_roles()`;
  - the membership is active;
  - **the login still has a verified factor** (`app.mfa_has_verified_factor`), so an account without a factor gets no data. This closes the
    C6 residual for the database only. Through Auth, a still-valid OAuth token of a login that has lost its factor (owner unenrol where
    enforcement is off, or a DigiAlto reset) can change the password. **Open with the lead:** should unenrol and reset also revoke the
    login's connector grants and its Supabase OAuth grant?
- `app.mfa_needs_aal2` is unchanged. `app.membership_ungated()` (the eight MFA procedures) gets the same connector condition.
- **Layers for the definers that key on `auth.uid()` alone** (`my_memberships`, `select_tenant`, the five `platform_mfa_*`/`select_console`
  functions): today the pre-request's path list is the only layer, since none is a connector path. pgTAP 451 pins the refusal of an unlisted RPC.
  An `is_connector` refusal inside each one is not built (lead's call).

**Consequence for PR 3, open with the lead:** the plan said the tools call the same `src/server/*` service as their `/api` route. Those
services reach Postgres through procedures keyed on `app.tenant_id()`/`app.role()`, which now return null for connector tokens. So each tool
needs a connector read procedure that takes its tenant from the grant. That is either a parameterised twin of each read, or the existing read
run under a context set inside the connector RPC. The second would make `app.role()` non-null inside that call, so it needs the lead's
ruling.

**Known items:**
- **Rollback:** `pgrst.db_pre_request` is a setting of the `authenticator` role, so it survives a migration rollback or a local `db reset` to an
  older tree. Undo it with `alter role authenticator reset pgrst.db_pre_request; notify pgrst, 'reload config';` (runbook).
- **Log growth:** refused calls of a live grant are logged (kept 13 months), so a token holder can grow `app.connector_call` until «Revoca».
  Accepted with the quota exhaustion of plan §5.2.
- **C8:** reusing an old refresh token after the reuse interval (12 s against 10 s) still answered 200 with new tokens locally. Refresh
  rotation is therefore not proof against a stolen refresh token. Revocation in Postgres (grant, switch, role, factor) is what ends access.
- **C7:** re-authorising with an existing Supabase grant skips our consent page, so renewal stays in Impostazioni (plan step 17).

**Addendum 2 (PR 0 hosted spike, lead V5 2026-11-29):**
- **Hosted consent calls are refused unless they come from an allowed origin.** `GET /oauth/authorizations/{id}` and the approve call from a
  `file://` page (Origin `null`) returned 400 `validation_failed` "unauthorized request origin". Only the Site URL and the allowed redirect
  URLs are accepted, so only our own consent page on `app.digialto.com` can approve a grant. The consent route must send that Origin.
- **Confirmed on hosted:** C1, C2 (discovery, S256, auth method `none`, no DCR), and the e-mail-link sign-in with a TOTP step-up to `aal2`.
- **Local-only so far:** C3, C4, C6, C7, C8. C3, C4, C6 and C8 are re-run on hosted in PR 3b's live smoke test, through the real consent page
  and the «Claude» client (plan §10).

**Addendum 3 (PR 3a, lead V5 2026-11-29: option B, its six conditions, decisions a and b):**
- **Tool reads under a per-call context** (`20261208101800_connector_reads.sql`). `public.connector_read(tool, args)` is the one entry for the 14
  read tools.
  - Its order: `connector_call_begin` (grant, switch, role, factor, limits, the log row), then `app.connector_grant_live()` (the grantor's
    current role, re-checked at every call), then one row in `app.connector_context` keyed on the transaction's id with a random token and a
    transaction-local setting carrying that token, then `transaction_read_only`.
  - Then it runs the tool's fixed read in `app.connector_dispatch`, with that tool's argument keys only, and clears the setting before return.
  - `app.tenant_id()`, `app.role()` and `app.app_user_id()` see the context only for a connector token, in the transaction that wrote the row,
    with the matching setting. A setting without the row, a row of another transaction, or another token gives null, and a browser token never
    sees it. No API role may read or write the table. Bookings leave only as counts. Invoices carry no file path, file name, error or user id.
  - pgTAP 454 pins each condition, one guest-field check per tool, and parity with the browser read for each wrapped tool.
- **`disponibilita` is the staff availability** (lead V5 point 1). Claude books as staff (`crea_prenotazione` runs the staff procedure), and
  staff may book any time of a service on today or a later business date, whatever the online limits say.
  - The result gives `basis: "staff"`, `bookable`, and per service its window (`from`, `until`), the bookings and covers taken, and, for
    information, the slots the public page offers online (`onlineSlots`).
  - `onlineSlots` is empty when online booking is off or the service is not offered online. `onlineClosed` tells Claude the public page is shut.
- **Decision a, a login's last factor removed** (`20261208101900_connector_refusals.sql`). A trigger on `auth.mfa_factors` (after delete, and
  after an update of `status`) revokes every unrevoked grant of a login left without a verified factor, in the same transaction.
  - Each revocation is by the grant's own member row, with the audit row `connector_grant.revoked` `{"by": "auth", "reason": "factor_removed"}`.
    `"auth"` is a new value of `by`, for "the Auth server removed the factor".
  - It covers a self unenrol and a DigiAlto reset alike.
  - The trigger never stops Auth: a failure becomes a warning, and `app.connector_grant_live()` refuses the token anyway.
  - The unenrol route then ends Supabase's grant for the connector client, best effort and reported by name, when no verified factor is left.
    A DigiAlto reset already deletes all of the login's Auth sessions.
  - Hosted: `postgres` holds TRIGGER on `auth.mfa_factors` (read-only check, 2026-11-29). Locally, a factor deleted through GoTrue's admin API
    revoked the grant in the same transaction.
- **Decision b.** `my_memberships`, `select_tenant`, `select_console` and the four `platform_mfa_*` functions refuse a connector token first,
  with the 42501 code each already used. Their text is otherwise unchanged (pgTAP 455).
- **Booking (`crea_prenotazione`)** stays for the next part of PR 3, with plan §13's prepare/commit and the HMAC key in Vault.

**Addendum 4 (PR 3b, the server, 2026-11-29):**
- **Transport:** `mcp-handler` 2.4.0 and `@modelcontextprotocol/server` 2.4.0, pinned exactly (the V-T1 fallback was not needed); `@modelcontextprotocol/client`
  2.4.0 as a devDependency for the SDK-client smoke test. `/api/mcp` is stateless, behind `withMcpAuth` with a required token; no telemetry spans and no
  event hook, so tool arguments (a guest's name and phone, for a booking) and the token are never logged.
- **verifyToken** checks the signature through auth-js `getClaims` (JWKS) and refuses any algorithm but ES256 (the project's ECC P-256 key), then `iss`,
  `aud`, `exp`, `client_id` = `CONNECTOR_OAUTH_CLIENT_ID` and `connector` = true. It never gates on `aal` (OAuth tokens are aal1, addendum 1). An unset
  client id refuses every token.
- **Booking (`20261208102000_connector_booking.sql`):** `app.create_staff_reservation_at` gains a six-argument form with the source (`staff` or `claude`);
  the five-argument form calls it with `staff`, so the staff route is unchanged. `reservation.source` is immutable after insert, so the source had to be a
  parameter. The ledger event stays `created_by_staff` (Claude books as staff, by the grant's member). Prepare runs the staff procedure itself as a dry
  run in the read-only transaction: its first write is refused with 25006 once every check has passed, so the preview cannot drift from what the commit
  creates. Prepare joins the writable paths (it writes its call-log row before it turns the transaction read-only, as `connector_read`).
- **Used confirmations** are purged by the commit itself (older than one day, at most 100 per call), as `connector_read` purges its context rows: no job
  and no `purge_auth_data` change. A refused slot rolls the nonce back with the booking, so the token stays unused.
- **No notes:** the staff procedure refuses a note (20261124100550), so `crea_prenotazione` takes exactly its six fields (plan §13.1's `notes?` is not built).
- **Consent (plan step 15, built here at the lead's step 7):** `/oauth/consent` and `GET /api/connector/consent`, `POST /api/connector/grants`,
  `POST /api/connector/consent/deny`, all `{ authenticated: true }`; the consent API is called server-side with an explicit `Origin` of `APP_ORIGIN`
  (addendum 2). The client name and id come from Supabase's details, never from the body, and only the configured «Claude» client can be allowed.
  `public.connector_eligible_tenants()` (aal2, the caller's own memberships, refused to connector tokens) lists the venues with the reason when one is
  not eligible.
- **Not here (PR 4, step 17):** an expired grant answers a tool error with the renewal text, not yet the 401 with `WWW-Authenticate`.

**Addendum 4 (invoice tools, lead V9 2026-12-24):**
- The connector may also correct, approve and mark as paid a supplier invoice (`docs/plans/2026-12-24-mcp-invoice-writes.md`), through the same
  two steps and the same existing procedures as the catalogue writes. It gains the read `fattura_dettaglio`.
- **An approval cannot be undone**, so a token is tied to more than its body: the pending row keeps a digest of the data the write starts from
  and one of the preview. The commit refuses when the data changed, and rolls back when the result is not what was shown (`invoice_changed`).
- Three audit actions name the grantor and the grant: `invoice.corrected_by_connector`, `invoice.approved_by_connector`,
  `payable.paid_by_connector`.
- `feature_disabled` inside a connector write now answers `forbidden` (it was `invalid_request`).
- **A new power needs a new consent** (lead ruling, 2026-12-25). A grant keeps the version of the text the person accepted. The invoice tools need
  version 2 and answer `reconsent_required` on an older grant; the other tools are unaffected. The next tool with a new power raises the version.

## Addendum: closed days and closed services (2026-12-29)

`crea_prenotazione` is refused on a closed day (`closed`) and on a service closed for that date (`service_closed`); `disponibilita` says both. The check is in the connector's
prepare and commit, not in the staff procedure: staff in the app may still book by hand. See the addendum of ADR-032.
