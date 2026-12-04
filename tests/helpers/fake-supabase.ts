import { vi } from "vitest";
import { ME_FEATURES, ME_SETTINGS } from "./me-data";

export interface FakeClaims {
  sub?: string;
  /** The Postgres role claim: authenticated, or platform_staff in console mode (SP3). */
  role?: string;
  tenant_id?: string;
  app_role?: string;
  /** Set by the access token hook for PIN sessions (ADR-010). */
  login?: string;
  session_state?: string;
  session_id?: string;
  email?: string;
  /**
   * Authentication methods with epoch-second timestamps (M25a). When the key is absent the fake adds one
   * fresh password entry, so existing tests stay signed in; pass `amr: undefined` or `[]` to test a missing list.
   */
  amr?: { method: string; timestamp: number }[];
  /** MCP connector (plan §5.1): a token issued to an OAuth client carries client_id; the hook's connector branch adds connector: true. */
  client_id?: string;
  connector?: unknown;
  /** Assurance level (P2-1). When the key is absent the fake adds `aal2`; `aal: undefined` leaves it out of the claims (a missing claim is aal1). */
  aal?: string;
}

/** What a PostgREST call resolves to. */
export interface FakeResult {
  data: unknown;
  error: { code?: string; message: string; details?: string | null } | null;
  count?: number | null;
}

interface FakeOptions {
  claims?: FakeClaims | null;
  /** Shortcut for the app_user row /api/me reads. */
  meRow?: unknown;
  /** Results per table, returned in order; the last one repeats. */
  results?: Record<string, FakeResult[]>;
  /** Results per RPC function, returned in order; the last one repeats. */
  rpc?: Record<string, FakeResult[]>;
  /** Scripted Storage results, returned in order; the last one repeats. */
  storage?: {
    upload?: StorageResult[];
    createSignedUrl?: StorageResult[];
    download?: StorageResult[];
  };
}

/** What a Storage call resolves to. */
export interface StorageResult {
  data: unknown;
  error: { message: string; statusCode?: string } | null;
}

const CHAINABLE = [
  "select",
  "insert",
  "update",
  "upsert",
  "eq",
  "neq",
  "gt",
  "gte",
  "lt",
  "lte",
  "in",
  "is",
  "ilike",
  "or",
  "order",
  "limit",
  "range",
] as const;

const EMPTY: FakeResult = { data: null, error: null };

function takeNext<T extends { data: unknown }>(
  queue: T[] | undefined,
  empty: T | FakeResult = EMPTY,
) {
  if (!queue || queue.length === 0) return empty as T;
  return (queue.length > 1 ? queue.shift() : queue[0]) ?? (empty as T);
}

const DEFAULT_UPLOAD: StorageResult = { data: { path: "fake/path" }, error: null };
const DEFAULT_SIGNED_URL: StorageResult = {
  data: { signedUrl: "https://storage.example.test/object/sign/fake?token=fake" },
  error: null,
};

const DEFAULT_DOWNLOAD: StorageResult = { data: new Blob([]), error: null };

/**
 * A stand-in for the parts of the Supabase client the API layer calls. Query builders are
 * chainable and awaitable like supabase-js; every chain method is a shared spy on `query`, so
 * tests can assert e.g. `client.query.eq` was called with ("auth_id", id).
 */
