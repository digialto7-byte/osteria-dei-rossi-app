import { createDecipheriv, createECDH, createHmac, createPublicKey, verify } from "node:crypto";
import { describe, expect, it, vi } from "vitest";
import { ConfigError } from "@/lib/env";
import {
  encryptPayload,
  endpointAllowed,
  loadVapid,
  outcomeOf,
  sendPush,
  vapidAuthorization,
  VAPID_EXPIRY_S,
} from "@/server/web-push/webpush";

vi.mock("server-only", () => ({}));

const b = (text: string) => Buffer.from(text, "base64url");

// RFC 8291 Appendix A: the example's keys, salt and expected message.
const RFC = {
  plaintext: "When I grow up, I want to be a watermelon",
  asPrivate: "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw",
  uaPrivate: "q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94",
  uaPublic:
    "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4",
  salt: "DGv6ra1nlYgDCS1FRnbzlw",
  auth: "BTBZMqHH6r4Tts7J_aSIgg",
  message:
    "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN",
};

/** The receiving side of RFC 8291, written independently of the module: decrypts a body with the user agent's private key. */
function decrypt(body: Buffer, uaPrivate: Buffer, uaPublic: Buffer, auth: Buffer): string {
  const salt = body.subarray(0, 16);
  const idlen = body[20]!;
  const asPublic = body.subarray(21, 21 + idlen);
  const record = body.subarray(21 + idlen);
  const ecdh = createECDH("prime256v1");
  ecdh.setPrivateKey(uaPrivate);
  const h = (k: Buffer, d: Buffer) => createHmac("sha256", k).update(d).digest();
  const prkKey = h(auth, ecdh.computeSecret(asPublic));
  const ikm = h(
    prkKey,
    Buffer.concat([Buffer.from("WebPush: info\0", "latin1"), uaPublic, asPublic, Buffer.from([1])]),
  );
  const prk = h(salt, ikm);
  const cek = h(prk, Buffer.from("Content-Encoding: aes128gcm\0\u0001", "latin1")).subarray(0, 16);
  const nonce = h(prk, Buffer.from("Content-Encoding: nonce\0\u0001", "latin1")).subarray(0, 12);
  const decipher = createDecipheriv("aes-128-gcm", cek, nonce);
  decipher.setAuthTag(record.subarray(record.length - 16));
  const padded = Buffer.concat([
    decipher.update(record.subarray(0, record.length - 16)),
    decipher.final(),
  ]);
  expect(padded.at(-1)).toBe(2);
  return padded.subarray(0, padded.length - 1).toString("utf8");
}

describe("RFC 8291 encryption", () => {
  it("reproduces the RFC 8291 Appendix A message byte for byte", () => {
    const body = encryptPayload(Buffer.from(RFC.plaintext, "utf8"), RFC.uaPublic, RFC.auth, {
      senderPrivateKey: b(RFC.asPrivate),
      salt: b(RFC.salt),
    });
    expect(body.toString("base64url")).toBe(RFC.message);
  });

  it("decrypts with the receiver's key, with a fresh key and salt each time", () => {
    const one = encryptPayload(Buffer.from('{"v":1}', "utf8"), RFC.uaPublic, RFC.auth);
    const two = encryptPayload(Buffer.from('{"v":1}', "utf8"), RFC.uaPublic, RFC.auth);
    expect(one.equals(two)).toBe(false);
    expect(one.readUInt32BE(16)).toBe(4096);
    expect(decrypt(one, b(RFC.uaPrivate), b(RFC.uaPublic), b(RFC.auth))).toBe('{"v":1}');
  });

  it("refuses bad keys and a payload over the limit, with codes", () => {
    expect(() => encryptPayload(Buffer.from("x"), "AAAA", RFC.auth)).toThrow("keys_invalid");
    expect(() => encryptPayload(Buffer.from("x"), RFC.uaPublic, "AAAA")).toThrow("keys_invalid");
    expect(() =>
      encryptPayload(Buffer.from("x"), RFC.uaPublic.replace("B", "+"), RFC.auth),
    ).toThrow("keys_invalid");
    expect(() => encryptPayload(Buffer.alloc(3001), RFC.uaPublic, RFC.auth)).toThrow(
      "payload_too_large",
    );
  });
});

