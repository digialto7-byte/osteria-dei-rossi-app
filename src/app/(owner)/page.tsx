"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { Fragment, useEffect, type ReactNode } from "react";
import { VENUE_LAYER_DEFAULT } from "@/lib/design/venue-layer";
import { MeProblem } from "@/components/me-problem";
import { useMe } from "@/components/use-me";
import { DashboardTiles } from "@/components/dashboard/dashboard-tiles";
import { HomeAlertsView } from "@/components/home/home-alerts";
import { HOME_PANEL, PanelTitle, SectionLabel } from "@/components/home/home-panel";
import { Icon, type IconName } from "@/components/icons";
import { useDashboard } from "@/components/use-dashboard";
import { useHomeAlerts } from "@/components/use-home-alerts";
import { usePendingRequests } from "@/components/use-pending-requests";
import { useToday } from "@/components/use-today";
import { Badge, Button, ErrorAlert, Heading, LedgerList, LedgerRow, Muted } from "@/components/ui";
import { t } from "@/lib/i18n";
import { hrefEnabled, landingFor } from "@/lib/nav/nav-model";
import {
  allStepsDone,
  badgeFor,
  requestsBadge,
  stepsDoneCount,
  stepStatuses,
  todayActions,
  type TodayAction,
} from "@/lib/nav/today-actions";
import type { TodayCard } from "@/server/today/types";

const ROW_LINK =
  "flex min-h-tap items-center justify-between gap-3 py-2.5 transition-colors hover:bg-sunk";

/** The icon of a «Da fare» row, by where it goes; a list icon for anything new. */
const ACTION_ICONS: Record<string, IconName> = {
  "/fatture": "receipt",
  "/prenotazioni": "calendar",
  "/chiusura": "checkClipboard",
  "/cucina": "flame",
  "/produzione/nuova": "chef",
  "/magazzino/conteggi": "scale",
  "/magazzino?azione=spreco": "trash",
  "/produzione/personale": "users",
};

/** The count of one action from /api/today: a word with the count, or "Niente da fare". Nothing without a payload. */
function ActionBadge({
  action,
  cards,
  requests,
}: {
  action: TodayAction;
  cards: readonly TodayCard[];
  /** The booking requests waiting (QW3), null while unknown. */
  requests: number | null;
}) {
  const badge = action.counts === "requests" ? requestsBadge(requests) : badgeFor(action, cards);
  if (!badge) return null;
  return <Badge tone={badge.tone}>{t(badge.labelKey, { count: badge.count ?? 0 })}</Badge>;
}

/**
 * "Home": the first page of every role but the waiter, who goes straight to the tables. Home redesign (founder 2026-12-03): one card style
 * top to bottom. «Ciao, {name}» with the venue under it; the «Notifiche» box of the open alerts (owner, admin and chef; hidden when
 * none); «Da fare», one list of rows (icon, title, hint, count, →) with no separate primary button; the Andamento tiles (owner and admin);
 * the first steps, collapsed, while set-up is unfinished. «Imposta/Cambia password» and «Esci» are in the ☰ drawer. The user and the venue
 * come from the one cached /api/me read; the choice and order of the rows is src/lib/nav/today-actions.ts. The owner and the admin read ONE
 * request, GET /api/dashboard (counts, first steps and tiles from one snapshot); the chef reads GET /api/today. If a read fails the rows
 * stay and one notice says so. The waiter's redirect renders nothing.
 */
