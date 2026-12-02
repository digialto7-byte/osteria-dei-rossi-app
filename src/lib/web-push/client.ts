// Web push in the browser (ADR-051): what this browser can do, and the key the push service needs. No data logic: the card calls /api/push/*.

export type PushSupport = "not_configured" | "ios_install" | "unsupported" | "denied" | "ready";

export interface PushEnv {
  publicKey: string | undefined;
  ios: boolean;
  standalone: boolean;
  hasServiceWorker: boolean;
  hasPushManager: boolean;
  /** Notification.permission, or undefined without the Notification API. */
  permission: NotificationPermission | undefined;
}

/**
 * What the card shows. iOS (16.4+) offers web push only to the app added to the Home Screen, so an iPhone browser tab gets the install hint
 * before anything else; without a configured key nothing can subscribe.
 */
export function pushSupport(env: PushEnv): PushSupport {
  if (!env.publicKey) return "not_configured";
  if (env.ios && !env.standalone) return "ios_install";
  if (!env.hasServiceWorker || !env.hasPushManager || env.permission === undefined)
    return "unsupported";
  if (env.permission === "denied") return "denied";
  return "ready";
}

/** Reads the environment of this browser (client components only). */
export function readPushEnv(): PushEnv {
  const nav = navigator as Navigator & { standalone?: boolean };
  return {
    publicKey: process.env.NEXT_PUBLIC_VAPID_PUBLIC_KEY || undefined,
    ios:
      /iPad|iPhone|iPod/.test(nav.userAgent) ||
      (nav.platform === "MacIntel" && nav.maxTouchPoints > 1),
    standalone:
      window.matchMedia?.("(display-mode: standalone)").matches === true || nav.standalone === true,
    hasServiceWorker: "serviceWorker" in nav,
    hasPushManager: "PushManager" in window,
    permission: "Notification" in window ? Notification.permission : undefined,
  };
}

/** The VAPID public key (base64url) as the bytes PushManager.subscribe expects. */
export function keyBytes(base64url: string): Uint8Array<ArrayBuffer> {
  const base64 = (base64url + "=".repeat((4 - (base64url.length % 4)) % 4))
    .replaceAll("-", "+")
    .replaceAll("_", "/");
  const raw = atob(base64);
  const out = new Uint8Array(new ArrayBuffer(raw.length));
  for (let i = 0; i < raw.length; i += 1) out[i] = raw.charCodeAt(i);
  return out;
}

/** The body POST /api/push/subscription takes, from a browser subscription. */
export function subscriptionBody(subscription: PushSubscription): {
  endpoint: string;
  keys: { p256dh: string; auth: string };
} {
  const json = subscription.toJSON();
  return {
    endpoint: json.endpoint ?? "",
    keys: { p256dh: json.keys?.p256dh ?? "", auth: json.keys?.auth ?? "" },
  };
}
