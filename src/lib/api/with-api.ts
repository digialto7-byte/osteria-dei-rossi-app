import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { ApiError, errorResponse } from "@/lib/api/errors";
import { isSessionExpired } from "@/lib/auth/session-age";
import { enforceMfaGate } from "@/server/auth/mfa-gate";
import { t } from "@/lib/i18n";
import { reportError } from "@/lib/observability/report";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import type { VenueSettings } from "@/lib/venue/settings";
import { readTenantSettings } from "@/server/venue-settings/read";
import { membershipsError } from "@/server/tenancy/memberships-error";
import type { FeatureKey } from "@/lib/entitlements/features";

export const APP_ROLES = ["owner", "chef", "waiter", "admin"] as const;
export type AppRole = (typeof APP_ROLES)[number];

/** A signed-in user who belongs to a tenant (claims set by app.custom_access_token_hook). */
export interface TenantSession {
  authId: string;
  tenantId: string;
  role: AppRole;
}

/**
 * A signed-in login on an `{ authenticated: true }` route. `tenantId` is the token's tenant claim, null when the session has not chosen one (SP2);
 * `pinLogin` is true for a staff PIN session (ADR-010), which is bound to one tenant and never switches. `consoleMode` is true for a console-mode
 * token (role platform_staff, SP3), which only a route with `consoleSession: "allow"` ever sees.
 */
export interface LoginSession {
  authId: string;
  tenantId: string | null;
  pinLogin: boolean;
  consoleMode: boolean;
}

/** A console-mode session on a `{ platform: true }` route (SP3): the token's role is platform_staff and it is aal2. Postgres checks the rest. */
export interface PlatformSession {
  authId: string;
}

/** Who may call a route: anyone, any signed-in user, members of a tenant with these roles, or a console-mode session (SP3). */
type Access =
  { public: true } | { authenticated: true } | { roles: readonly AppRole[] } | { platform: true };
type SessionFor<A extends Access> = A extends { roles: readonly AppRole[] }
  ? TenantSession
  : A extends { authenticated: true }
    ? LoginSession
    : A extends { platform: true }
      ? PlatformSession
      : null;

type Options<
  A extends Access,
  S extends z.ZodType | undefined,
  P extends z.ZodType | undefined,
> = A & {
  body?: S;
  params?: P;
  /** Rejects larger bodies with 413 from Content-Length, before reading them. */
  maxBodyBytes?: number;
  /**
   * A multipart/form-data upload route (mutually exclusive with `body`). State-changing requests
   * must be multipart, same-origin, and declare a Content-Length within `maxBodyBytes`; all of
   * that is checked before the session lookup. The handler reads `request.formData()`.
   */
  multipart?: { maxBodyBytes: number };
  /**
   * P2-1: owner and admin routes ask Postgres for the second-factor gate (public.mfa_gate) when the token is not aal2. The routes that must work BEFORE the code
   * is entered (status, enrol, verify, challenge) say `mfa: "exempt"`; the database still gates every query they make. Staff and PIN sessions are never asked.
   */
  mfa?: "exempt";
  /**
   * SP3 (plan §3.4.1): a console-mode token (role platform_staff) is refused with 403 console_session on every venue and login route, before any RPC.
   * Only an `authenticated` route that must work from console mode says `"allow"`: logout and the switch into console mode.
   */
  consoleSession?: A extends { authenticated: true } ? "allow" : never;
  /**
   * SP5 (ADR-039, plan §3 point 2): the module this route belongs to. After the session and role check, and before the body is read, Postgres is
   * asked (public.feature_check, the tenant from the token): a switched-off feature in enforce mode is a 403 feature_disabled; in observe mode the
   * would-be refusal is logged and the route runs. Postgres still checks the write procedures itself; this only refuses early and uniformly.
   */
  feature?: A extends { roles: readonly AppRole[] } ? FeatureKey : never;
};

export interface ApiContext<
  A extends Access,
  S extends z.ZodType | undefined,
  P extends z.ZodType | undefined = undefined,
> {
  request: Request;
  body: S extends z.ZodType ? z.infer<S> : undefined;
  params: P extends z.ZodType ? z.infer<P> : undefined;
  session: SessionFor<A>;
  supabase: SupabaseClient;
  /**
   * The tenant's venue settings (zone, locale, currency, receipt and payment codes), read once per request on first use and never
   * when unused. Server code passes `(await tenantSettings()).timeZone` to the formatters explicitly (SP1 plan §3.5).
   */
  tenantSettings: () => Promise<VenueSettings>;
  /** `performance.now()` when the request entered the wrapper and when its session check finished (Server-Timing, M18). */
  timing: { startedAt: number; authDoneAt: number };
}

