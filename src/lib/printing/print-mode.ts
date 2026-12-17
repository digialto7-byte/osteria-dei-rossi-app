// Where the page runs, for printing (plan 2026-12-13-label-and-comanda-printing §7, ADR-052 "open check"). A web app cannot print silently:
// window.print() opens the OS print sheet (AirPrint on iPhone, the Android print service). In an iOS Home-Screen app (standalone) print()
// has been unreliable or a no-op on some versions, so the page says which mode it runs in and never fails silently: when no print sheet is
// seen, the «Stampa» button stays and a way to open the same page in the browser is offered.

export interface PrintEnv {
  /** Installed app (Home Screen / standalone display mode), not a browser tab. */
  standalone: boolean;
  /** iPhone or iPad (an iPad says "MacIntel" with touch points). */
  ios: boolean;
}

/** Minimal shape of what the detection reads, so it is testable without a DOM. */
export interface PrintEnvSource {
  userAgent: string;
  platform?: string;
  maxTouchPoints?: number;
  /** Safari's own flag for a Home-Screen app. */
  navigatorStandalone?: boolean;
  /** matchMedia("(display-mode: standalone)").matches */
  displayModeStandalone: boolean;
}

export function detectPrintEnv(source: PrintEnvSource): PrintEnv {
  const ios =
    /iPad|iPhone|iPod/.test(source.userAgent) ||
    (source.platform === "MacIntel" && (source.maxTouchPoints ?? 0) > 1);
  return { standalone: source.displayModeStandalone || source.navigatorStandalone === true, ios };
}

/** Reads the real browser. Server render: a plain browser, not iOS. */
export function currentPrintEnv(): PrintEnv {
  if (typeof window === "undefined") return { standalone: false, ios: false };
  const nav = window.navigator as Navigator & { standalone?: boolean };
  return detectPrintEnv({
    userAgent: nav.userAgent,
    platform: nav.platform,
    maxTouchPoints: nav.maxTouchPoints,
    navigatorStandalone: nav.standalone,
    displayModeStandalone: window.matchMedia?.("(display-mode: standalone)").matches ?? false,
  });
}

/** The words of the mode, as message keys. */
export function printModeKey(
  env: PrintEnv,
): "print.mode.iosApp" | "print.mode.app" | "print.mode.browser" {
  if (env.standalone && env.ios) return "print.mode.iosApp";
  if (env.standalone) return "print.mode.app";
  return "print.mode.browser";
}

/** Whether the fallback (open in the browser) is shown up front: an iOS Home-Screen app, the known risky case. */
export function showFallbackUpFront(env: PrintEnv): boolean {
  return env.standalone && env.ios;
}

export type PrintOutcome = "opened" | "not_seen" | "failed";

/** How long to wait for a sign of the print sheet after print() returns. */
export const PRINT_SIGN_WAIT_MS = 1500;
/** A print() that blocks this long was a real, modal print dialog (desktop and Android Chrome block until it closes). */
export const PRINT_BLOCKED_MS = 300;

export interface PrintTarget {
  print: () => void;
  addEventListener: (type: "beforeprint" | "afterprint", listener: () => void) => void;
  removeEventListener: (type: "beforeprint" | "afterprint", listener: () => void) => void;
}

/**
 * Calls print() and reports whether a print sheet was seen: a beforeprint/afterprint event, or print() blocking for a while. "not_seen"
 * does not prove it failed (a sheet may still be open); the page then keeps «Stampa» and offers the browser. "failed": print() threw.
 */
export async function attemptPrint(
  target: PrintTarget,
  now: () => number = () => Date.now(),
  wait: (ms: number) => Promise<void> = (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
): Promise<PrintOutcome> {
  let seen = false;
  const mark = () => {
    seen = true;
  };
  target.addEventListener("beforeprint", mark);
  target.addEventListener("afterprint", mark);
  try {
    const started = now();
    try {
      target.print();
    } catch {
      return "failed";
    }
    if (now() - started >= PRINT_BLOCKED_MS) seen = true;
    if (!seen) await wait(PRINT_SIGN_WAIT_MS);
    return seen ? "opened" : "not_seen";
  } finally {
    target.removeEventListener("beforeprint", mark);
    target.removeEventListener("afterprint", mark);
  }
}
