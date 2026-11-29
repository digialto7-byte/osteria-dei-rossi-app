/** Each string of a tool result is capped at this many characters (MCP plan §4.1, rule 8). */
export const MAX_STRING = 300;
/** Claude reads about 150,000 characters of a result; a larger reply is refused rather than cut mid-value (plan §2.1). */
export const MAX_RESULT_CHARS = 140_000;

// C0 and C1 controls, and the Unicode format characters that can hide or reorder text (bidi embeddings and isolates, zero-width marks, BOM).
const HIDDEN = /[\u0000-\u001f\u007f-\u009f­؜᠎​-‏‪-‮⁠-⁤⁦-⁯﻿]/g;

/** One string as data: hidden characters removed (a newline or tab becomes a space), at most MAX_STRING characters. */
export function sanitiseString(value: string): string {
  const clean = value.replace(/[\t\n\r]/g, " ").replace(HIDDEN, "");
  return [...clean].slice(0, MAX_STRING).join("");
}

/**
 * The string sanitiser of every tool result (plan §4.1 rule 8, §4.4): every string at any depth, object keys included, goes through sanitiseString;
 * numbers, booleans and null pass; anything else (a function, undefined, a bigint) becomes null. The text stays a JSON value: an "ignore previous
 * instructions" string is returned as a plain value, never promoted to anything else.
 */
export function sanitiseValue(value: unknown): unknown {
  if (typeof value === "string") return sanitiseString(value);
  if (typeof value === "number") return Number.isFinite(value) ? value : null;
  if (typeof value === "boolean" || value === null) return value;
  if (Array.isArray(value)) return value.map(sanitiseValue);
  if (typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [key, inner] of Object.entries(value as Record<string, unknown>)) {
      out[sanitiseString(key)] = sanitiseValue(inner);
    }
    return out;
  }
  return null;
}