/** What Next.js 16 passes to a dynamic route handler. */
export interface RouteContext {
  params: Promise<Record<string, string | string[] | undefined>>;
}

const STATE_CHANGING = new Set(["POST", "PUT", "PATCH", "DELETE"]);
const NO_STORE = "no-store";

const claimsSchema = z.object({
  sub: z.string().min(1),
  // The Postgres role PostgREST switches to: authenticated, or platform_staff for a console-mode session (SP3, set by the hook).
  role: z.string().optional(),
  tenant_id: z.uuid().optional(),
  app_role: z.string().optional(),
  // Set by the access token hook for staff PIN sessions (ADR-010).
  login: z.string().optional(),
  session_state: z.string().optional(),
  // Assurance level of the session: aal1 after a password or e-mail code, aal2 after a TOTP code (P2-1). A missing claim counts as aal1.
  aal: z.string().optional(),
  // Authentication methods with epoch-second timestamps; the 30-day session cap counts from the first (M25a).
  amr: z.array(z.object({ method: z.string(), timestamp: z.number() })).optional(),
  // MCP connector (plan §5.1): a token issued to an OAuth client carries client_id; the hook's connector branch adds `connector`. Read as unknown so
  // that any value, even a malformed one, is seen (and refused) rather than dropped by the parse.
  client_id: z.unknown().optional(),
  connector: z.unknown().optional(),
});

function isJson(request: Request): boolean {
  const contentType = request.headers.get("content-type") ?? "";
  return contentType.split(";")[0]?.trim().toLowerCase() === "application/json";
}

function isMultipart(request: Request): boolean {
  const contentType = request.headers.get("content-type") ?? "";
  return contentType.split(";")[0]?.trim().toLowerCase() === "multipart/form-data";
}

/** CSRF guard for the multipart route: Origin must be present and equal to the request's own. */
function checkMultipart(request: Request, maxBodyBytes: number): void {
  if (!isMultipart(request)) {
    throw new ApiError(415, "unsupported_media_type", "Usa Content-Type: multipart/form-data.");
  }
  if (request.headers.get("origin") !== new URL(request.url).origin) {
    throw new ApiError(403, "invalid_origin", "Richiesta non consentita da questa origine.");
  }
  const length = request.headers.get("content-length");
  if (length === null || !/^\d+$/.test(length.trim())) {
    throw new ApiError(411, "length_required", "Manca la dimensione della richiesta.");
  }
  if (Number(length) > maxBodyBytes) {
    throw new ApiError(413, "payload_too_large", "Il file è troppo grande.");
  }
}

function strict(schema: z.ZodType): z.ZodType {
  return schema instanceof z.ZodObject ? schema.strict() : schema;
}

async function readBody(request: Request, schema: z.ZodType): Promise<unknown> {
  let raw: unknown;
  try {
    raw = await request.json();
  } catch {
    throw new ApiError(400, "invalid_json", "Il corpo della richiesta non è JSON valido.");
  }
  const parsed = strict(schema).safeParse(raw);
  if (!parsed.success) {
    const fields = parsed.error.issues.flatMap((issue) =>
      issue.code === "unrecognized_keys" ? issue.keys : [issue.path.join(".") || "(body)"],
    );
    throw new ApiError(
      400,
      "invalid_request",
      `Campi non validi: ${[...new Set(fields)].join(", ")}`,
    );
  }
  return parsed.data;
}

// A malformed id gets the same 404 as a missing row, so it reveals nothing about existence.
async function readParams(context: RouteContext | undefined, schema: z.ZodType): Promise<unknown> {
  const parsed = schema.safeParse(context ? await context.params : undefined);
  if (!parsed.success) throw new ApiError(404, "not_found", "Risorsa non trovata.");
  return parsed.data;
}

/**
 * Staff PIN sessions end at the business-day cut-off, on logout, device revocation or lock, PIN reset and
 * deactivation (ADR-010 decision 6). The token alone cannot say so before it expires, so a PIN session asks
 * Postgres on every request; email sessions never do. A token the hook marked `ended` has no tenant at all.
 */
