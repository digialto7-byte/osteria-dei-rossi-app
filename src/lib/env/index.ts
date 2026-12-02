import type { OutputConfig } from "@anthropic-ai/sdk/resources/messages/messages";
import { z } from "zod";

/** Shortest CRON_SECRET accepted (`openssl rand -hex 32` gives 64). */
export const MIN_CRON_SECRET_CHARS = 32;

/** Raised when the process environment is missing or has an invalid variable. */
export class ConfigError extends Error {
  /**
   * @param variables the names of the missing or invalid variables
   * @param reasons per variable, the reason codes of an invalid value (see `originReasons`); never the value or a part of it
   */
  constructor(
    public readonly variables: string[],
    public readonly reasons: Readonly<Record<string, readonly string[]>> = {},
  ) {
    super(
      `Invalid or missing environment variables: ${variables
        .map((name) => {
          const codes = reasons[name];
          return codes && codes.length > 0 ? `${name} (${codes.join(", ")})` : name;
        })
        .join(", ")}`,
    );
    this.name = "ConfigError";
  }
}

type Source = Record<string, string | undefined>;

// Empty strings count as missing: a blank line in .env must not pass as configured.
const required = z.preprocess((value) => (value === "" ? undefined : value), z.string());
const requiredUrl = z.preprocess((value) => (value === "" ? undefined : value), z.url());
const optionalUrl = z.preprocess((value) => (value === "" ? undefined : value), z.url().optional());

const publicSchema = z.object({
  NEXT_PUBLIC_SUPABASE_URL: requiredUrl,
  NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY: required,
});

const serverSchema = publicSchema.extend({
  SENTRY_DSN: optionalUrl,
  VERCEL_ENV: z.enum(["production", "preview", "development"]).optional(),
});

function parse<T extends z.ZodType>(schema: T, source: Source): z.infer<T> {
  const result = schema.safeParse(source);
  if (!result.success) {
    // Only variable names and reason codes go into the error; values may be secrets.
    const names = [...new Set(result.error.issues.map((issue) => String(issue.path[0])))];
    const reasons: Record<string, string[]> = {};
    for (const name of names) {
      const value = source[name];
      const diagnose = Object.hasOwn(DIAGNOSERS, name) ? DIAGNOSERS[name] : undefined;
      if (diagnose && typeof value === "string" && value !== "") reasons[name] = diagnose(value);
    }
    throw new ConfigError(names, reasons);
  }
  return result.data;
}

export interface PublicEnv {
  supabaseUrl: string;
  supabasePublishableKey: string;
}

export type Deployment = "production" | "preview" | "development";

export interface ServerEnv extends PublicEnv {
  sentryDsn: string | undefined;
  deployment: Deployment;
}

function toPublic(parsed: z.infer<typeof publicSchema>): PublicEnv {
  return {
    supabaseUrl: parsed.NEXT_PUBLIC_SUPABASE_URL,
    supabasePublishableKey: parsed.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY,
  };
}

// Next.js inlines NEXT_PUBLIC_* only for literal `process.env.NAME` reads, so they are listed here.
function processSource(): Source {
  return {
    ...process.env,
    NEXT_PUBLIC_SUPABASE_URL: process.env.NEXT_PUBLIC_SUPABASE_URL,
    NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY: process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY,
  };
}

export function readPublicEnv(source: Source = processSource()): PublicEnv {
  return toPublic(parse(publicSchema, source));
}

export function readServerEnv(source: Source = processSource()): ServerEnv {
  const parsed = parse(serverSchema, source);
  return {
    ...toPublic(parsed),
    sentryDsn: parsed.SENTRY_DSN,
    deployment: parsed.VERCEL_ENV ?? "development",
  };
}

export const EXTRACTION_EFFORTS = ["low", "medium", "high"] as const satisfies readonly NonNullable<
  OutputConfig["effort"]
>[];
export type ExtractionEffort = (typeof EXTRACTION_EFFORTS)[number];

