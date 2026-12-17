import { describe, expect, it, vi } from "vitest";
import {
  attemptPrint,
  detectPrintEnv,
  PRINT_SIGN_WAIT_MS,
  printModeKey,
  showFallbackUpFront,
  type PrintTarget,
} from "@/lib/printing/print-mode";

const IPHONE =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148";
const ANDROID =
  "Mozilla/5.0 (Linux; Android 15; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36";
const MAC =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15";

describe("detectPrintEnv", () => {
  it("an iPhone Home-Screen app: standalone and iOS (Safari's own flag)", () => {
    expect(
      detectPrintEnv({
        userAgent: IPHONE,
        navigatorStandalone: true,
        displayModeStandalone: false,
      }),
    ).toEqual({
      standalone: true,
      ios: true,
    });
  });

  it("an iPad says MacIntel with touch points: still iOS", () => {
    expect(
      detectPrintEnv({
        userAgent: MAC,
        platform: "MacIntel",
        maxTouchPoints: 5,
        displayModeStandalone: true,
      }),
    ).toEqual({ standalone: true, ios: true });
  });

  it("a Mac is not iOS; an Android installed app is standalone, not iOS", () => {
    expect(
      detectPrintEnv({
        userAgent: MAC,
        platform: "MacIntel",
        maxTouchPoints: 0,
        displayModeStandalone: false,
      }),
    ).toEqual({
      standalone: false,
      ios: false,
    });
    expect(detectPrintEnv({ userAgent: ANDROID, displayModeStandalone: true })).toEqual({
      standalone: true,
      ios: false,
    });
  });
});

describe("printModeKey and showFallbackUpFront", () => {
  it("names the three modes", () => {
    expect(printModeKey({ standalone: true, ios: true })).toBe("print.mode.iosApp");
    expect(printModeKey({ standalone: true, ios: false })).toBe("print.mode.app");
    expect(printModeKey({ standalone: false, ios: true })).toBe("print.mode.browser");
  });

  it("offers the browser up front only in an iOS Home-Screen app", () => {
    expect(showFallbackUpFront({ standalone: true, ios: true })).toBe(true);
    expect(showFallbackUpFront({ standalone: false, ios: true })).toBe(false);
    expect(showFallbackUpFront({ standalone: true, ios: false })).toBe(false);
  });
});

/** A fake window: print() runs `onPrint`, listeners are kept so the test can fire them. */
function target(onPrint: (fire: (type: "beforeprint" | "afterprint") => void) => void) {
  const listeners = new Map<string, Set<() => void>>();
  const fire = (type: "beforeprint" | "afterprint") => listeners.get(type)?.forEach((l) => l());
  const t: PrintTarget & { count: () => number } = {
    print: vi.fn(() => onPrint(fire)),
    addEventListener: (type, l) => {
      if (!listeners.has(type)) listeners.set(type, new Set());
      listeners.get(type)!.add(l);
    },
    removeEventListener: (type, l) => listeners.get(type)?.delete(l),
    count: () => [...listeners.values()].reduce((n, s) => n + s.size, 0),
  };
  return t;
}

describe("attemptPrint", () => {
  const noWait = vi.fn(async () => {});

  it("a beforeprint event means the print sheet opened, without waiting", async () => {
    const win = target((fire) => fire("beforeprint"));
    expect(await attemptPrint(win, () => 0, noWait)).toBe("opened");
    expect(win.print).toHaveBeenCalledTimes(1);
    expect(win.count()).toBe(0);
  });

  it("a print() that blocks (a modal dialog) counts as opened", async () => {
    let clock = 0;
    const win = target(() => {
      clock += 5000;
    });
    expect(await attemptPrint(win, () => clock, noWait)).toBe("opened");
  });

  it("an event that comes during the wait counts too", async () => {
    let fireLater: ((type: "beforeprint" | "afterprint") => void) | null = null;
    const win = target((fire) => {
      fireLater = fire;
    });
    const wait = vi.fn(async (ms: number) => {
      expect(ms).toBe(PRINT_SIGN_WAIT_MS);
      fireLater!("afterprint");
    });
    expect(await attemptPrint(win, () => 0, wait)).toBe("opened");
  });

  it("nothing at all (the iOS Home-Screen no-op): not_seen, never a silent success", async () => {
    const win = target(() => {});
    expect(await attemptPrint(win, () => 0, noWait)).toBe("not_seen");
    expect(win.count()).toBe(0);
  });

  it("a print() that throws: failed, and the listeners are removed", async () => {
    const win = target(() => {
      throw new Error("blocked");
    });
    expect(await attemptPrint(win, () => 0, noWait)).toBe("failed");
    expect(win.count()).toBe(0);
  });
});
