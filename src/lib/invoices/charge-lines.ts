// Words of invoice lines that are charges (transport, deposits, processing, fixed fees), not products. Matched whole,
// case and accents ignored, so «Trasporto (AC)» matches and «Trasportatore» does not.
const CHARGE_PATTERNS: readonly RegExp[] = [
  /\bspese?\b/,
  /\btrasport[oi]\b/,
  /\bcauzion[ei]\b/,
  /\blavorazion[ei]\b/,
  /\bcontribut[oi]\b/,
  /\bimball[oi]\b/,
  /\bimballaggi?o?\b/,
  /\bspedizion[ei]\b/,
  /\bconsegna\b/,
  /\bvuoti\b/,
];

/**
 * Whether an invoice line description looks like a charge (spese trasporto, cauzione, lavorazione, spese fisse,
 * contributo, imballo…). The review pre-selects «Non a magazzino» for such a line; a person confirms it by saving.
 */
export function looksLikeCharge(description: string): boolean {
  const text = description.toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, "");
  return CHARGE_PATTERNS.some((pattern) => pattern.test(text));
}
