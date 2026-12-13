/**
 * Splits a stored extraction_error into its code and the optional detail after the first colon
 * (`schema_invalid:lines.0.qty=too_small` names which rule of the schema failed).
 */
export function splitExtractionError(value: string): { code: string; detail: string | null } {
  const at = value.indexOf(":");
  if (at <= 0) return { code: value, detail: null };
  const detail = value.slice(at + 1);
  return { code: value.slice(0, at), detail: detail === "" ? null : detail };
}
