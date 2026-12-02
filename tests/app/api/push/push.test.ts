import { createECDH } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  fakeSupabase,
  jsonRequest,
  type FakeResult,
  type FakeSupabase,
} from "../../../helpers/fake-supabase";

// Web push PR B (ADR-051): the settings card's routes. Lean: one happy path per route, the roles, the test limit. Fake data and keys only.
let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));

const subscription = await import("@/app/api/push/subscription/route");
const testRoute = await import("@/app/api/push/test/route");
const { resetTestLimits } = await import("@/server/web-push/subscriptions");

const BASE = "http://localhost:3000/api/push";
const ok = (data: unknown): FakeResult => ({ data, error: null });
const ENDPOINT = "https://fcm.googleapis.com/fcm/send/fake-endpoint-1";
const UA_KEY =
  "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4";
const BODY = { endpoint: ENDPOINT, keys: { p256dh: UA_KEY, auth: "BTBZMqHH6r4Tts7J_aSIgg" } };

function vapidPair() {
  const ecdh = createECDH("prime256v1");
  ecdh.generateKeys();
  const d = ecdh.getPrivateKey();
  return {
    privateKey: Buffer.concat([Buffer.alloc(32 - d.length), d]).toString("base64url"),
    publicKey: ecdh.getPublicKey().toString("base64url"),
  };
}

function as(
  role: string,
  extra: { rpc?: Record<string, FakeResult[]>; results?: Record<string, FakeResult[]> } = {},
) {
  client = fakeSupabase({
    claims: claimsFor(role),
    rpc: {
      push_subscribe: [ok({ id: "b1000000-0000-4000-8000-000000000001", created: true })],
      push_unsubscribe: [ok({ removed: true })],
      ...extra.rpc,
    },
    results: {
      push_subscription: [
        ok([{ endpoint: ENDPOINT, p256dh: UA_KEY, auth: "BTBZMqHH6r4Tts7J_aSIgg" }]),
      ],
      ...extra.results,
    },
  });
}

const fetchMock = vi.fn(async () => new Response(null, { status: 201 }));
beforeEach(() => {
  resetTestLimits();
  fetchMock.mockClear();
  vi.stubGlobal("fetch", fetchMock);
  const pair = vapidPair();
  vi.stubEnv("VAPID_PRIVATE_KEY", pair.privateKey);
  vi.stubEnv("NEXT_PUBLIC_VAPID_PUBLIC_KEY", pair.publicKey);
  vi.stubEnv("VAPID_SUBJECT", "https://app.example.com");
  as("owner");
});
afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe("POST /api/push/subscription", () => {
  it("saves the browser through push_subscribe, with the request's user agent", async () => {
    const response = await subscription.POST(
      jsonRequest(`${BASE}/subscription`, BODY, {
        headers: { "content-type": "application/json", "user-agent": "Safari (demo)" },
      }),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      id: "b1000000-0000-4000-8000-000000000001",
      created: true,
    });
    expect(client.rpc).toHaveBeenCalledWith("push_subscribe", {
      p_body: { ...BODY, userAgent: "Safari (demo)" },
    });
  });

  it.each(["chef", "waiter"])("refuses the %s before any call", async (role) => {
    as(role);
    expect((await subscription.POST(jsonRequest(`${BASE}/subscription`, BODY))).status).toBe(403);
    expect(client.rpc).not.toHaveBeenCalled();
  });

  it("refuses an extra key and maps the database's codes", async () => {
    expect(
      (await subscription.POST(jsonRequest(`${BASE}/subscription`, { ...BODY, extra: 1 }))).status,
    ).toBe(400);
    as("owner", {
      rpc: {
        push_subscribe: [
          { data: null, error: { code: "P0001", message: "too_many_subscriptions" } },
        ],
      },
    });
    expect((await subscription.POST(jsonRequest(`${BASE}/subscription`, BODY))).status).toBe(409);
  });
});

describe("DELETE /api/push/subscription", () => {
  it("removes the caller's own browser, for any role", async () => {
    as("waiter");
    const response = await subscription.DELETE(
      jsonRequest(`${BASE}/subscription`, { endpoint: ENDPOINT }, { method: "DELETE" }),
    );
    expect(await response.json()).toEqual({ removed: true });
    expect(client.rpc).toHaveBeenCalledWith("push_unsubscribe", { p_endpoint: ENDPOINT });
  });
});

describe("POST /api/push/test", () => {
  it("pushes the test payload to the caller's own browsers and removes one the service no longer knows", async () => {
    fetchMock.mockResolvedValueOnce(new Response(null, { status: 410 }));
    const response = await testRoute.POST(jsonRequest(`${BASE}/test`, {}));
    expect(await response.json()).toEqual({ sent: 0, gone: 1, failed: 0 });
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(client.rpc).toHaveBeenCalledWith("push_unsubscribe", { p_endpoint: ENDPOINT });
  });

  it("allows three tests in ten minutes, then 429", async () => {
    for (let i = 0; i < 3; i += 1)
      expect((await testRoute.POST(jsonRequest(`${BASE}/test`, {}))).status).toBe(200);
    expect((await testRoute.POST(jsonRequest(`${BASE}/test`, {}))).status).toBe(429);
  });

  it("refuses the chef", async () => {
    as("chef");
    expect((await testRoute.POST(jsonRequest(`${BASE}/test`, {}))).status).toBe(403);
    expect(fetchMock).not.toHaveBeenCalled();
  });
});
