import "server-only";
import {
  createCipheriv,
  createECDH,
  createHmac,
  createPrivateKey,
  randomBytes,
  sign,
  type KeyObject,
} from "node:crypto";
import { ConfigError } from "@/lib/env";

// Web push without a library (ADR-051): RFC 8291 message encryption (aes128gcm, RFC 8188) and RFC 8292 VAPID, with node:crypto only.
// Nothing here logs. Keys, endpoints and payloads never leave this module except in the request to the push service; errors are codes.

/** How long a push service keeps an undelivered message (seconds). */
export const PUSH_TTL_S = 3600;
/** One request to a push service, at most (milliseconds). */
export const PUSH_TIMEOUT_MS = 10_000;
/** The VAPID token's lifetime (RFC 8292: at most 24 hours). */
export const VAPID_EXPIRY_S = 12 * 3600;
/** The record size written in the aes128gcm header; one record holds the whole message. */
const RECORD_SIZE = 4096;
/** The largest plaintext accepted: one record minus the tag and the padding delimiter, with room to spare. */
export const MAX_PLAINTEXT_BYTES = 3000;

/** A failure a caller turns into a code (never a message with data). */
export class PushError extends Error {
  constructor(public readonly code: string) {
    super(code);
    this.name = "PushError";
  }
}

const B64URL = /^[A-Za-z0-9_-]*$/;
const b64u = (bytes: Uint8Array) => Buffer.from(bytes).toString("base64url");
function fromB64u(text: string, code: string): Buffer {
  if (!B64URL.test(text)) throw new PushError(code);
  return Buffer.from(text, "base64url");
}
const hmac = (key: Uint8Array, data: Uint8Array) => createHmac("sha256", key).update(data).digest();
const info = (label: string) => Buffer.concat([Buffer.from(label, "ascii"), Buffer.from([0])]);
const ONE = Buffer.from([1]);

// ------------------------------------------------------------------------------------------------------------------------------
// The endpoint allowlist: the same rule as app.push_endpoint_ok (checked again here before every request, SSRF).
const HOSTS = new Set(["fcm.googleapis.com", "updates.push.services.mozilla.com"]);
const SUFFIXES = [".push.apple.com", ".notify.windows.com"];
const ENDPOINT = /^https:\/\/[a-z0-9.-]+\/[!-~]*$/;
const LABELS = /^[a-z0-9-]+(\.[a-z0-9-]+)*$/;

/** True for an https URL on a known push service: exact host, or a host that ends in one of the suffixes with its dot. No port, no user info. */
export function endpointAllowed(endpoint: string): boolean {
  if (endpoint.length < 20 || endpoint.length > 1024 || !ENDPOINT.test(endpoint)) return false;
  const host = endpoint.slice("https://".length, endpoint.indexOf("/", "https://".length));
  if (HOSTS.has(host)) return true;
  return SUFFIXES.some(
    (suffix) => host.endsWith(suffix) && LABELS.test(host.slice(0, -suffix.length)),
  );
}

// ------------------------------------------------------------------------------------------------------------------------------
// RFC 8291 encryption.
export interface EncryptOptions {
  /** Tests only: the sender's ephemeral private key (32 bytes) and the salt (16 bytes) of RFC 8291 Appendix A. */
  senderPrivateKey?: Uint8Array;
  salt?: Uint8Array;
}

/** The aes128gcm body for one subscription: salt, record size, the sender's public key, then the encrypted record. */
export function encryptPayload(
  plaintext: Uint8Array,
  p256dh: string,
  auth: string,
  options: EncryptOptions = {},
): Buffer {
  const uaPublic = fromB64u(p256dh, "keys_invalid");
  const authSecret = fromB64u(auth, "keys_invalid");
  if (uaPublic.length !== 65 || uaPublic[0] !== 4 || authSecret.length !== 16)
    throw new PushError("keys_invalid");
  if (plaintext.length > MAX_PLAINTEXT_BYTES) throw new PushError("payload_too_large");

  const ecdh = createECDH("prime256v1");
  if (options.senderPrivateKey) ecdh.setPrivateKey(Buffer.from(options.senderPrivateKey));
  else ecdh.generateKeys();
  const asPublic = ecdh.getPublicKey();
  let shared: Buffer;
  try {
    shared = ecdh.computeSecret(uaPublic);
  } catch {
    throw new PushError("keys_invalid");
  }
  const salt = Buffer.from(options.salt ?? randomBytes(16));

  const prkKey = hmac(authSecret, shared);
  const ikm = hmac(prkKey, Buffer.concat([info("WebPush: info"), uaPublic, asPublic, ONE]));
  const prk = hmac(salt, ikm);
  const cek = hmac(prk, Buffer.concat([info("Content-Encoding: aes128gcm"), ONE])).subarray(0, 16);
  const nonce = hmac(prk, Buffer.concat([info("Content-Encoding: nonce"), ONE])).subarray(0, 12);

  const cipher = createCipheriv("aes-128-gcm", cek, nonce);
  // A single record: the plaintext and the last-record delimiter 0x02 (no further padding).
  const record = Buffer.concat([
    cipher.update(Buffer.concat([Buffer.from(plaintext), Buffer.from([2])])),
    cipher.final(),
    cipher.getAuthTag(),
  ]);

  const header = Buffer.alloc(16 + 4 + 1);
  salt.copy(header, 0);
  header.writeUInt32BE(RECORD_SIZE, 16);
  header[20] = asPublic.length;
  return Buffer.concat([header, asPublic, record]);
}

