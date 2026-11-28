import { ConfigError, readAppOrigin, readConsoleHost } from "@/lib/env";
import { reportError } from "@/lib/observability/report";

/**
 * SP3 step 19 (plan §3.7, UX C6): the console's home for «Torna alla console», or null when there is no console (CONSOLE_HOST unset, Q-P12). The scheme is the
 * venue app's own (APP_ORIGIN): https in production, http on the local stack (127.0.0.1:3000); https when APP_ORIGIN is unset.
 */
export function consoleHomeUrl(
  consoleHost: string | undefined,
  appOrigin: string | undefined,
): string | null {
  if (consoleHost === undefined) return null;
  const scheme =
    appOrigin !== undefined && URL.parse(appOrigin)?.protocol === "http:" ? "http" : "https";
  return `${scheme}://${consoleHost}/`;
}

/**
 * The console link for a venue page, or null. The link is a convenience, so a bad CONSOLE_HOST or APP_ORIGIN must never take a venue page down
 * (incident 2026-11-28): the link is left out and the error is reported loudly, with the reason codes and never the value. Both variables are read
 * so one report names both. The console routes and /api/platform/tenants/[id]/open still refuse a bad value with their own error.
 */
function reportConfigError(error: ConfigError, what: string): void {
  console.error(`${what}. ${error.message}`);
  reportError(error);
}

/**
 * CONSOLE_HOST for the proxy, which runs on every request: a bad value means "no console" (undefined, as when unset), so console paths answer 404
 * on every host and venue pages are served. It is reported with the reason codes, never the value, and never corrected (incident 2026-11-28).
 */
export function readConsoleHostOrNone(): string | undefined {
  try {
    return readConsoleHost();
  } catch (error) {
    if (!(error instanceof ConfigError)) throw error;
    reportConfigError(error, "CONSOLE_HOST refused, so there is no console");
    return undefined;
  }
}

export function readConsoleLink(): string | null {
  const failed: ConfigError[] = [];
  const attempt = <T>(read: () => T): T | undefined => {
    try {
      return read();
    } catch (error) {
      if (!(error instanceof ConfigError)) throw error;
      failed.push(error);
      return undefined;
    }
  };
  const host = attempt(() => readConsoleHost());
  const origin = attempt(() => readAppOrigin());
  if (failed.length === 0) return consoleHomeUrl(host, origin);
  const variables = failed.flatMap((error) => error.variables);
  const reasons = Object.assign({}, ...failed.map((error) => error.reasons));
  const error = new ConfigError(variables, reasons);
  reportConfigError(error, "Console link left out");
  return null;
}