// The extraction variables are not part of serverSchema: user-facing routes must boot without them.
const extractionSchema = z.object({
  ANTHROPIC_API_KEY: required,
  // Whatever the provider calls the model; never a literal in src/ (ADR-004, AT5).
  EXTRACTION_MODEL_ID: z.preprocess(
    (value) => (value === "" ? undefined : value),
    z
      .string()
      .min(1)
      .max(100)
      .regex(/^[A-Za-z0-9][A-Za-z0-9._:@/-]*$/),
  ),
  // Line extraction is transcription: low effort keeps a real invoice inside EXTRACTION_TIMEOUT_MS.
  EXTRACTION_EFFORT: z.preprocess(
    (value) => (value === "" ? undefined : value),
    z.enum(EXTRACTION_EFFORTS).default("low"),
  ),
});

const cronSchema = z.object({
  CRON_SECRET: z.preprocess(
    (value) => (value === "" ? undefined : value),
    z.string().min(MIN_CRON_SECRET_CHARS),
  ),
});

/** Shortest PIN_PEPPER accepted (`openssl rand -hex 32` gives 64). */
export const MIN_PIN_PEPPER_CHARS = 32;

// Read only by the staff-auth services (PIN derivation, IP hashing); never part of serverSchema, so routes
// without staff login boot without it.
const pinSchema = z.object({
  PIN_PEPPER: z.preprocess(
    (value) => (value === "" ? undefined : value),
    z.string().min(MIN_PIN_PEPPER_CHARS),
  ),
});

export interface PinEnv {
  pinPepper: string;
}

export interface ExtractionEnv {
  anthropicApiKey: string;
  modelId: string;
  effort: ExtractionEffort;
}

export interface CronEnv {
  cronSecret: string;
}

export function readExtractionEnv(source: Source = processSource()): ExtractionEnv {
  const parsed = parse(extractionSchema, source);
  return {
    anthropicApiKey: parsed.ANTHROPIC_API_KEY,
    modelId: parsed.EXTRACTION_MODEL_ID,
    effort: parsed.EXTRACTION_EFFORT,
  };
}

export function readCronEnv(source: Source = processSource()): CronEnv {
  return { cronSecret: parse(cronSchema, source).CRON_SECRET };
}

export function readPinEnv(source: Source = processSource()): PinEnv {
  return { pinPepper: parse(pinSchema, source).PIN_PEPPER };
}

/**
 * True when PIN login can work here: `PIN_PEPPER` is present and long enough. Read by the device list so the
 * setup guide can warn the owner; it never returns the value. The secret key is not checked: only admin.ts reads it.
 */
export function isPinPepperConfigured(source: Source = processSource()): boolean {
  return pinSchema.safeParse(source).success;
}

/** Shortest reservation gate or link key accepted (`openssl rand -hex 32` gives 64). */
export const MIN_RESERVATION_KEY_CHARS = 32;

const reservationKey = z.preprocess(
  (value) => (value === "" ? undefined : value),
  z.string().min(MIN_RESERVATION_KEY_CHARS),
);

// Read only by the public reservation routes and the mail cron (ADR-032); never part of serverSchema, so the staff app boots without them.
const reservationSchema = z.object({
  RESERVATION_GATE_KEY: reservationKey,
  RESERVATION_LINK_KEY: reservationKey,
  // Kept during a link-key rotation, until every older link has expired.
  RESERVATION_LINK_KEY_PREVIOUS: z.preprocess(
    (value) => (value === "" ? undefined : value),
    z.string().min(MIN_RESERVATION_KEY_CHARS).optional(),
  ),
});

export interface ReservationEnv {
  /** Signs the route gate the anon functions check (same value as Vault `reservation_gate_key`). */
  gateKey: string;
  /** Signs the cancel links and the form tokens. */
  linkKey: string;
  linkKeyPrevious: string | undefined;
}

/** Prefix of the `.env.example` fakes; a production key must never start with it. */
const PLACEHOLDER_KEY_PREFIX = "replace-me";

/**
 * The public reservation routes' keys. A key starting with `replace-me` (the `.env.example` placeholder) is refused when
 * `VERCEL_ENV=production`, as `readMailEnv` refuses `mailpit`. Only variable names go into the error.
 */
