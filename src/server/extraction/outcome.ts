import type { Message } from "@anthropic-ai/sdk/resources/messages/messages";
import { APIConnectionTimeoutError, APIError } from "@anthropic-ai/sdk";
import { MAX_EXTRACTED_LINES } from "@/server/extraction/constants";
import { InvoiceExtraction } from "@/server/extraction/schema";

export type FailureCode =
  | "provider_timeout"
  | "provider_unavailable"
  | "provider_rate_limited"
  | "provider_auth"
  | "provider_rejected"
  | "refused"
  | "output_truncated"
  | "schema_invalid";

export interface Failure {
  ok: false;
  code: FailureCode;
  /** Worth another attempt after a backoff. */
  retryable: boolean;
  /** Configuration fault (401/403): give the attempt back and wait long, do not burn it. */
  release: boolean;
  /**
   * For schema_invalid only: which rule failed, as `path=code` pairs (schema field names, line
   * indexes and Zod issue codes; never a value from the document). Stored as
   * `schema_invalid:<detail>` so the next failure is diagnosable.
   */
  detail?: string;
}

const failure = (code: FailureCode, retryable: boolean, release = false): Failure => ({
  ok: false,
  code,
  retryable,
  release,
});

/** Maps whatever the SDK call threw. Total: an unknown error counts as the provider being down. */
export function classifyError(error: unknown): Failure {
  if (error instanceof APIConnectionTimeoutError) return failure("provider_timeout", true);
  if (error instanceof APIError) {
    const status = error.status;
    if (status === undefined) return failure("provider_unavailable", true);
    if (status === 401 || status === 403) return failure("provider_auth", false, true);
    if (status === 429) return failure("provider_rate_limited", true);
    if (status >= 500) return failure("provider_unavailable", true);
    return failure("provider_rejected", false);
  }
  return failure("provider_unavailable", true);
}

/** At most this many issues are named in a schema_invalid detail. */
const MAX_DETAIL_ISSUES = 3;
/** The detail fits the 200 characters the constraint allows after `schema_invalid:`. */
export const MAX_DETAIL_CHARS = 200;
/** Matches the invoice_extraction_error_ck pattern: lower-case letters, digits and _ . = , only. */
const detailPart = (value: string) =>
  value
    .toLowerCase()
    .replace(/[^a-z0-9_]/g, "_")
    .slice(0, 40);

/** `path=code` for the first issues. Paths are schema keys and indexes; custom issues give their message. */
export function schemaDetail(
  issues: readonly { code: string; path: readonly PropertyKey[]; message: string }[],
): string {
  return issues
    .slice(0, MAX_DETAIL_ISSUES)
    .map((issue) => {
      const path =
        issue.path.length === 0 ? "root" : issue.path.map((p) => detailPart(String(p))).join(".");
      return `${path}=${detailPart(issue.code === "custom" ? issue.message : issue.code)}`;
    })
    .join(",")
    .slice(0, MAX_DETAIL_CHARS);
}

const invalid = (detail: string): Failure => ({ ...failure("schema_invalid", false), detail });

/** Maps a returned message to validated data, or to a failure. Raw output is never kept. */
export function classifyResponse(
  message: Pick<Message, "stop_reason" | "content">,
): { ok: true; data: InvoiceExtraction } | Failure {
  if (message.stop_reason === "refusal") return failure("refused", false);
  if (message.stop_reason === "max_tokens") return failure("output_truncated", false);
  const block = message.content.find((item) => item.type === "text");
  if (!block || block.type !== "text") return invalid("no_text");
  let raw: unknown;
  try {
    raw = JSON.parse(block.text);
  } catch {
    return invalid("json");
  }
  const parsed = InvoiceExtraction.safeParse(raw);
  if (parsed.success) return { ok: true, data: parsed.data };
  // More lines than the schema takes: the invoice is too long, which is what output_truncated
  // tells the owner (schema_invalid would read as a faulty answer). Zod reports only the length
  // once the cap is exceeded, so the reply is checked again on its first MAX_EXTRACTED_LINES
  // lines: any other fault (header or lines) is still schema_invalid, with its detail.
  const tooLong = parsed.error.issues.every(
    (issue) => issue.code === "too_big" && issue.path.length === 1 && issue.path[0] === "lines",
  );
  if (!tooLong) return invalid(schemaDetail(parsed.error.issues));
  const lines = (raw as { lines: unknown[] }).lines.slice(0, MAX_EXTRACTED_LINES);
  const head = InvoiceExtraction.safeParse({ ...(raw as object), lines });
  return head.success
    ? failure("output_truncated", false)
    : invalid(schemaDetail(head.error.issues));
}

const MAX_REASON_CHARS = 300;

const isRecord = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object";

/** Replaces runs of 40+ base64 characters, which could be a quoted piece of the document. */
const redactBase64 = (text: string): string => text.replace(/[A-Za-z0-9+/=]{40,}/g, "[redacted]");

/** The request id the SDK attached to an error (header), else the one in the error body. */
export function requestIdOf(error: unknown): string | null {
  if (!(error instanceof APIError)) return null;
  if (error.requestID) return error.requestID;
  const fromBody = isRecord(error.error) ? error.error.request_id : null;
  return typeof fromBody === "string" ? fromBody : null;
}

/**
 * Why the API refused a request (HTTP 4xx): the `type` and `message` of its error body. Nothing of
 * the request is read. The message is the API's own text, but it could quote part of the request, and
 * the only invoice content we send is the base64 document: any long base64-like run is redacted before
 * the message is cut to 300 characters. Null for anything else (5xx, network, timeouts).
 */
export function apiErrorReasonOf(
  error: unknown,
): { type: string | null; message: string | null } | null {
  if (!(error instanceof APIError)) return null;
  if (error.status === undefined || error.status < 400 || error.status >= 500) return null;
  const inner = isRecord(error.error) && isRecord(error.error.error) ? error.error.error : null;
  const type = typeof inner?.type === "string" ? inner.type : (error.type ?? null);
  const message = typeof inner?.message === "string" ? inner.message : null;
  return {
    type,
    message: message === null ? null : redactBase64(message).slice(0, MAX_REASON_CHARS),
  };
}
