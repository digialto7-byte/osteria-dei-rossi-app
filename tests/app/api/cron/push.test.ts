import { createECDH } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { fakeSupabase, type FakeResult } from "../../../helpers/fake-supabase";
import { PUSH_BATCH, PUSH_CONCURRENCY } from "@/server/cron/web-push-job";
import { PUSH_TIMEOUT_MS } from "@/server/web-push/webpush";

// Web push (ADR-051): the push cron. The route is the only place where the secret-key client meets the push services. Fake data and keys only.
const SECRET = "test-cron-secret-0123456789abcdef0123456789";
const reportError = vi.fn();
const admin = vi.fn();
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));
vi.mock("@/lib/supabase/admin", () => ({ createSupabaseAdminClient: () => admin() }));

const route = await import("@/app/api/cron/push/route");

const URL_ = "http://localhost:3000/api/cron/push";
const post = (authorization?: string) =>
  new Request(URL_, {
    method: "POST",
    headers: authorization === undefined ? {} : { authorization },
    body: "{}",
  });

function keyPair() {
  const ecdh = createECDH("prime256v1");
  ecdh.generateKeys();
  const d = ecdh.getPrivateKey();
  return {
    privateKey: Buffer.concat([Buffer.alloc(32 - d.length), d]).toString("base64url"),
    publicKey: ecdh.getPublicKey().toString("base64url"),
  };
}
const VAPID = keyPair();
const UA = keyPair();

const row = (n: number, overrides: Record<string, unknown> = {}) => ({
  id: `25000000-0000-4000-8000-0000000000${String(n).padStart(2, "0")}`,
  endpoint: `https://fcm.googleapis.com/fcm/send/fake-endpoint-${n}`,
  p256dh: UA.publicKey,
  auth: "BTBZMqHH6r4Tts7J_aSIgg",
  topic: "0123456789abcdef0123456789abcdef",
  payload: {
    v: 1,
    type: "reservation.request",
    venue: "Osteria Demo A",
    url: "/prenotazioni?data=2026-12-10",
  },
  ...overrides,
});
const ok = (data: unknown): FakeResult => ({ data, error: null });

let fake: ReturnType<typeof fakeSupabase>;
let statuses: (number | Error)[];
const fetchMock = vi.fn(async () => {
  const next = statuses.shift() ?? 201;
  if (next instanceof Error) throw next;
  return new Response(null, { status: next });
});

function setup(claim: FakeResult) {
  fake = fakeSupabase({
    rpc: {
      job_run_start: [ok(7)],
      push_claim: [claim],
      push_finish: [ok({ status: "sent", changed: true })],
    },
  });
  admin.mockReturnValue(fake);
}
const calls = () => fake.rpc.mock.calls.map(([name]) => name as string);
// Sent concurrently: the finishes are compared in id order.
const finishes = () =>
  fake.rpc.mock.calls
    .filter(([name]) => name === "push_finish")
    .map(([, args]) => args as { p_id: string })
    .sort((a, b) => a.p_id.localeCompare(b.p_id));

let warn: ReturnType<typeof vi.spyOn>;
beforeEach(() => {
  reportError.mockReset();
  admin.mockReset();
  fetchMock.mockClear();
  statuses = [];
  vi.stubGlobal("fetch", fetchMock);
  vi.stubEnv("CRON_SECRET", SECRET);
  vi.stubEnv("VAPID_PRIVATE_KEY", VAPID.privateKey);
  vi.stubEnv("NEXT_PUBLIC_VAPID_PUBLIC_KEY", VAPID.publicKey);
  vi.stubEnv("VAPID_SUBJECT", "https://app.example.com");
  warn = vi.spyOn(console, "warn").mockImplementation(() => {});
  setup(ok([]));
});
afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  warn.mockRestore();
});

