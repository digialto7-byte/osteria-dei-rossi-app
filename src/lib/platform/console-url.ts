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
  console.error(`Console link left out. ${error.message}`);
  reportError(error);
  return null;
}