export function readReservationEnv(source: Source = processSource()): ReservationEnv {
  const parsed = parse(reservationSchema, source);
  if (source.VERCEL_ENV === "production") {
    const problems = (
      [
        ["RESERVATION_GATE_KEY", parsed.RESERVATION_GATE_KEY],
        ["RESERVATION_LINK_KEY", parsed.RESERVATION_LINK_KEY],
        ["RESERVATION_LINK_KEY_PREVIOUS", parsed.RESERVATION_LINK_KEY_PREVIOUS],
      ] as const
    )
      .filter(([, value]) => value?.startsWith(PLACEHOLDER_KEY_PREFIX))
      .map(([name]) => name);
    if (problems.length > 0) throw new ConfigError(problems);
  }
  return {
    gateKey: parsed.RESERVATION_GATE_KEY,
    linkKey: parsed.RESERVATION_LINK_KEY,
    linkKeyPrevious: parsed.RESERVATION_LINK_KEY_PREVIOUS,
  };
}

export const MAIL_TRANSPORTS = ["resend", "mailpit"] as const;
export type MailTransportName = (typeof MAIL_TRANSPORTS)[number];

const blankToUndefined = (value: unknown) => (value === "" ? undefined : value);
const mailSchema = z.object({
  MAIL_TRANSPORT: z.preprocess(blankToUndefined, z.enum(MAIL_TRANSPORTS)),
  MAIL_FROM: z.preprocess(blankToUndefined, z.string().min(3).max(200)),
  APP_PUBLIC_ORIGIN: requiredUrl,
  RESEND_API_KEY: z.preprocess(blankToUndefined, z.string().optional()),
  MAILPIT_URL: optionalUrl,
});

export interface MailEnv {
  transport: MailTransportName;
  from: string;
  /** The origin cancel links are built on, without a trailing slash. */
  appPublicOrigin: string;
  resendApiKey: string | undefined;
  mailpitUrl: string | undefined;
}

/**
 * The mail cron's settings. `mailpit` is a dev and test sink and is refused when `VERCEL_ENV=production`; production links must be https.
 * Only variable names go into the error.
 */
export function readMailEnv(source: Source = processSource()): MailEnv {
  const parsed = parse(mailSchema, source);
  const production = source.VERCEL_ENV === "production";
  const problems: string[] = [];
  if (production && parsed.MAIL_TRANSPORT === "mailpit") problems.push("MAIL_TRANSPORT");
  if (parsed.MAIL_TRANSPORT === "resend" && !parsed.RESEND_API_KEY) problems.push("RESEND_API_KEY");
  if (parsed.MAIL_TRANSPORT === "mailpit" && !parsed.MAILPIT_URL) problems.push("MAILPIT_URL");
  const origin = new URL(parsed.APP_PUBLIC_ORIGIN);
  if (production && origin.protocol !== "https:") problems.push("APP_PUBLIC_ORIGIN");
  if (problems.length > 0) throw new ConfigError(problems);
  return {
    transport: parsed.MAIL_TRANSPORT,
    from: parsed.MAIL_FROM,
    appPublicOrigin: origin.origin,
    resendApiKey: parsed.RESEND_API_KEY,
    mailpitUrl: parsed.MAILPIT_URL?.replace(/\/+$/, ""),
  };
}

/** A VAPID private key: 32 bytes, base64url without padding (scripts/vapid-keys.ts writes it). */
const VAPID_PRIVATE = /^[A-Za-z0-9_-]{43}$/;
/** A VAPID public key: an uncompressed P-256 point (65 bytes, first byte 0x04), base64url without padding. */
const VAPID_PUBLIC = /^B[A-Za-z0-9_-]{86}$/;
const pushSchema = z.object({
  VAPID_PRIVATE_KEY: z.preprocess(blankToUndefined, z.string().regex(VAPID_PRIVATE)),
  NEXT_PUBLIC_VAPID_PUBLIC_KEY: z.preprocess(blankToUndefined, z.string().regex(VAPID_PUBLIC)),
  VAPID_SUBJECT: z.preprocess(blankToUndefined, z.string().max(200)),
});

export interface PushEnv {
  /** base64url, 32 bytes. Server only (Vercel, Sensitive); never logged. */
  privateKey: string;
  /** base64url, 65 bytes; the browser subscribes with it. */
  publicKey: string;
  /** The VAPID contact: the app's https URL or a mailto: address. */
  subject: string;
}