// ------------------------------------------------------------------------------------------------------------------------------
// RFC 8292 VAPID.
export interface Vapid {
  key: KeyObject;
  /** base64url of the uncompressed public point. */
  publicKey: string;
  subject: string;
}

/** Loads the key pair from the environment's values; refuses a public key that does not belong to the private one (a copy-paste slip). */
export function loadVapid(privateKey: string, publicKey: string, subject: string): Vapid {
  let d: Buffer;
  let point: Buffer;
  try {
    d = fromB64u(privateKey, "config");
    if (d.length !== 32) throw new PushError("config");
    const ecdh = createECDH("prime256v1");
    ecdh.setPrivateKey(d);
    point = ecdh.getPublicKey();
  } catch {
    throw new ConfigError(["VAPID_PRIVATE_KEY"]);
  }
  if (b64u(point) !== publicKey) throw new ConfigError(["NEXT_PUBLIC_VAPID_PUBLIC_KEY"]);
  const key = createPrivateKey({
    key: {
      kty: "EC",
      crv: "P-256",
      d: b64u(d),
      x: b64u(point.subarray(1, 33)),
      y: b64u(point.subarray(33, 65)),
    },
    format: "jwk",
  });
  return { key, publicKey, subject };
}

/** The Authorization header for one endpoint: an ES256 token for the endpoint's origin, and the public key (RFC 8292 §3). */
export function vapidAuthorization(endpoint: string, vapid: Vapid, nowSeconds: number): string {
  const json = (value: unknown) => b64u(Buffer.from(JSON.stringify(value), "utf8"));
  const input = `${json({ typ: "JWT", alg: "ES256" })}.${json({ aud: new URL(endpoint).origin, exp: nowSeconds + VAPID_EXPIRY_S, sub: vapid.subject })}`;
  const signature = sign("sha256", Buffer.from(input, "ascii"), {
    key: vapid.key,
    dsaEncoding: "ieee-p1363",
  });
  return `vapid t=${input}.${b64u(signature)}, k=${vapid.publicKey}`;
}

// ------------------------------------------------------------------------------------------------------------------------------
// One send.
export interface PushMessage {
  endpoint: string;
  p256dh: string;
  auth: string;
  /** RFC 8030 Topic: at most 32 base64url characters; a newer message with the same topic replaces an undelivered one. */
  topic?: string;
  payload: unknown;
}

export type PushOutcome =
  | { outcome: "sent" }
  | { outcome: "gone"; code: string }
  | { outcome: "rejected"; code: string }
  | { outcome: "retry"; code: string };

export interface SendDeps {
  vapid: Vapid;
  fetch?: typeof fetch;
  /** Seconds since the epoch; defaults to the clock. */
  now?: () => number;
  timeoutMs?: number;
}

const TOPIC = /^[A-Za-z0-9_-]{1,32}$/;

/** What a push service's status means for the delivery: 2xx sent; 404 and 410 gone (the browser dropped the subscription); 401, 403, 408, 429 and 5xx retry; any other answer (a redirect, 400, 413) rejected. */
export function outcomeOf(status: number): PushOutcome {
  if (status >= 200 && status < 300) return { outcome: "sent" };
  const code = `http_${status}`;
  if (status === 404 || status === 410) return { outcome: "gone", code };
  if (status === 401 || status === 403 || status === 408 || status === 429 || status >= 500)
    return { outcome: "retry", code };
  return { outcome: "rejected", code };
}

/** Encrypts and sends one message. Never throws: every failure is an outcome with a code. Redirects are not followed. */
export async function sendPush(message: PushMessage, deps: SendDeps): Promise<PushOutcome> {
  if (!endpointAllowed(message.endpoint)) return { outcome: "rejected", code: "endpoint_invalid" };
  if (message.topic !== undefined && !TOPIC.test(message.topic))
    return { outcome: "rejected", code: "topic_invalid" };
  let body: Buffer;
  try {
    body = encryptPayload(
      Buffer.from(JSON.stringify(message.payload), "utf8"),
      message.p256dh,
      message.auth,
    );
  } catch (error) {
    return {
      outcome: "rejected",
      code: error instanceof PushError ? error.code : "encrypt_failed",
    };
  }
  const headers: Record<string, string> = {
    Authorization: vapidAuthorization(
      message.endpoint,
      deps.vapid,
      Math.floor(deps.now?.() ?? Date.now() / 1000),
    ),
    "Content-Encoding": "aes128gcm",
    "Content-Type": "application/octet-stream",
    TTL: String(PUSH_TTL_S),
    Urgency: "high",
  };
  if (message.topic) headers.Topic = message.topic;
  try {
    const response = await (deps.fetch ?? fetch)(message.endpoint, {
      method: "POST",
      headers,
      body: new Uint8Array(body),
      redirect: "manual",
      signal: AbortSignal.timeout(deps.timeoutMs ?? PUSH_TIMEOUT_MS),
    });
    // The answer's body is not read: it can only carry the service's own text.
    await response.body?.cancel().catch(() => undefined);
    return outcomeOf(response.status);
  } catch (error) {
    const name =
      typeof error === "object" && error !== null && "name" in error ? String(error.name) : "";
    return {
      outcome: "retry",
      code: name === "TimeoutError" || name === "AbortError" ? "timeout" : "network",
    };
  }
}
