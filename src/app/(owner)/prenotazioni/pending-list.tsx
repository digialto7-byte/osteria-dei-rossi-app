import { InfoTip } from "@/components/info-tip";
import { Button } from "@/components/ui";
import { t } from "@/lib/i18n";
import { dayHeading, sourceWord, waitingWord } from "@/lib/reservations/day-view";
import type { ReservationAction } from "@/server/reservations/constants";
import type { PendingRequestRow } from "@/server/reservations/output";
import { ReservationRow } from "./reservation-row";

/**
 * «Da confermare» (founder 2026-12-07): every request still to answer, on every future date, above the day picker. Shown only when there is one. Each row is the day's own
 * ReservationRow, so its buttons are exactly the `actions` the database listed (Accetta, Rifiuta, ...) and they go through the page's own handlers; the date button
 * jumps the day view to that day.
 */
export function PendingList({
  rows,
  now,
  busyId,
  errors,
  onAction,
  onGoToDay,
}: {
  rows: readonly PendingRequestRow[];
  now: Date;
  busyId: string | null;
  errors: Record<string, string>;
  onAction: (row: PendingRequestRow, action: ReservationAction) => void;
  onGoToDay: (date: string) => void;
}) {
  if (rows.length === 0) return null;
  return (
    <section
      id="da-confermare"
      aria-labelledby="da-confermare-title"
      className="flex flex-col gap-3"
    >
      <div className="flex items-center gap-2">
        <h2 id="da-confermare-title" className="text-lg font-bold">
          {t("reservations.pending.title")} · {rows.length}
        </h2>
        <InfoTip>{t("reservations.pending.hint")}</InfoTip>
      </div>
      {rows.map((row) => {
        const source = sourceWord(row.source);
        return (
          <div key={row.id} data-pending-id={row.id} className="flex flex-col gap-2">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <Button
                variant="secondary"
                aria-label={`${t("reservations.pending.goToDay")} ${dayHeading(row.businessDate)}`}
                onClick={() => onGoToDay(row.businessDate)}
              >
                {dayHeading(row.businessDate)}
              </Button>
              <p className="text-sm text-ink-muted">
                {[source, waitingWord(row.createdAt, now)].filter(Boolean).join(" · ")}
              </p>
            </div>
            <ReservationRow
              row={row}
              busy={busyId === row.id}
              error={errors[row.id] ?? null}
              onAction={(action) => onAction(row, action)}
            />
          </div>
        );
      })}
    </section>
  );
}