/**
 * The web push cron's settings (ADR-051). The subject must be an https URL or a mailto: address (RFC 8292). Whether the two keys belong together is
 * checked where the private key is loaded (src/server/web-push/webpush.ts). Only variable names go into the error.
 */
export function readPushEnv(source: Source = processSource()): PushEnv {
  const parsed = parse(pushSchema, source);
  const subject = parsed.VAPID_SUBJECT;
  if (!/^https:\/\/[^\s]+$/.test(subject) && !/^mailto:[^\s@]+@[^\s@]+$/.test(subject))
    throw new ConfigError(["VAPID_SUBJECT"]);
  return {
    privateKey: parsed.VAPID_PRIVATE_KEY,
    publicKey: parsed.NEXT_PUBLIC_VAPID_PUBLIC_KEY,
    subject,
  };
}

// Why an origin-style value was refused, as codes. The value is never quoted: it may be a secret by mistake, and the point of a code is that
// the person fixing it in the Vercel console can see the flaw (an invisible newline, a capital) the dashboard hides. Nothing here corrects a value.
const WHITESPACE_EDGE = /^[ \t\r\n]+|[ \t\r\n]+$/g;
const INVISIBLE = /[\p{Cc}\p{Cf}\p{Z}]/u;
const QUOTES = /["'`]/;
const SCHEME = /^([a-z][a-z0-9+.-]*):\/\//i;

/** The codes every origin-style value shares; `rest` is the value with the quotes and invisible characters removed, for the checks after them. */
function commonReasons(raw: string): { codes: string[]; rest: string } {
  const codes: string[] = [];
  if (raw !== raw.trim()) codes.push("leading_or_trailing_whitespace");
  // An ASCII blank or newline at an edge is the whitespace code above; any other invisible character, or one inside the value, is this one.
  if (INVISIBLE.test(raw.replace(WHITESPACE_EDGE, ""))) codes.push("invisible_character");
  if (QUOTES.test(raw)) codes.push("quotes_or_backticks");
  const rest = raw.replace(/[\p{Cc}\p{Cf}\p{Z}"'`]/gu, "");
  if (rest !== rest.toLowerCase()) codes.push("uppercase");
  return { codes, rest };
}

/** Reason codes for a refused APP_ORIGIN. Never returns an empty list. `unparseable` only when `URL.parse` gives null. */
export function originReasons(raw: string): string[] {
  const { codes, rest } = commonReasons(raw);
  const scheme = SCHEME.exec(rest)?.[1]?.toLowerCase();
  if (scheme !== "http" && scheme !== "https") {
    codes.push("not_http_scheme");
  } else {
    const url = URL.parse(rest);
    if (url === null) {
      codes.push("unparseable");
    } else {
      if (url.username !== "" || url.password !== "") codes.push("has_credentials");
      if (url.search !== "" || url.hash !== "" || url.pathname !== "/") codes.push("has_path");
      else if (rest.endsWith("/")) codes.push("trailing_slash");
      else if (/[?#]/.test(rest)) codes.push("has_path");
      // An explicit port the URL parser would drop (the scheme's default) or that has a leading zero or no digits can never equal `url.origin`.
      const authority = rest.slice(rest.indexOf("//") + 2).split(/[/?#]/)[0] ?? "";
      const port = /:(\d*)$/.exec(authority.slice(authority.lastIndexOf("@") + 1))?.[1];
      if (port !== undefined) {
        const standard = scheme === "https" ? "443" : "80";
        if (!/^[1-9]\d*$/.test(port) || port === standard) codes.push("invalid_port");
      }
      // Parsed fine and nothing above explains the refusal: the parser rewrote the host (punycode, dots, percent-escapes).
      if (codes.length === 0 || codes.every((code) => code === "uppercase")) {
        if (url.origin !== rest && !codes.includes("uppercase")) codes.push("host_not_canonical");
      }
    }
  }
  return codes.length > 0 ? codes : ["unparseable"];
}

/** Reason codes for a refused CONSOLE_HOST. Never returns an empty list. */
export function hostReasons(raw: string): string[] {
  const { codes, rest } = commonReasons(raw);
  let host = rest.replace(SCHEME, () => {
    codes.push("has_scheme");
    return "";
  });
  const cut = host.search(/[/?#]/);
  if (cut !== -1) {
    codes.push(host.slice(cut) === "/" ? "trailing_slash" : "has_path");
    host = host.slice(0, cut);
  }
  if (host.includes("@")) {
    codes.push("has_credentials");
    host = host.slice(host.lastIndexOf("@") + 1);
  }
  const colon = host.lastIndexOf(":");
  if (colon !== -1) {
    const port = host.slice(colon + 1);
    const valid =
      /^[1-9]\d*$/.test(port) && Number(port) <= 65535 && port !== "80" && port !== "443";
    if (!valid) codes.push("invalid_port");
    host = host.slice(0, colon);
  }
  if (!new RegExp(`^${HOST_LABEL}(?:\\.${HOST_LABEL})*$`).test(host.toLowerCase())) {
    codes.push("unparseable");
  }
  return codes.length > 0 ? codes : ["unparseable"];
}

const DIAGNOSERS: Record<string, (raw: string) => string[]> = {
  APP_ORIGIN: originReasons,
  CONSOLE_HOST: hostReasons,
};

// The console's two settings (SP3, plan §3.5). Neither is a secret. Read by the proxy and the console routes only, so never part of serverSchema.
const HOST_LABEL = "[a-z0-9](?:[a-z0-9-]*[a-z0-9])?";
const HOST_PATTERN = new RegExp(`^${HOST_LABEL}(?:\\.${HOST_LABEL})*(?::(\\d{1,5}))?$`);

const consoleHost = z.preprocess(
  blankToUndefined,
  z
    .string()
    .regex(HOST_PATTERN)
    .refine((host) => {
      const port = HOST_PATTERN.exec(host)?.[1];
      // No leading zero, and not 80 or 443: Host headers leave a default port out, so such a value could never match.
      return (
        port === undefined ||
        (/^[1-9]\d*$/.test(port) && Number(port) <= 65535 && port !== "80" && port !== "443")
      );
    })
    .optional(),
);

/** An origin is the scheme, the host and an optional port: what `URL.origin` gives back, so a path, a trailing slash or a login part is refused. */
const appOrigin = z.preprocess(
  blankToUndefined,
  z
    .string()
    .refine((value) => {
      const url = URL.parse(value);
      return (url?.protocol === "https:" || url?.protocol === "http:") && url.origin === value;
    })
    .optional(),
);

/**
 * The console host: a host with an optional port (`console.example.com`, `127.0.0.1:3000`), lowercase, compared with `request.nextUrl.host`.
 * Unset or blank means no console anywhere (Q-P12). A bad value throws; it is never corrected or dropped.
 */
export function readConsoleHost(source: Source = processSource()): string | undefined {
  return parse(z.object({ CONSOLE_HOST: consoleHost }), source).CONSOLE_HOST;
}

/** The venue app's origin, for "Entra nel locale": scheme, host, optional port; no path and no trailing slash. Unset or blank is undefined. */
export function readAppOrigin(source: Source = processSource()): string | undefined {
  return parse(z.object({ APP_ORIGIN: appOrigin }), source).APP_ORIGIN;
}

/** An OAuth client id as Supabase issues it (a UUID today): letters, digits and `._:-`, at most 200 characters. Not a secret (MCP plan §2.2). */
const connectorClientId = z.preprocess(
  (value) => (value === "" ? undefined : value),
  z
    .string()
    .regex(/^[A-Za-z0-9._:-]{1,200}$/)
    .optional(),
);

/**
 * The pre-registered public OAuth client "Claude" of the MCP connector (docs/plans/2026-11-29-mcp-connector.md §2.2). The owner pastes it into Claude's
 * "OAuth client" field, so Impostazioni shows it. Unset or blank is undefined; a bad value throws, like the other config readers.
 */
export function readConnectorClientId(source: Source = processSource()): string | undefined {
  return parse(z.object({ CONNECTOR_OAUTH_CLIENT_ID: connectorClientId }), source)
    .CONNECTOR_OAUTH_CLIENT_ID;
}