async function enforceStaffSession(
  claims: { login?: string; session_state?: string },
  supabase: SupabaseClient,
): Promise<void> {
  const ended = claims.session_state === "ended";
  if (!ended && claims.login !== "pin") return;
  if (!ended) {
    const { data, error } = await supabase.rpc("staff_session_active");
    if (error) throw new Error(`staff_session_active failed: ${error.code ?? "no code"}`);
    if (typeof data !== "boolean") throw new Error("staff_session_active returned no boolean");
    if (data) return;
  }
  try {
    await supabase.auth.signOut({ scope: "local" });
  } catch {
    // The 401 below still ends the session for the caller; the cookie dies with the next sign-in.
  }
  throw new ApiError(401, "session_ended", t("staffAuthError.session_ended"));
}

/** Sessions last 30 days from their sign-in on every Supabase plan (ADR-029 decision 4). */
async function enforceSessionAge(
  claims: { amr?: { method: string; timestamp: number }[] },
  supabase: SupabaseClient,
): Promise<void> {
  if (!isSessionExpired(claims, Date.now())) return;
  try {
    await supabase.auth.signOut({ scope: "local" });
  } catch {
    // The 401 below still tells the client; the cookie dies with the next sign-in.
  }
  throw new ApiError(401, "session_expired", t("authError.session_expired"));
}

/**
 * A token without a tenant claim (SP2, docs/plans/2026-11-26-sp02-memberships.md §3.4). A login with memberships has not chosen a venue in this
 * session yet: 409 tenant_selection_required, and the client goes to the chooser (Q-S4, Rule B: never a silent landing in some venue). A login
 * with none keeps today's 403 no_tenant. The platform admin at aal1 gets 403 mfa_required (SP3 step 15). Any other lookup error is a 500 with
 * its code only, never a guess.
 */
async function refuseWithoutTenant(supabase: SupabaseClient): Promise<never> {
  const { data, error } = await supabase.rpc("my_memberships");
  if (error) throw membershipsError(error);
  if (!Array.isArray(data)) throw new Error("my_memberships returned no list");
  if (data.length > 0) {
    throw new ApiError(409, "tenant_selection_required", "Scegli il locale in cui lavorare.");
  }
  throw new ApiError(403, "no_tenant", "Questo account non è abilitato per nessun locale.");
}

const CONSOLE_ROLE = "platform_staff";

/**
 * SP3 (plan §3.4.1): the console's own checks, made from the token alone so they come before any RPC. A console route needs a console-mode token
 * (else 409 console_selection_required: the client switches and reloads) at aal2 (else 403 mfa_required). Postgres decides everything else
 * (app.require_console is the first statement of every console function).
 */
function platformSessionOf(claims: { sub: string; role?: string; aal?: string }): PlatformSession {
  if (claims.role !== CONSOLE_ROLE) {
    throw new ApiError(409, "console_selection_required", "Entra nella console per continuare.");
  }
  if (claims.aal !== "aal2") {
    throw new ApiError(403, "mfa_required", t("authError.mfa_required"));
  }
  return { authId: claims.sub };
}

/**
 * MCP connector PR 2, step 9 (plan §2.2, §5.1): a token Supabase issued for an OAuth client (Claude) is refused on every withApi route, before any
 * RPC. It is a connector token if it carries the hook's `connector` claim or any `client_id`, whatever their values (fail closed: a token whose hook
 * branch was skipped is still refused). Only /api/mcp, which does not use withApi, takes one.
 */
function refuseConnectorToken(claims: Record<string, unknown>): void {
  if (Object.hasOwn(claims, "client_id") || Object.hasOwn(claims, "connector")) {
    throw new ApiError(403, "connector_token", t("authError.connector_token"));
  }
}

/** SP3: a console-mode token anywhere outside the console is 403 console_session, unless the route allows it (logout, the switch). */
function refuseConsoleToken(claims: { role?: string }, consoleAllowed: boolean): void {
  if (claims.role === CONSOLE_ROLE && !consoleAllowed) {
    throw new ApiError(
      403,
      "console_session",
      "Questa sessione è della console: esci dalla console per usare il locale.",
    );
  }
}