export default function HomePage() {
  const router = useRouter();
  const { status, me, retry } = useMe();
  const role = me?.user.role ?? null;
  const landing = role ? landingFor(role) : "/";
  const manager = role === "owner" || role === "admin";
  const today = useToday(role === "chef");
  const dashboard = useDashboard(manager);
  const requests = usePendingRequests(manager).pending;
  const counts = manager ? dashboard.data?.today : today.data;
  const refreshCounts = manager ? dashboard.retry : today.retry;
  // Founder 2026-12-03: the admin gets the box too (GET /api/alerts answers owner, admin and chef).
  const alerts = useHomeAlerts(manager || role === "chef", refreshCounts);

  useEffect(() => {
    if (landing !== "/") router.replace(landing);
  }, [landing, router]);

  if (status === "loading") {
    return (
      <>
        <Heading>{VENUE_LAYER_DEFAULT.name}</Heading>
        <Muted>{t("home.loading")}</Muted>
      </>
    );
  }
  if (me === null) {
    return (
      <>
        {status !== "signedOut" && <Heading>{VENUE_LAYER_DEFAULT.name}</Heading>}
        <MeProblem status={status} retry={retry} />
      </>
    );
  }
  if (landing !== "/") return null;

  // SP5: an action whose module the venue's plan lacks is not offered (convenience; the API refuses it anyway).
  const actions = todayActions(me.user.role).filter((a) => hrefEnabled(a.href, me.features));
  const cards = counts?.cards ?? [];
  const steps = stepStatuses(me.user.role, counts?.setup ?? null);
  const stepsHidden = allStepsDone(steps);

  // The dashboard is wide on a laptop; the blocks above it keep the phone column's width.
  const Wrapper = manager ? WideLayout : Fragment;
  return (
    <Wrapper>
      <header className="flex flex-col gap-1">
        <Heading>{t("home.greeting", { name: me.user.displayName })}</Heading>
        <p className="text-ink-muted [overflow-wrap:anywhere]">
          <span>{me.tenant.name}</span>
          {" · "}
          <span data-testid="role">{t("home.role", { role: t(`role.${me.user.role}`) })}</span>
        </p>
      </header>
      <HomeAlertsView
        status={alerts.status}
        alerts={alerts.alerts}
        busyId={alerts.busyId}
        error={alerts.error}
        onAcknowledge={(id) => void alerts.acknowledge(id)}
      />
      {(manager ? dashboard : today).status === "error" && (
        <div className="flex flex-col gap-2">
          <ErrorAlert message={t(manager ? "dashboard.error" : "today.error")} />
          <div>
            <Button variant="secondary" onClick={(manager ? dashboard : today).retry}>
              {t("common.retry")}
            </Button>
          </div>
        </div>
      )}
      {actions.length > 0 && (
        <section aria-labelledby="home-todo-title" className={HOME_PANEL}>
          <PanelTitle id="home-todo-title" icon="list">
            {t("home.todo")}
          </PanelTitle>
          <LedgerList>
            {actions.map((action) => (
              <LedgerRow key={action.href}>
                <Link href={action.href} className={ROW_LINK}>
                  <span className="flex min-w-0 items-start gap-3">
                    <Icon
                      name={ACTION_ICONS[action.href] ?? "list"}
                      className="mt-0.5 size-5 text-accent-ink"
                    />
                    <span className="flex min-w-0 flex-col gap-1">
                      <span className="font-bold [overflow-wrap:anywhere]">
                        {t(action.labelKey)}
                      </span>
                      <span className="text-ink-muted">{t(action.hintKey)}</span>
                      <ActionBadge action={action} cards={cards} requests={requests} />
                    </span>
                  </span>
                  <Icon name="arrowRight" className="size-5 text-accent-ink" />
                </Link>
              </LedgerRow>
            ))}
          </LedgerList>
        </section>
      )}
      {manager && dashboard.status === "loading" && <Muted>{t("dashboard.loading")}</Muted>}
      {manager && dashboard.data && (
        <section data-dashboard aria-labelledby="home-trend-title" className="flex flex-col gap-3">
          <SectionLabel id="home-trend-title">{t("dashboard.title")}</SectionLabel>
          <DashboardTiles data={dashboard.data} />
        </section>
      )}
      {steps.length > 0 && !stepsHidden && (
        <details className={HOME_PANEL}>
          <summary className="flex min-h-tap cursor-pointer items-center gap-2 font-bold">
            <Icon name="sparkle" className="size-5 text-accent-ink" />
            {t("today.firstSteps.progress", {
              done: stepsDoneCount(steps),
              total: steps.length,
            })}
          </summary>
          <LedgerList>
            {steps.map((step) => (
              <LedgerRow key={step.href}>
                <Link href={step.href} className={ROW_LINK}>
                  <span>{t(step.labelKey)}</span>
                  <span className="flex items-center gap-2">
                    {step.done !== null && (
                      <Badge tone={step.done ? "success" : "neutral"}>
                        {t(step.done ? "today.step.done" : "today.step.todo")}
                      </Badge>
                    )}
                    <Icon name="arrowRight" className="size-5 text-accent-ink" />
                  </span>
                </Link>
              </LedgerRow>
            ))}
          </LedgerList>
        </details>
      )}
    </Wrapper>
  );
}

/** `data-layout="wide"` widens `main` on a laptop (PageMain); the children keep the page's vertical rhythm. */
function WideLayout({ children }: { children: ReactNode }) {
  return (
    <div data-layout="wide" className="flex flex-col gap-6 lg:[&>:not([data-dashboard])]:max-w-md">
      {children}
    </div>
  );
}
