import { t } from "@/lib/i18n";
import type { EntitlementFeature, EntitlementObservation } from "@/lib/platform/api";
import { VENUE_TIME_ZONE } from "@/lib/time/format";
import { addDays, venueDate } from "@/lib/time/venue-date";
import { formatActivityDay, formatLongDay } from "./console-dates";

// SP5 PR 3 (docs/plans/2026-12-03-sp5-entitlements.md §5): the wording of the console's «Funzionalità» section. Pure; the screen only renders it.

/** "attiva · nel piano", "spenta · fuori dal piano", "sempre attiva", then the live exception when there is one. */
export function featureLine(feature: EntitlementFeature): string {
  if (!feature.switchable) return t("console.ent.state.always");
  const parts = [
    t(feature.enabled ? "console.ent.state.on" : "console.ent.state.off"),
    t(feature.inPlan ? "console.ent.state.inPlan" : "console.ent.state.notInPlan"),
  ];
  const o = feature.override;
  if (o !== null) {
    let line = t("console.ent.override.line", {
      state: t(o.enabled ? "console.ent.state.on" : "console.ent.state.off"),
      reason: o.reasonCode,
    });
    // The expiry is the first instant after the last day, so the day shown is the one before it in Rome.
    if (o.expiresAt !== null)
      line += `, ${t("console.ent.override.until", { day: formatLongDay(lastDayOf(o.expiresAt)) })}`;
    parts.push(line);
  }
  return parts.join(" · ");
}

/** "oggi · stock · api/stock · 3 volte". */
export function observationLine(row: EntitlementObservation, today: string): string {
  return t("console.ent.obs.row", {
    day: formatActivityDay(row.day, today),
    feature: row.featureKey,
    entry: row.entry,
    hits: String(row.hits),
  });
}

/** The Europe/Rome day before the one an instant falls in (the last day an expiry at a Rome midnight still covers). */
function lastDayOf(expiresAt: string): string {
  return venueDate(new Date(new Date(expiresAt).getTime() - 1), VENUE_TIME_ZONE);
}

/**
 * The expiry for "valid through `day`" (a YYYY-MM-DD in Europe/Rome): the instant of the next Rome midnight, as UTC ISO. Rome is UTC+1 or UTC+2,
 * so the midnight is the one of the two candidates whose Rome day is the next day while a millisecond earlier is still `day`.
 */
export function expiryAfterDay(day: string): string {
  const next = addDays(day, 1);
  const [y, m, d] = next.split("-").map(Number) as [number, number, number];
  for (const hours of [1, 2]) {
    const instant = Date.UTC(y, m - 1, d) - hours * 3_600_000;
    if (
      venueDate(new Date(instant), VENUE_TIME_ZONE) === next &&
      venueDate(new Date(instant - 1), VENUE_TIME_ZONE) === day
    )
      return new Date(instant).toISOString();
  }
  throw new RangeError("expiryAfterDay: no Rome midnight found");
}
