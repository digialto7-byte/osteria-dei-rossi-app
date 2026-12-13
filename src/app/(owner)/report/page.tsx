"use client";

import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { Suspense, useCallback, useEffect, useRef, useState } from "react";
import { CsvLink } from "@/components/csv-link";
import { ErrorAlert, Heading, Muted, linkClass } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { csvHrefForEndpoint } from "@/lib/exports/export-links";
import { latestOnly } from "@/lib/api/latest";
import { t } from "@/lib/i18n";
import { emptyText } from "@/lib/reports/report-view";
import type { DiscardsOutput } from "@/server/push/output";
import type {
  AvtOutput,
  ItemsOutput,
  ItemsReply,
  KpiReport,
  KpiReportReply,
  UnmappedOutput,
} from "@/server/reports/output";
import type { ServicesReport } from "@/server/services/output";
import { AvtPanel, type AvtState } from "./avt-panel";
import { DiscardsPanel } from "./discards-panel";
import { ItemsPanel } from "./items-panel";
import { KpiPanel } from "./kpi-panel";
import {
  PERIODI,
  PeriodPanel,
  PeriodPicker,
  type Periodo,
  type PeriodState,
} from "./period-picker";
import { ServicesPanel } from "./services-panel";
import { UnmappedPanel } from "./unmapped-panel";

const FORBIDDEN = 403;
const NOT_FOUND = 404;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const VISTE = ["andamento", "piatti", "scostamenti", "non-mappati", "scarti"] as const;
type Vista = (typeof VISTE)[number];
const VISTA_LABEL = {
  andamento: "report.view.trend",
  piatti: "report.view.items",
  scostamenti: "report.view.variance",
  "non-mappati": "report.view.unmapped",
  scarti: "report.view.discards",
} as const;
const PERIOD_PARAM: Record<Periodo, string> = {
  giorno: "day",
  settimana: "week",
  mese: "month",
  periodo: "custom",
};

interface Params {
  vista: Vista;
  period: PeriodState;
  inventario: string | null;
}

const date = (value: string | null) => (value && DATE.test(value) ? value : null);

function readParams(search: URLSearchParams): Params {
  const vista = VISTE.find((v) => v === search.get("vista")) ?? "andamento";
  // A custom range stays "periodo" while it is incomplete, so its two date fields show; endpoint() fetches nothing until both ends are valid.
  const periodo = PERIODI.find((p) => p === search.get("periodo")) ?? "giorno";
  const dal = date(search.get("dal"));
  const al = date(search.get("al"));
  const inventario = search.get("inventario");
  return {
    vista,
    period: { periodo, data: date(search.get("data")), dal, al },
    inventario: inventario && UUID.test(inventario) ? inventario : null,
  };
}

/** A complete custom range whose start is after its end: nothing is fetched, and the page says why (the server's range_invalid text). */
function rangeInvalid({ vista, period }: Params): boolean {
  return (
    (vista === "andamento" || vista === "piatti") &&
    period.periodo === "periodo" &&
    period.dal !== null &&
    period.al !== null &&
    period.dal > period.al
  );
}

/** The one endpoint a view reads, with its query; null while a custom range lacks an end or ends before it starts (nothing to fetch yet). */
function endpoint(params: Params): string | null {
  const { vista, period } = params;
  if (vista === "scostamenti") {
    return params.inventario ? `/api/reports/avt?count=${params.inventario}` : "/api/reports/avt";
  }
  if (vista === "scarti") {
    return period.data
      ? `/api/reports/discards-vs-push?week=${period.data}`
      : "/api/reports/discards-vs-push";
  }
  if (vista === "non-mappati") {
    return period.data
      ? `/api/reports/unmapped-items?week=${period.data}`
      : "/api/reports/unmapped-items";
  }
  if (period.periodo === "periodo" && !(period.dal && period.al && period.dal <= period.al)) {
    return null;
  }
  const base = vista === "andamento" ? "/api/reports/kpis" : "/api/reports/items";
  const query = [`period=${PERIOD_PARAM[period.periodo]}`];
  if (period.periodo === "periodo") query.push(`from=${period.dal}`, `to=${period.al}`);
  else if (period.data) query.push(`date=${period.data}`);
  return `${base}?${query.join("&")}`;
}

