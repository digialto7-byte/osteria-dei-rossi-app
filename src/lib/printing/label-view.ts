import { t } from "@/lib/i18n";
import { DEFAULT_LOCALE, type Locale } from "@/lib/i18n/locale";
import { formatCalendarDate } from "@/lib/time/format";

/** The decant label of a received lot (GET /api/stock/lots/:id/label). No cost; the expiry and lot code are the supplier's, when known. */
export interface DecantLabel {
  rawLotId: string;
  ingredientId: string;
  ingredientName: string;
  receivedOn: string;
  expiry: string | null;
  supplierLotCode: string | null;
  supplierName: string;
}

/**
 * The lines of a decant label (plan 2026-12-13 §3): the ingredient first (bold on the sheet), then received, use-by, supplier lot and
 * supplier. A missing expiry or lot code prints a dash, so the person sees it was not on the invoice instead of a blank. There is no
 * after-opening use-by: the app does not capture one (left out on purpose, PR body).
 */
export function decantLines(label: DecantLabel, locale: Locale = DEFAULT_LOCALE): string[] {
  const dash = "—";
  return [
    label.ingredientName,
    t("print.decant.received", { date: formatCalendarDate(label.receivedOn, locale) }, locale),
    t(
      "print.decant.expiry",
      { date: label.expiry ? formatCalendarDate(label.expiry, locale) : dash },
      locale,
    ),
    t("print.decant.lot", { code: label.supplierLotCode ?? dash }, locale),
    t("print.decant.supplier", { name: label.supplierName }, locale),
  ];
}

/** The decant label page of a lot (owner, admin, chef: the stock screen's readers). */
export function decantLabelHref(ingredientId: string, rawLotId: string): string {
  return `/magazzino/${encodeURIComponent(ingredientId)}/lotto/${encodeURIComponent(rawLotId)}/etichetta`;
}
