import { describe, expect, it } from "vitest";
import { keyBytes, pushSupport, type PushEnv } from "@/lib/web-push/client";

// Web push (ADR-051): what the «Notifiche» card shows for a browser.
const READY: PushEnv = {
  publicKey: "BKey",
  ios: false,
  standalone: false,
  hasServiceWorker: true,
  hasPushManager: true,
  permission: "default",
};

describe("pushSupport", () => {
  it.each<[string, Partial<PushEnv>, string]>([
    ["a desktop browser", {}, "ready"],
    ["no key configured", { publicKey: undefined }, "not_configured"],
    [
      "an iPhone tab (not on the Home Screen)",
      { ios: true, hasPushManager: false, permission: undefined },
      "ios_install",
    ],
    ["the iPhone Home Screen app", { ios: true, standalone: true }, "ready"],
    ["no PushManager", { hasPushManager: false }, "unsupported"],
    ["permission denied", { permission: "denied" }, "denied"],
  ])("%s", (_name, env, expected) => {
    expect(pushSupport({ ...READY, ...env })).toBe(expected);
  });

  it("decodes the base64url public key", () => {
    expect([...keyBytes("BAEC_-8")]).toEqual([4, 1, 2, 255, 239]);
  });
});