type Loaded =
  | { kind: "kpis"; data: KpiReport }
  | { kind: "items"; data: ItemsOutput }
  | { kind: "avt"; data: AvtOutput | null; state: AvtState }
  | { kind: "unmapped"; data: UnmappedOutput }
  | { kind: "discards"; data: DiscardsOutput };

function ReportScreen({
  params,
  businessDate,
  onBusinessDate,
}: {
  params: Params;
  /** The period picker's last day: the venue's business date from the last KPI or items reply (see ReportRoute). */
  businessDate: string | null;
  onBusinessDate: (day: string) => void;
}) {
  const router = useRouter();
  const [loaded, setLoaded] = useState<Loaded | null>(null);
  const [forbidden, setForbidden] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [services, setServices] = useState<ServicesReport | null>(null);
  const [servicesError, setServicesError] = useState<string | null>(null);
  const start = useRef(latestOnly()).current;
  const startServices = useRef(latestOnly()).current;
  const path = endpoint(params);
  // M25c: Andamento also shows the same period split by service: the same query on /api/reports/services (and on its CSV).
  const servicesPath =
    params.vista === "andamento" && path !== null
      ? path.replace("/api/reports/kpis", "/api/reports/services")
      : null;
  const csvHref = path === null ? null : csvHrefForEndpoint(path);
  const { vista } = params;

  const load = useCallback(async () => {
    if (path === null) return;
    const isNewest = start();
    const result = await apiJson<unknown>(path);
    if (!isNewest()) return;
    if (result.ok) {
      setError(null);
      switch (vista) {
        case "andamento": {
          const reply = result.data as KpiReportReply;
          onBusinessDate(reply.businessDate);
          return setLoaded({ kind: "kpis", data: reply });
        }
        case "piatti": {
          const reply = result.data as ItemsReply;
          onBusinessDate(reply.businessDate);
          return setLoaded({ kind: "items", data: reply });
        }
        case "scostamenti":
          return setLoaded({ kind: "avt", data: result.data as AvtOutput, state: "ok" });
        case "non-mappati":
          return setLoaded({ kind: "unmapped", data: result.data as UnmappedOutput });
        case "scarti":
          return setLoaded({ kind: "discards", data: result.data as DiscardsOutput });
      }
    }
    if (result.status === FORBIDDEN) return setForbidden(true);
    // The variance view reads "no monthly count yet" (404) and "no earlier count" (422) as what is missing, not as a failure.
    if (vista === "scostamenti" && result.status === NOT_FOUND && !params.inventario) {
      return setLoaded({ kind: "avt", data: null, state: "noCount" });
    }
    if (vista === "scostamenti" && result.error.code === "avt_no_opening_count") {
      return setLoaded({ kind: "avt", data: null, state: "noOpening" });
    }
    setError(result.error.message);
  }, [path, vista, params.inventario, start, onBusinessDate]);

  useEffect(() => {
    // Reading the report when the address changes is the effect's job here.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    void load();
  }, [load]);

  const loadServices = useCallback(async () => {
    if (servicesPath === null) return;
    const isNewest = startServices();
    const result = await apiJson<ServicesReport>(servicesPath);
    if (!isNewest()) return;
    if (result.ok) {
      setServicesError(null);
      return setServices(result.data);
    }
    // A refusal for the role is the KPI read's to show; the panel only says what went wrong with its own read.
    if (result.status !== FORBIDDEN) setServicesError(result.error.message);
  }, [servicesPath, startServices]);

  useEffect(() => {
    // Reading the split when the address changes is the effect's job here.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    void loadServices();
  }, [loadServices]);

  const go = (search: Record<string, string | null>) => {
    const query = Object.entries<string | null>({ vista, ...search })
      .filter((entry): entry is [string, string] => entry[1] !== null)
      .map(([key, value]) => `${key}=${value}`)
      .join("&");
    router.push(`/report?${query}`);
  };
  const changePeriod = (next: Partial<PeriodState> & { periodo: Periodo }) =>
    go({
      periodo: next.periodo,
      data: next.data ?? null,
      dal: next.dal ?? null,
      al: next.al ?? null,
    });

  if (forbidden) {
    return (
      <>
        <Heading>{t("report.heading")}</Heading>
        <ErrorAlert message={emptyText("reserved")} />
      </>
    );
  }
  const withPeriod = vista === "andamento" || vista === "piatti";
  const content = (
    <>
      <ErrorAlert
        message={error ?? (rangeInvalid(params) ? t("reportError.range_invalid") : null)}
      />
      {path !== null && loaded === null && error === null ? (
        <Muted>{t("report.loading")}</Muted>
      ) : null}
      {csvHref !== null && loaded !== null && !(loaded.kind === "avt" && loaded.data === null) ? (
        // The CSV of the table on screen: the query of the JSON request just made (M24, ADR-027).
        <CsvLink href={csvHref} />
      ) : null}
      {loaded?.kind === "kpis" ? <KpiPanel report={loaded.data} /> : null}
      {loaded?.kind === "kpis" && servicesPath !== null ? (
        services ? (
          <ServicesPanel
            report={services}
            // The CSV of the table on screen: the query of the JSON request just made, on the services export (M24, ADR-027).
            csvHref={csvHrefForEndpoint(servicesPath)}
          />
        ) : (
          <ErrorAlert message={servicesError} />
        )
      ) : null}
      {loaded?.kind === "items" ? <ItemsPanel items={loaded.data} /> : null}
      {loaded?.kind === "avt" ? (
        <AvtPanel
          avt={loaded.data}
          state={loaded.state}
          onPick={(id) => router.push(`/report?vista=scostamenti&inventario=${id}`)}
        />
      ) : null}
      {loaded?.kind === "discards" ? (
        <DiscardsPanel
          data={loaded.data}
          onWeek={(day) => router.push(`/report?vista=scarti&data=${day}`)}
        />
      ) : null}
      {loaded?.kind === "unmapped" ? (
        <UnmappedPanel
          data={loaded.data}
          onWeek={(day) => router.push(`/report?vista=non-mappati&data=${day}`)}
        />
      ) : null}
    </>
  );
  return (
    <>
      <Heading>{t("report.heading")}</Heading>
      <div className="flex flex-wrap items-center gap-x-4 gap-y-1">
        <nav aria-label={t("report.view.label")} className="flex flex-wrap gap-x-4 gap-y-1">
          {VISTE.map((view) => (
            <Link
              key={view}
              href={`/report?vista=${view}`}
              aria-current={view === vista ? "page" : undefined}
              className={`${linkClass} ${view === vista ? "font-bold" : ""}`}
            >
              {t(VISTA_LABEL[view])}
            </Link>
          ))}
        </nav>
        <Link href="/report/mese" className={linkClass}>
          {t("pack.link")}
        </Link>
        <Link href="/report/spesa" className={linkClass}>
          {t("monthlySpend.title")}
        </Link>
      </div>
      {withPeriod ? (
        <PeriodPicker state={params.period} lastDay={businessDate} onChange={changePeriod} />
      ) : null}
      {withPeriod ? <PeriodPanel periodo={params.period.periodo}>{content}</PeriodPanel> : content}
    </>
  );
}

function ReportRoute() {
  const search = useSearchParams();
  // The venue's business date outlives the screen: a new period keeps the last day it was given while its own read is on the way, and a
  // refused read (e.g. date_in_future) does not lift the limit.
  const [businessDate, setBusinessDate] = useState<string | null>(null);
  // A new address is a new screen: the key resets the loaded data and the error.
  return (
    <ReportScreen
      key={search.toString()}
      params={readParams(search)}
      businessDate={businessDate}
      onBusinessDate={setBusinessDate}
    />
  );
}

export default function ReportPage() {
  return (
    <Suspense fallback={<Muted>{t("common.loading")}</Muted>}>
      <ReportRoute />
    </Suspense>
  );
}