export function fakeSupabase(options: FakeOptions = {}) {
  const tables = new Map(Object.entries(options.results ?? {}).map(([t, r]) => [t, [...r]]));
  if (!tables.has("app_user")) {
    tables.set("app_user", [{ data: options.meRow ?? null, error: null }]);
  }
  const rpcs = new Map(Object.entries(options.rpc ?? {}).map(([f, r]) => [f, [...r]]));
  // The fake database holds a tenant with today's settings (SP1 step 11): a route that asks withApi for tenantSettings() reads them
  // unless the test supplies its own `tenant_settings` result (a tenant in another zone, an error).
  if (!rpcs.has("tenant_settings"))
    rpcs.set("tenant_settings", [{ data: ME_SETTINGS, error: null }]);
  // SP2: a token without a tenant asks for the login's memberships; by default the login has none (today's 403 no_tenant).
  if (!rpcs.has("my_memberships")) rpcs.set("my_memberships", [{ data: [], error: null }]);
  // SP5: the fake tenant has every feature (legacy-full); a test that switches one off supplies its own result.
  if (!rpcs.has("my_features")) rpcs.set("my_features", [{ data: ME_FEATURES, error: null }]);
  if (!rpcs.has("feature_check")) rpcs.set("feature_check", [{ data: "allowed", error: null }]);
  let currentTable = "";
  const uploads = [...(options.storage?.upload ?? [])];
  const signedUrls = [...(options.storage?.createSignedUrl ?? [])];
  const downloads = [...(options.storage?.download ?? [])];

  const resolveNext = () => Promise.resolve(takeNext(tables.get(currentTable)));
  const query = {
    single: vi.fn(resolveNext),
    maybeSingle: vi.fn(resolveNext),
    then: (
      onFulfilled: (value: FakeResult) => unknown,
      onRejected?: (reason: unknown) => unknown,
    ) => resolveNext().then(onFulfilled, onRejected),
  } as unknown as Record<(typeof CHAINABLE)[number], ReturnType<typeof vi.fn>> & {
    single: ReturnType<typeof vi.fn>;
    maybeSingle: ReturnType<typeof vi.fn>;
    then: PromiseLike<FakeResult>["then"];
  };
  for (const method of CHAINABLE) query[method] = vi.fn(() => query);

  const upload = vi.fn(async (..._args: unknown[]) => takeNext(uploads, DEFAULT_UPLOAD));
  const createSignedUrl = vi.fn(async (..._args: unknown[]) =>
    takeNext(signedUrls, DEFAULT_SIGNED_URL),
  );
  const download = vi.fn(async (..._args: unknown[]) => takeNext(downloads, DEFAULT_DOWNLOAD));
  const bucketApi = { upload, createSignedUrl, download };

  return {
    auth: {
      getClaims: vi.fn(async () => {
        if (!options.claims) return { data: null, error: null };
        // Like amr, aal defaults so existing tests stay signed in at the strongest level: P2-1's gate asks Postgres only for an owner or admin whose token is not
        // aal2, so a test that does not mention aal sees no mfa_gate call. Pass `aal: "aal1"` (or `aal: undefined`) to test the gate.
        const withAmr =
          "amr" in options.claims
            ? options.claims
            : {
                ...options.claims,
                amr: [{ method: "password", timestamp: Math.floor(Date.now() / 1000) }],
              };
        const claims = "aal" in withAmr ? withAmr : { ...withAmr, aal: "aal2" };
        return { data: { claims }, error: null };
      }),
      signInWithPassword: vi.fn().mockResolvedValue({ data: {}, error: null }),
      signInWithOtp: vi.fn().mockResolvedValue({ data: {}, error: null }),
      exchangeCodeForSession: vi.fn().mockResolvedValue({ data: {}, error: null }),
      verifyOtp: vi.fn().mockResolvedValue({ data: {}, error: null }),
      updateUser: vi.fn().mockResolvedValue({ data: {}, error: null }),
      signOut: vi.fn().mockResolvedValue({ error: null }),
      // SP2 S7: POST /api/me/tenant refreshes the session after select_tenant. Tests script getClaims for the claim after it.
      refreshSession: vi.fn(async (): Promise<unknown> => ({ data: { session: {} }, error: null })),
      // MCP connector PR 1: the Supabase OAuth server client; revoking one's own connection also revokes its Supabase grant (best effort).
      oauth: {
        revokeGrant: vi.fn(async (..._args: unknown[]): Promise<unknown> => ({
          data: {},
          error: null,
        })),
      },
      // P2-1: the Supabase Auth MFA client (enroll, challengeAndVerify, unenroll, listFactors, getAuthenticatorAssuranceLevel). Tests script what they use.
      mfa: {
        enroll: vi.fn(async (..._args: unknown[]): Promise<unknown> => ({
          data: null,
          error: null,
        })),
        challengeAndVerify: vi.fn(async (..._args: unknown[]): Promise<unknown> => ({
          data: null,
          error: null,
        })),
        unenroll: vi.fn(async (..._args: unknown[]): Promise<unknown> => ({
          data: null,
          error: null,
        })),
        listFactors: vi.fn(async (..._args: unknown[]): Promise<unknown> => ({
          data: { all: [], totp: [] },
          error: null,
        })),
        getAuthenticatorAssuranceLevel: vi.fn(async (..._args: unknown[]): Promise<unknown> => ({
          data: { currentLevel: "aal2", nextLevel: "aal2", currentAuthenticationMethods: [] },
          error: null,
        })),
      },
    },
    from: vi.fn((table: string) => {
      currentTable = table;
      return query;
    }),
    storage: { from: vi.fn((_bucket: string) => bucketApi), upload, createSignedUrl, download },
    rpc: vi.fn((fn: string, _args?: unknown) => Promise.resolve(takeNext(rpcs.get(fn)))),
    query,
  };
}