async function resolveSession(
  access: Access,
  supabase: SupabaseClient,
  mfaExempt: boolean,
  consoleAllowed: boolean,
) {
  if ("public" in access) return null;

  const { data, error } = await supabase.auth.getClaims();
  const claims = claimsSchema.safeParse(data?.claims);
  if (error || !claims.success) {
    throw new ApiError(401, "unauthenticated", "Accesso richiesto.");
  }
  refuseConnectorToken(data!.claims as Record<string, unknown>);
  await enforceSessionAge(claims.data, supabase);
  await enforceStaffSession(claims.data, supabase);
  if ("platform" in access) return platformSessionOf(claims.data);
  refuseConsoleToken(claims.data, consoleAllowed);
  if ("authenticated" in access) {
    return {
      authId: claims.data.sub,
      tenantId: claims.data.tenant_id ?? null,
      pinLogin: claims.data.login === "pin",
      consoleMode: claims.data.role === CONSOLE_ROLE,
    } satisfies LoginSession;
  }

  const { tenant_id: tenantId, app_role: role } = claims.data;
  if (!tenantId) return refuseWithoutTenant(supabase);
  if (
    !(APP_ROLES as readonly string[]).includes(role ?? "") ||
    !access.roles.includes(role as AppRole)
  ) {
    throw new ApiError(403, "forbidden", "Operazione non consentita per il tuo ruolo.");
  }
  if (!mfaExempt) await enforceMfaGate(claims.data, supabase);
  return { authId: claims.data.sub, tenantId, role: role as AppRole } satisfies TenantSession;
}

/** The observation's entry point: the route's first segment after /api and the method, e.g. `api/costs:get` (no ids, so the log stays small). */
function featureEntry(request: Request): string {
  const [, api, segment] = new URL(request.url).pathname.toLowerCase().split("/");
  return `${api ?? "api"}/${segment ?? ""}:${request.method.toLowerCase()}`.slice(0, 120);
}

async function checkFeature(supabase: SupabaseClient, feature: FeatureKey, request: Request) {
  const { data, error } = await supabase.rpc("feature_check", {
    p_key: feature,
    p_entry: featureEntry(request),
  });
  if (error?.code === "P0001" && error.message === "feature_disabled") {
    throw new ApiError(403, "feature_disabled", "Questa funzione non è attiva per il tuo locale.");
  }
  if (error) throw new Error(`feature_check failed: ${error.code ?? "no code"}`);
  if (data !== "allowed" && data !== "observed") throw new Error("feature_check failed: answer");
}

/**
 * Wraps a route handler with the checks every endpoint needs (plan §3.2), in this order:
 * JSON-only writes (CSRF; multipart routes: Origin and Content-Length) → session and role from the token claims → strict body parse.
 * RLS still decides which rows the user reaches; this only rejects early and uniformly.
 */
export function withApi<
  A extends Access,
  S extends z.ZodType | undefined = undefined,
  P extends z.ZodType | undefined = undefined,
>(
  options: Options<A, S, P>,
  handler: (context: ApiContext<A, S, P>) => Promise<Response>,
): (request: Request, context?: RouteContext) => Promise<Response> {
  if (options.multipart && options.body) {
    throw new Error("withApi: multipart and body are mutually exclusive");
  }
  return async (request, routeContext) => {
    let response: Response;
    const startedAt = performance.now();
    try {
      if (STATE_CHANGING.has(request.method)) {
        if (options.multipart) {
          checkMultipart(request, options.multipart.maxBodyBytes);
        } else if (!isJson(request)) {
          throw new ApiError(415, "unsupported_media_type", "Usa Content-Type: application/json.");
        }
      }
      const declaredLength = Number(request.headers.get("content-length") ?? 0);
      if (options.maxBodyBytes !== undefined && declaredLength > options.maxBodyBytes) {
        throw new ApiError(413, "payload_too_large", "Il file è troppo grande.");
      }
      const supabase = await createSupabaseServerClient();
      const session = await resolveSession(
        options,
        supabase,
        options.mfa === "exempt",
        options.consoleSession === "allow",
      );
      if (options.feature) await checkFeature(supabase, options.feature, request);
      const authDoneAt = performance.now();
      const params = options.params ? await readParams(routeContext, options.params) : undefined;
      const body = options.body ? await readBody(request, options.body) : undefined;
      let settings: Promise<VenueSettings> | null = null;
      response = await handler({
        request,
        supabase,
        tenantSettings: () => (settings ??= readTenantSettings(supabase)),
        session: session as SessionFor<A>,
        body: body as ApiContext<A, S, P>["body"],
        params: params as ApiContext<A, S, P>["params"],
        timing: { startedAt, authDoneAt },
      });
    } catch (error) {
      if (error instanceof ApiError) {
        response = errorResponse(error.status, error.code, error.message, error.details);
      } else {
        reportError(error);
        response = errorResponse(500, "internal", "Errore interno. Riprova tra poco.");
      }
    }
    if (!response.headers.has("cache-control")) response.headers.set("cache-control", NO_STORE);
    return response;
  };
}