describe("POST /api/cron/push", () => {
  it("fits a batch of timeouts inside maxDuration", () => {
    expect(route.maxDuration).toBe(60);
    expect(Math.ceil(PUSH_BATCH / PUSH_CONCURRENCY) * PUSH_TIMEOUT_MS).toBeLessThan(
      route.maxDuration * 1000,
    );
  });

  it.each(["reservation.cancelled", "reservation.request_cancelled"])(
    "sends a guest's cancellation (%s) like the other kinds",
    async (type) => {
      const url = "/prenotazioni?data=2026-12-10";
      setup(ok([row(1, { payload: { v: 1, type, venue: "Osteria Demo A", url } })]));
      const response = await route.POST(post(`Bearer ${SECRET}`));
      expect(response.status).toBe(200);
      expect(fetchMock).toHaveBeenCalledTimes(1);
      expect(finishes()).toEqual([
        expect.objectContaining({ p_id: row(1).id, p_outcome: "sent", p_error: null }),
      ]);
    },
  );

  it.each([
    ["no header", undefined],
    ["wrong token", "Bearer wrong-token-0123456789abcdef0123456789"],
  ])("%s -> 401, no RPC, no push", async (_name, header) => {
    const response = await route.POST(post(header));
    expect(response.status).toBe(401);
    expect(admin).not.toHaveBeenCalled();
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it.each([
    ["missing private key", "VAPID_PRIVATE_KEY", "", ["VAPID_PRIVATE_KEY"]],
    [
      "a subject that is neither https nor mailto",
      "VAPID_SUBJECT",
      "http://app.example.com",
      ["VAPID_SUBJECT"],
    ],
    [
      "a public key of another pair",
      "NEXT_PUBLIC_VAPID_PUBLIC_KEY",
      keyPair().publicKey,
      ["NEXT_PUBLIC_VAPID_PUBLIC_KEY"],
    ],
  ])(
    "fails closed with 500 on %s, before any claim, naming only the variable",
    async (_name, variable, value, names) => {
      vi.stubEnv(variable, value);
      const response = await route.POST(post(`Bearer ${SECRET}`));
      expect(response.status).toBe(500);
      expect(calls()).not.toContain("push_claim");
      expect(fetchMock).not.toHaveBeenCalled();
      const reported = reportError.mock.calls[0]?.[0] as { variables: string[]; message: string };
      expect(reported.variables).toEqual(names);
      expect(reported.message).not.toContain(VAPID.privateKey);
    },
  );

  it("claims, sends each delivery and records each outcome: sent, gone, rejected, retry", async () => {
    setup(ok([row(1), row(2), row(3), row(4), row(5)]));
    statuses = [201, 410, 400, 503, new TypeError("fetch failed")];
    const response = await route.POST(post(`Bearer ${SECRET}`));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ handled: 5, sent: 1, gone: 1, failed: 3 });
    expect(fetchMock).toHaveBeenCalledTimes(5);
    expect(finishes()).toEqual([
      { p_id: row(1).id, p_outcome: "sent", p_error: null },
      { p_id: row(2).id, p_outcome: "gone", p_error: "http_410" },
      { p_id: row(3).id, p_outcome: "rejected", p_error: "http_400" },
      { p_id: row(4).id, p_outcome: "retry", p_error: "http_503" },
      { p_id: row(5).id, p_outcome: "retry", p_error: "network" },
    ]);
    expect(calls()).toContain("job_run_finish");
  });

  it("refuses a claimed row it cannot read, and a row with an extra field (only type, venue and link may be sent)", async () => {
    setup(
      ok([
        row(1, { payload: { ...row(1).payload, guest: "Cliente Demo" } }),
        { endpoint: "x" },
        row(2, { endpoint: "https://evil.example/fcm/send/xx" }),
      ]),
    );
    const response = await route.POST(post(`Bearer ${SECRET}`));
    expect(await response.json()).toEqual({ handled: 3, sent: 0, gone: 0, failed: 3 });
    expect(fetchMock).not.toHaveBeenCalled();
    expect(finishes()).toEqual([
      { p_id: row(1).id, p_outcome: "rejected", p_error: "row_invalid" },
      { p_id: row(2).id, p_outcome: "rejected", p_error: "endpoint_invalid" },
    ]);
  });

  it("logs ids, outcomes and codes only: never the endpoint, the keys, the venue or the payload", async () => {
    setup(ok([row(1), row(2)]));
    statuses = [201, 404];
    await route.POST(post(`Bearer ${SECRET}`));
    const logged = (warn.mock.calls as unknown[][]).map((c) => String(c[0])).join("\n");
    expect(logged).toContain(row(1).id);
    for (const secret of [
      "fcm.googleapis.com",
      UA.publicKey,
      "BTBZMqHH6r4Tts7J_aSIgg",
      "Osteria Demo A",
      "prenotazioni",
      VAPID.privateKey,
    ]) {
      expect(logged).not.toContain(secret);
    }
    expect(reportError).not.toHaveBeenCalled();
  });

  it("a failed claim fails the run, and a failed finish is reported by code", async () => {
    setup({ data: null, error: { code: "42501", message: "nope" } });
    expect((await route.POST(post(`Bearer ${SECRET}`))).status).toBe(500);
    expect(String((reportError.mock.calls[0]?.[0] as Error).message)).toBe(
      "push_claim failed: 42501",
    );
    reportError.mockReset();
    fake = fakeSupabase({
      rpc: {
        job_run_start: [ok(7)],
        push_claim: [ok([row(1)])],
        push_finish: [{ data: null, error: { code: "P0002", message: "x" } }],
      },
    });
    admin.mockReturnValue(fake);
    expect((await route.POST(post(`Bearer ${SECRET}`))).status).toBe(200);
    expect(String((reportError.mock.calls[0]?.[0] as Error).message)).toBe(
      "push_finish failed: P0002",
    );
  });
});

describe("the round budget", () => {
  it("starts no new round after 40 s; the rows not started come back after their lease", async () => {
    const { runWebPushJob } = await import("@/server/cron/web-push-job");
    const { loadVapid } = await import("@/server/web-push/webpush");
    setup(ok(Array.from({ length: 15 }, (_, i) => row(i + 1))));
    let now = 0;
    const result = await runWebPushJob({
      admin: fake as never,
      vapid: loadVapid(VAPID.privateKey, VAPID.publicKey, "https://app.example.com"),
      fetch: fetchMock as never,
      clock: () => (now += 25_000),
      log: () => {},
    });
    expect(result.handled).toBe(10);
    expect(fetchMock).toHaveBeenCalledTimes(10);
  });
});
