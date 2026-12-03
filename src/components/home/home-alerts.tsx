import Link from "next/link";
import { AlertRow } from "@/app/(owner)/avvisi/alert-row";
import { ErrorAlert, LedgerList, SubHeading, linkClass } from "@/components/ui";
import type { HomeAlertsState } from "@/components/use-home-alerts";
import { t } from "@/lib/i18n";

/**
 * The «Notifiche» box at the top of Home for the owner and the chef (founder 2026-12-03): the open alerts the role may see, at most
 * HOME_ALERT_LIMIT, each rendered like /avvisi (its "Apri" link goes to the target, "Ho visto" acknowledges), and «Vedi tutte» to /avvisi.
 * With no open alert (or while loading) nothing renders: no heading, no empty state. A failed read shows the one error line. A pure view: the page owns the
 * reads, and the API already leaves out what the role must not see (the waiter never gets cost-bearing alerts).
 */
export function HomeAlertsView({
  status,
  alerts,
  busyId,
  error,
  onAcknowledge,
}: Pick<HomeAlertsState, "status" | "alerts" | "busyId" | "error"> & {
  onAcknowledge: (id: string) => void;
}) {
  // A failed read is not "no alerts": the box says so (and still links to /avvisi) instead of vanishing.
  const failed = status === "error";
  if (!failed && (status !== "ok" || alerts.length === 0)) return null;
  return (
    <section aria-labelledby="home-alerts-title" className="flex flex-col gap-3">
      <SubHeading id="home-alerts-title">{t("home.notifications")}</SubHeading>
      <ErrorAlert message={error} />
      <LedgerList>
        {alerts.map((alert) => (
          <AlertRow
            key={alert.id}
            alert={alert}
            busy={busyId === alert.id}
            onAcknowledge={onAcknowledge}
          />
        ))}
      </LedgerList>
      <div>
        <Link href="/avvisi" className={linkClass}>
          {t("home.notifications.all")}
        </Link>
      </div>
    </section>
  );
}