export type FakeSupabase = ReturnType<typeof fakeSupabase>;

export const OWNER_CLAIMS: FakeClaims = {
  sub: "a0000000-0000-4000-8000-00000000000a",
  tenant_id: "11111111-1111-4111-8111-111111111111",
  app_role: "owner",
};

export const claimsFor = (role: string): FakeClaims => ({ ...OWNER_CLAIMS, app_role: role });

export function jsonRequest(url: string, body: unknown, init: RequestInit = {}): Request {
  return new Request(url, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
    ...init,
  });
}

/** The route context Next.js 16 passes to dynamic route handlers. */
export const routeContext = (params: Record<string, string>) => ({
  params: Promise.resolve(params),
});

/** How many times `tenant_settings` was called on this client. */
export function tenantSettingsCalls(client: { rpc: { mock: { calls: unknown[][] } } }): number {
  return client.rpc.mock.calls.filter((call) => call[0] === "tenant_settings").length;
}

/**
 * Fails when `tenant_settings` was called more than once per request (SP1 step 11: withApi reads it once per request, however many sites
 * ask for the zone). `requests` is how many requests the test made on this client.
 */
function assertSettingsReadOncePerRequest(
  client: { rpc: { mock: { calls: unknown[][] } } },
  requests: number,
): void {
  const calls = tenantSettingsCalls(client);
  if (calls > requests) {
    throw new Error(
      `tenant_settings was called ${calls} times for ${requests} request(s): a duplicate read in a route`,
    );
  }
}

/** The calls withApi makes for the request itself, not for the route's data: the zone (SP1 step 11) and the module check (SP5 PR 2, `feature_check`). */
const WRAPPER_RPCS = new Set(["tenant_settings", "feature_check"]);

/**
 * The RPC calls that read or write data: every call of `client.rpc` except `tenant_settings`, which withApi's `tenantSettings()` makes
 * for the zone (SP1 step 11), and `feature_check`, which `withApi({ feature })` makes (SP5 PR 2). Tests that count a route's database calls count these, so the counts stay exact. It also fails a
 * duplicate `tenant_settings` read (`requests`: how many requests the test made, default 1).
 */
export function dataRpcCalls(
  client: { rpc: { mock: { calls: unknown[][] } } },
  requests = 1,
): unknown[][] {
  assertSettingsReadOncePerRequest(client, requests);
  return client.rpc.mock.calls.filter((call) => !WRAPPER_RPCS.has(call[0] as string));
}

/** The `invocationCallOrder` of each call in `dataRpcCalls`, to compare with the order of other spies. */
export function dataRpcOrders(
  client: { rpc: { mock: { calls: unknown[][]; invocationCallOrder: number[] } } },
  requests = 1,
): number[] {
  assertSettingsReadOncePerRequest(client, requests);
  return client.rpc.mock.invocationCallOrder.filter(
    (_order, index) => !WRAPPER_RPCS.has(client.rpc.mock.calls[index]![0] as string),
  );
}