describe("the endpoint allowlist (as app.push_endpoint_ok)", () => {
  it.each([
    ["https://fcm.googleapis.com/fcm/send/fake-0001", true],
    ["https://web.push.apple.com/QFake0002", true],
    ["https://updates.push.services.mozilla.com/wpush/v2/fake-0003", true],
    ["https://wns2-par02p.notify.windows.com/w/?token=fake0004", true],
    ["http://fcm.googleapis.com/fcm/send/fake-0001", false],
    ["https://fcm.googleapis.com.evil.example/fcm/send/x", false],
    ["https://evilpush.apple.com/QFake0002", false],
    ["https://push.apple.com.evil.example/QFake0002", false],
    ["https://.push.apple.com/QFake0002xxxx", false],
    ["https://user@fcm.googleapis.com/fcm/send/fake", false],
    ["https://fcm.googleapis.com:8443/fcm/send/fake", false],
    ["https://127.0.0.1/fcm/send/fake-0001", false],
    ["https://FCM.googleapis.com/fcm/send/fake-0001", false],
    [`https://fcm.googleapis.com/fcm/send/${"a".repeat(1000)}`, false],
    ["https://fcm.googleapis.com/fcm/send/a b", false],
  ])("%s → %s", (endpoint, allowed) => {
    expect(endpointAllowed(endpoint)).toBe(allowed);
  });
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

describe("VAPID", () => {
  it("signs an ES256 token for the endpoint's origin, with the subject and a 12-hour expiry", () => {
    const pair = keyPair();
    const vapid = loadVapid(pair.privateKey, pair.publicKey, "https://app.example.test");
    const header = vapidAuthorization("https://web.push.apple.com/QFake0002", vapid, 1_000_000);
    const [, token, key] = /^vapid t=([^,]+), k=(.+)$/.exec(header)!;
    expect(key).toBe(pair.publicKey);
    const [h, c, s] = token!.split(".");
    expect(JSON.parse(b(h!).toString())).toEqual({ typ: "JWT", alg: "ES256" });
    expect(JSON.parse(b(c!).toString())).toEqual({
      aud: "https://web.push.apple.com",
      exp: 1_000_000 + VAPID_EXPIRY_S,
      sub: "https://app.example.test",
    });
    const point = b(pair.publicKey);
    const publicKey = createPublicKey({
      key: {
        kty: "EC",
        crv: "P-256",
        x: point.subarray(1, 33).toString("base64url"),
        y: point.subarray(33).toString("base64url"),
      },
      format: "jwk",
    });
    expect(
      verify(
        "sha256",
        Buffer.from(`${h}.${c}`),
        { key: publicKey, dsaEncoding: "ieee-p1363" },
        b(s!),
      ),
    ).toBe(true);
  });

  it("refuses a public key that does not belong to the private key, and a malformed private key, by variable name", () => {
    const one = keyPair();
    const two = keyPair();
    expect(() => loadVapid(one.privateKey, two.publicKey, "https://x.example")).toThrow(
      ConfigError,
    );
    expect(() => loadVapid(one.privateKey, two.publicKey, "https://x.example")).toThrow(
      "NEXT_PUBLIC_VAPID_PUBLIC_KEY",
    );
    expect(() => loadVapid("short", one.publicKey, "https://x.example")).toThrow(
      "VAPID_PRIVATE_KEY",
    );
  });
});

describe("sendPush", () => {
  const pair = keyPair();
  const vapid = loadVapid(pair.privateKey, pair.publicKey, "mailto:push@example.test");
  const message = {
    endpoint: "https://fcm.googleapis.com/fcm/send/fake-0001",
    p256dh: RFC.uaPublic,
    auth: RFC.auth,
    topic: "0123456789abcdef0123456789abcdef",
    payload: {
      v: 1,
      type: "reservation.request",
      venue: "Osteria Demo",
      url: "/prenotazioni?data=2026-12-10",
    },
  };

  it("posts the encrypted body with the push headers, no redirects, and reads the outcome from the status", async () => {
    const fetch = vi.fn(async () => new Response(null, { status: 201 }));
    expect(await sendPush(message, { vapid, fetch, now: () => 1_000_000 })).toEqual({
      outcome: "sent",
    });
    const [url, init] = fetch.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe(message.endpoint);
    expect(init.method).toBe("POST");
    expect(init.redirect).toBe("manual");
    const headers = init.headers as Record<string, string>;
    expect(headers).toMatchObject({
      "Content-Encoding": "aes128gcm",
      "Content-Type": "application/octet-stream",
      TTL: "3600",
      Urgency: "high",
      Topic: message.topic,
    });
    expect(headers.Authorization).toMatch(/^vapid t=[\w-]+\.[\w-]+\.[\w-]+, k=B[\w-]{86}$/);
    const body = Buffer.from(init.body as Uint8Array);
    expect(JSON.parse(decrypt(body, b(RFC.uaPrivate), b(RFC.uaPublic), b(RFC.auth)))).toEqual(
      message.payload,
    );
  });

  it.each([
    [201, { outcome: "sent" }],
    [404, { outcome: "gone", code: "http_404" }],
    [410, { outcome: "gone", code: "http_410" }],
    [400, { outcome: "rejected", code: "http_400" }],
    [413, { outcome: "rejected", code: "http_413" }],
    [301, { outcome: "rejected", code: "http_301" }],
    [403, { outcome: "retry", code: "http_403" }],
    [429, { outcome: "retry", code: "http_429" }],
    [503, { outcome: "retry", code: "http_503" }],
  ])("status %s", (status, outcome) => {
    expect(outcomeOf(status)).toEqual(outcome);
  });

  it("never calls a host off the list, and never throws", async () => {
    const fetch = vi.fn();
    expect(
      await sendPush({ ...message, endpoint: "https://evil.example/x/fcm-send" }, { vapid, fetch }),
    ).toEqual({
      outcome: "rejected",
      code: "endpoint_invalid",
    });
    expect(await sendPush({ ...message, topic: "not a topic!" }, { vapid, fetch })).toEqual({
      outcome: "rejected",
      code: "topic_invalid",
    });
    expect(await sendPush({ ...message, p256dh: "AAAA" }, { vapid, fetch })).toEqual({
      outcome: "rejected",
      code: "keys_invalid",
    });
    expect(fetch).not.toHaveBeenCalled();
    const down = vi.fn(async () => {
      throw new TypeError("fetch failed");
    });
    expect(await sendPush(message, { vapid, fetch: down })).toEqual({
      outcome: "retry",
      code: "network",
    });
    const slow = vi.fn(async () => {
      throw Object.assign(new Error("The operation timed out."), { name: "TimeoutError" });
    });
    expect(await sendPush(message, { vapid, fetch: slow })).toEqual({
      outcome: "retry",
      code: "timeout",
    });
  });
});
