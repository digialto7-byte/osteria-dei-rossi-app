"use client";

import Link from "next/link";
import { useSearchParams } from "next/navigation";
import { Suspense, useCallback, useEffect, useRef, useState } from "react";
import { useDeviceContrast } from "@/components/contrast-toggle";
import { GuardedLink, useLeaveGuard } from "@/components/nav/leave-guard";
import { SegmentedControl } from "@/components/segmented-control";
import { OfflineBanner } from "@/components/sync/offline-banner";
import { SyncNotices } from "@/components/sync/sync-notices";
import { ErrorAlert, Heading, linkClass, Muted, warningNoteClass } from "@/components/ui";
import { useHydrated } from "@/components/use-hydrated";
import { useMe } from "@/components/use-me";
import { useOnline } from "@/components/use-online";
import { apiJson, detailObject } from "@/lib/api/client";
import { latestOnly } from "@/lib/api/latest";
import { splitErrorText } from "@/lib/bill/bill-view";
import {
  closeBlock,
  closeBodyFrom,
  closeOptions,
  EMPTY_CLOSE_FORM,
  queuedCount,
  withDefaultReceipt,
  type CloseForm,
} from "@/lib/bill/close-form";
import { initialSplitForm, splitBodyFrom, type SplitForm } from "@/lib/bill/split-form";
import { t } from "@/lib/i18n";
import { unsentGroups } from "@/lib/orders/fire-view";
import { newLineId } from "@/lib/orders/line-form";
import { courseCounts, shownPrice, tabLabel } from "@/lib/orders/order-view";
import { sessionHeaderOf } from "@/lib/orders/session-header";
import { noticesFor, overwrittenNotices } from "@/lib/sync/notices";
import { overlayOrder } from "@/lib/sync/overlay";
import { comandaSessionId, comandaTab, type ComandaTab } from "@/lib/tables/comanda-url";
import { readCovering, unreadOutcomes } from "@/lib/sync/settled";
import { markNoticesSeen, markRead, queue, unreadOpIds, useSyncView } from "@/pwa/use-outbox";
import { MAX_SPLIT_PARTS, MIN_SPLIT_PARTS } from "@/server/bill/constants";
import { splitInvalidDetails, type BillOutput, type CloseOutput } from "@/server/bill/output";
import type { ServiceMenu, ServiceMenuItem } from "@/server/menu/output";
import { COURSES, ORDER_REFRESH_MS, type Course, type VoidReason } from "@/server/orders/constants";
import type { OrderLine, OrderView } from "@/server/orders/output";
import { BillSheet } from "./bill-sheet";
import { CloseSheet } from "./close-sheet";
import { LeaveSheet } from "./leave-sheet";
import { LineEditor, type LineChanges } from "./line-editor";
import { MenuSection } from "./menu-section";
import { OrderSheet } from "./order-sheet";
import { PinnedStrip } from "./pinned-strip";
import { SplitPanel, type SplitMode } from "./split-panel";
import { TableHeader } from "./table-header";
import { WeightSheet } from "./weight-sheet";
import { VoidDialog } from "./void-dialog";
import { ComandaPrintJob } from "@/components/print/comanda-print-job";
import { nextComandaJobId } from "@/components/print/comanda-job-id";
import { useComandaAutoPrint } from "@/components/print/use-comanda-autoprint";
import { usePrintSettings } from "@/components/print/use-print-settings";

const FORBIDDEN = 403;
const NETWORK = 0;

/**
 * The order of one table ("Comanda") for owner, admin and waiter. The menu and the order are READ from /api/menu and
 * /api/table-sessions/:id/lines (the service worker answers from its copy when there is no connection) every 15 seconds while the
 * page is visible. Every WRITE is a queued operation (M20): a tap on a dish, an edit, "Rimuovi", "Invia", "Storna" go into the
 * outbox and the replay sends them, in order, as soon as there is a connection. The sheet shows the server's lines with this
 * session's queued operations applied on top, each marked "In coda" until the server has them. What the server decided later
 * (a colleague's change, a dish that ran out, a fired line) comes back as a notice. Nothing here prices a line or computes stock.
 * The chef gets one notice.
 */
function OrderScreen({
  sessionId,
  initialTab,
}: {
  sessionId: string;
  initialTab: ComandaTab | null;
}) {
  const sync = useSyncView();
  const online = useOnline();
  // Comanda printing (PR 2, ADR-052): the venue's switch and scale; the print job after a send of this tab, or a «Ristampa».
  const printSettings = usePrintSettings();
  const comandaPrint = useComandaAutoPrint(
    printSettings.settings?.comandaPrint ?? false,
    sync.outcomes,
  );
  const { me, status: meStatus } = useMe();
  const closeChoices = closeOptions(me);
  // The document the close sheet preselects: the tenant's first, or none (no settings, or an empty list). Read inline: passing `me` or
  // closeChoices to a helper here makes the React Compiler skip this component (preserve-manual-memoization).
  const defaultReceipt = me?.settings.receiptTypes[0] ?? null;
  const [menu, setMenu] = useState<ServiceMenu | null>(null);
  const [view, setView] = useState<OrderView | null>(null);
  // The settled operations the view on the screen already has (their kept effects are not drawn over it again).
  const [covered, setCovered] = useState<readonly string[]>([]);
  const [cachedAt, setCachedAt] = useState<string | null>(null);
  const [readFailedOffline, setReadFailedOffline] = useState(false);
  const [course, setCourse] = useState<Course>(COURSES[0]);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [voidingId, setVoidingId] = useState<string | null>(null);
  // The dish whose weight is being asked (a dish sold by weight opens the weight sheet instead of adding at once).
  const [weighing, setWeighing] = useState<ServiceMenuItem | null>(null);
  const [forbidden, setForbidden] = useState(false);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  // QW12: an exit tapped with dishes not sent waits here (the exit itself) while the leave sheet is open.
  const [leaving, setLeaving] = useState<(() => void) | null>(null);
  // A send from the leave sheet: in flight (a double tap queues once) and failed (said inside the sheet, where the person is looking).
  const [leaveBusy, setLeaveBusy] = useState(false);
  const [leaveError, setLeaveError] = useState<string | null>(null);
  const leaveSending = useRef(false);
  const sendingRef = useRef(false);
  const [sending, setSending] = useState(false);
  // The exit still waiting, read after a send from the sheet: a "Resta al tavolo" or "Esci comunque" tapped meanwhile wins.
  const leavingNow = useRef(leaving);
  useEffect(() => {
    leavingNow.current = leaving;
  }, [leaving]);
  const startMenu = useRef(latestOnly()).current;
  const startView = useRef(latestOnly()).current;
  // The bill tab (M21): the bill, the split and the close sheet. Every figure is read from /api; nothing is computed here.
  const [tab, setTab] = useState<ComandaTab | null>(initialTab);
  const [bill, setBill] = useState<BillOutput | null>(null);
  const [billError, setBillError] = useState<string | null>(null);
  const [billOffline, setBillOffline] = useState(false);
  const [splitOpen, setSplitOpen] = useState(false);
  const [splitMode, setSplitMode] = useState<SplitMode>("covers");
  const [parts, setParts] = useState<number | null>(null);
  const [form, setForm] = useState<SplitForm | null>(null);
  // The split by dishes with the token of the bill it was computed on: a bill that moved on makes it stale (never shown as current).
  const [itemsSplit, setItemsSplit] = useState<{
    token: string;
    split: BillOutput["split"];
  } | null>(null);
  const [splitBusy, setSplitBusy] = useState(false);
  const [splitError, setSplitError] = useState<string | null>(null);
  const [closeOpen, setCloseOpen] = useState(false);
  // What the waiter saw when the close sheet opened (or last confirmed): a poll never swaps it silently.
  const [seen, setSeen] = useState<{ token: string; total: number } | null>(null);
  const [closeForm, setCloseForm] = useState<CloseForm>(EMPTY_CLOSE_FORM);
  const [closeBusy, setCloseBusy] = useState(false);
  const [closeError, setCloseError] = useState<string | null>(null);
  const startBill = useRef(latestOnly()).current;

  const loadMenu = useCallback(async () => {
    const isNewest = startMenu();
    const result = await apiJson<ServiceMenu>("/api/menu");
    if (!isNewest()) return;
    if (result.ok) return setMenu(result.data);
    if (result.status === FORBIDDEN) return setForbidden(true);
    setLoadError(result.error.message);
  }, [startMenu]);

  const loadView = useCallback(async () => {
    const isNewest = startView();
    const { result, covered: settled } = await readCovering(
      () => apiJson<OrderView>(`/api/table-sessions/${sessionId}/lines`),
      () => unreadOpIds(sessionId),
    );
    if (!isNewest()) return;
    if (result.ok) {
      setLoadError(null);
      setReadFailedOffline(false);
      setCachedAt(result.cachedAt ?? null);
      setView(result.data);
      if (settled !== null) {
        setCovered(settled);
        // A failed write only keeps them for the next read; `covered` already holds them off the screen.
        void markRead(settled).catch(() => undefined);
      }
      return;
    }
    if (result.status === FORBIDDEN) return setForbidden(true);
    setReadFailedOffline(result.status === NETWORK);
    setLoadError(result.error.message);
  }, [sessionId, startView]);

  useEffect(() => {
    // Loading the menu and the order when the page opens is the effect's job here.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    void loadMenu();
    void loadView();
    const refresh = () => {
      if (document.hidden) return;
      void loadMenu();
      void loadView();
    };
    const timer = setInterval(refresh, ORDER_REFRESH_MS);
    document.addEventListener("visibilitychange", refresh);
    return () => {
      clearInterval(timer);
      document.removeEventListener("visibilitychange", refresh);
    };
  }, [loadMenu, loadView]);

  const unread = unreadOutcomes(sync.outcomes, sessionId, covered);
  const overlaid = overlayOrder(view, sync.ops, sessionId, unread);
  const covers = overlaid?.session.covers ?? MIN_SPLIT_PARTS;
  // A closed table opens on its bill; a person's own choice (or ?vista=conto) wins.
  const activeTab: ComandaTab = tab ?? (overlaid?.session.closed ? "bill" : "order");
  const defaultParts = Math.min(MAX_SPLIT_PARTS, Math.max(MIN_SPLIT_PARTS, covers));
  const shownParts = parts ?? defaultParts;
  // While the split by covers is open the bill is read with ?parts=n, so the parts come back with the same token.
  const wantedParts =
    activeTab === "bill" && splitOpen && splitMode === "covers" ? shownParts : undefined;

  const loadBill = useCallback(
    async (partsWanted?: number) => {
      const isNewest = startBill();
      const query = partsWanted === undefined ? "" : `?parts=${partsWanted}`;
      const result = await apiJson<BillOutput>(`/api/table-sessions/${sessionId}/bill${query}`);
      if (!isNewest()) return;
      if (result.ok) {
        setBill(result.data);
        setBillError(null);
        return setBillOffline(false);
      }
      if (result.status === FORBIDDEN) return setForbidden(true);
      if (result.status === NETWORK) return setBillOffline(true);
      setBillError(result.error.message);
    },
    [sessionId, startBill],
  );

  useEffect(() => {
    if (activeTab !== "bill") return;
    // Reading the bill when its tab opens (and when the parts change) is the effect's job here.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    void loadBill(wantedParts);
    const timer = setInterval(() => {
      if (!document.hidden) void loadBill(wantedParts);
    }, ORDER_REFRESH_MS);
    return () => clearInterval(timer);
  }, [activeTab, wantedParts, loadBill]);

  // When operations leave the outbox the server has them: read the order (and the bill, if it is shown) at once instead of waiting for
  // the next tick. The same when kept effects appear that no read covers yet (the queue opened after the first read, or one operation
  // was queued as another settled).
  const waiting = sync.ops.length;
  const lastWaiting = useRef(waiting);
  const unreadCount = unread.length;
  const lastUnread = useRef(unreadCount);
  useEffect(() => {
    const appeared = unreadCount > lastUnread.current;
    lastUnread.current = unreadCount;
    if (waiting < lastWaiting.current || appeared) {
      void loadView();
      // Reading the bill after the queue emptied is the effect's job here, as for the order above.
      // eslint-disable-next-line react-hooks/set-state-in-effect
      if (activeTab === "bill") void loadBill(wantedParts);
    }
    lastWaiting.current = waiting;
  }, [waiting, unreadCount, loadView, loadBill, activeTab, wantedParts]);

  // A change to the table itself (covers, "Conto richiesto"): the PATCH, then one read of the order. The answer is the refusal's words
  // or null; the header says them next to what failed.
  const updateSession = useCallback(
    async (body: object): Promise<string | null> => {
      const result = await apiJson(`/api/table-sessions/${sessionId}`, { method: "PATCH", body });
      if (!result.ok) return result.error.message;
      await loadView();
      return null;
    },
    [sessionId, loadView],
  );

  const tableName = overlaid?.session.tableName ?? "";
  const lines = overlaid?.lines ?? [];
  const leaveGroups = unsentGroups(lines);
  const hasUnsent = leaveGroups.length > 0;

  // QW12: with dishes ready to go and not sent, the in-app exits ask first (the leave sheet). The browser's back gesture is not touched.
  // Never intercept an exit unless the sheet can be shown: only the full view (not the forbidden, loading or failed screens) renders it.
  const canAsk = hasUnsent && !forbidden && overlaid !== null && menu !== null;
  const guard = useCallback((go: () => void) => {
    setLeaveError(null);
    setLeaving(() => go);
    return true;
  }, []);
  useLeaveGuard(canAsk ? guard : null);
  // Whatever emptied the unsent list while the sheet was open (a colleague, a replay), or took the full view away: no stale exit
  // waits to pop up later.
  useEffect(() => {
    // Dropping a waiting exit that no longer has anything to ask about is the effect's job here.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    if (!canAsk) setLeaving(null);
  }, [canAsk]);

  /** Runs one queue call; a failure (nobody signed in, storage refused) is said in words, never swallowed. */
  async function queued(action: () => Promise<unknown>) {
    setError(null);
    try {
      await action();
    } catch {
      setError(t("common.genericError"));
    }
  }

  function add(item: ServiceMenuItem) {
    if (item.priceUnit === "etto") return setWeighing(item);
    void queued(() =>
      queue.queueAdd({
        sessionId,
        tableName,
        lineId: newLineId(),
        item: { id: item.id, name: item.name, unitPrice: shownPrice(item) },
        course,
      }),
    );
  }

  /** "Aggiungi" in the weight sheet: one add with the grams and the menu's price per 100 g (the line price is the server's). */
  function addWeighed(item: ServiceMenuItem, weightG: number) {
    setWeighing(null);
    void queued(() =>
      queue.queueAdd({
        sessionId,
        tableName,
        lineId: newLineId(),
        item: { id: item.id, name: item.name, pricePer100g: shownPrice(item) },
        course,
        weightG,
      }),
    );
  }

  function change(line: OrderLine, changes: LineChanges) {
    void queued(() => queue.queueEdit({ sessionId, tableName, line, changes }));
  }

  /** "Rimuovi": a line still in the outbox is thrown away; one the server has is removed by a queued operation. */
  function remove(line: OrderLine) {
    setEditingId(null);
    void queued(() => queue.removeLine({ sessionId, tableName, line }));
  }

  /** "Scarta" on a queued add (ADR-017, outbox form): never sent, it just goes; already tried, a removal is queued after it. */
  function discard(lineId: string) {
    const line = lines.find((l) => l.id === lineId);
    if (line) void queued(() => queue.discardQueuedAdd({ sessionId, tableName, line }));
  }

  /**
   * "Invia" (the bar's and the sheet's): queues the named lines for the kitchen, in order after whatever they depend on. The lines say
   * "In coda per la cucina". One send at a time: a second tap while one is being queued does nothing; a failure is said.
   */
  async function sendLines(ids: string[]) {
    if (sendingRef.current) return;
    sendingRef.current = true;
    setSending(true);
    try {
      await queued(async () => {
        const ops = await queue.queueFire({ sessionId, tableName, lineIds: ids });
        comandaPrint.remember(
          ops.map((op) => op.opId),
          ids,
        );
      });
    } finally {
      sendingRef.current = false;
      setSending(false);
    }
  }

  /**
   * "Invia <portata> · n" in the leave sheet: queues that course's fire like the sheet's own button. When nothing else is left
   * unsent the exit goes ahead; otherwise the sheet stays with the rest. A queueing failure is said, and the person stays.
   */
  async function sendFromLeave(ids: string[]) {
    if (leaveSending.current) return;
    leaveSending.current = true;
    setLeaveBusy(true);
    setLeaveError(null);
    const go = leaving;
    try {
      const ops = await queue.queueFire({ sessionId, tableName, lineIds: ids });
      comandaPrint.remember(
        ops.map((op) => op.opId),
        ids,
      );
    } catch {
      setLeaveError(t("common.genericError"));
      return;
    } finally {
      leaveSending.current = false;
      setLeaveBusy(false);
    }
    const rest = leaveGroups.filter((group) => !group.ids.every((id) => ids.includes(id)));
    if (rest.length === 0 && go && leavingNow.current === go) {
      setLeaving(null);
      go();
    }
  }

  /** "Storna piatto" on a sent line: a coded reason; the line stays on the sheet and says "Storno in coda". */
  function voidSent(line: OrderLine, reason: VoidReason) {
    setVoidingId(null);
    void queued(() => queue.queueVoid({ sessionId, tableName, line, reason }));
  }

  const splitForm = form ?? initialSplitForm(covers);

  /** "Calcola": the split by dishes is computed by the server from the ids the waiter assigned. */
  async function calculateSplit() {
    setSplitBusy(true);
    setSplitError(null);
    // Latest-only, like the poll: a bill read that started after this request is newer than this answer and is not overwritten by it.
    const isNewest = startBill();
    const result = await apiJson<BillOutput>(`/api/table-sessions/${sessionId}/bill/split`, {
      method: "POST",
      body: splitBodyFrom(splitForm),
    });
    setSplitBusy(false);
    if (result.ok) {
      if (isNewest()) setBill(result.data);
      return setItemsSplit({ token: result.data.billToken, split: result.data.split });
    }
    if (result.status === NETWORK) return setSplitError(t("bill.offline"));
    if (result.error.code === "split_invalid") {
      const detail = detailObject(result.error.details, splitInvalidDetails);
      return setSplitError(splitErrorText(detail?.reason, covers));
    }
    setSplitError(result.error.message);
  }

  /** "Chiudi tavolo": one POST with the token of the bill the waiter is looking at. A refusal is said in words and the bill is read again. */
  async function submitClose() {
    if (!bill) return;
    if (!seen || seen.token !== bill.billToken) return;
    const body = closeBodyFrom(withDefaultReceipt(closeForm, defaultReceipt), seen.token);
    if (!body) return;
    setCloseBusy(true);
    setCloseError(null);
    const result = await apiJson<CloseOutput>(`/api/table-sessions/${sessionId}/close`, {
      method: "POST",
      body,
    });
    setCloseBusy(false);
    if (result.ok) {
      setBill(result.data.bill);
      setCloseOpen(false);
      setSeen(null);
      setSplitOpen(false);
      setCloseForm(EMPTY_CLOSE_FORM);
      setTab("bill");
      return void loadView();
    }
    if (result.status === NETWORK) return setCloseError(t("bill.closeBlock.offline"));
    setCloseError(result.error.message);
    if (["bill_changed", "unsent_lines", "session_closed"].includes(result.error.code)) {
      void loadBill(wantedParts);
      if (result.error.code === "session_closed") void loadView();
    }
  }

  const splitStale = itemsSplit !== null && bill !== null && itemsSplit.token !== bill.billToken;
  const billChanged = closeOpen && seen !== null && bill !== null && seen.token !== bill.billToken;

  const back = (
    <GuardedLink href="/tavoli" className={`${linkClass} self-start`}>
      {t("orders.back")}
    </GuardedLink>
  );

  if (forbidden) {
    return (
      <>
        {back}
        <Heading>{t("orders.sheet.empty")}</Heading>
        <ErrorAlert message={t("orders.forbidden")} />
      </>
    );
  }
  // What the server decided about this table's operations is told here too, also when the table itself is gone (a colleague opened it
  // first: the read says "not found" and only the notice explains why).
  const notices = [
    ...noticesFor(sync.outcomes, { sessionId }),
    ...(me
      ? overwrittenNotices(sync.outcomes, view?.lines ?? [], me.user, undefined, sessionId)
      : []),
  ];
  if (overlaid === null || menu === null) {
    return (
      <>
        {back}
        <Heading>{overlaid?.session.tableName ?? t("orders.sheet.empty")}</Heading>
        <SyncNotices notices={notices} onDismiss={(notice) => void markNoticesSeen(notice.opIds)} />
        {loadError ? <ErrorAlert message={loadError} /> : <Muted>{t("common.loading")}</Muted>}
      </>
    );
  }

  const { session } = overlaid;
  const showOffline = !online || cachedAt !== null || readFailedOffline;
  const counts = courseCounts(lines);
  // A read that failed for a session only this phone knows (its open is still queued) is no news: the banner says offline.
  const readError = session.source === "queued" ? null : loadError;
  return (
    <>
      {back}
      <TableHeader
        session={session}
        meta={sessionHeaderOf(session)}
        offline={!online}
        onChangeCovers={(covers) => updateSession({ covers })}
        onToggleBill={(billRequested) => updateSession({ billRequested })}
      />
      {showOffline && <OfflineBanner cachedAt={cachedAt} />}
      <SyncNotices notices={notices} onDismiss={(notice) => void markNoticesSeen(notice.opIds)} />
      <SegmentedControl
        label={t("bill.tabs.label")}
        segments={[
          { key: "order", label: t("bill.tab.order"), id: "view-order" },
          { key: "bill", label: t("bill.tab.bill"), id: "view-bill" },
        ]}
        selected={activeTab}
        onSelect={setTab}
      />
      {session.closed && (
        <p role="status" className={warningNoteClass}>
          {t("orderError.session_closed")}
        </p>
      )}
      {activeTab === "bill" ? (
        <div role="tabpanel" aria-labelledby="view-bill" className="flex flex-col gap-4">
          {billOffline && (
            <p role="status" className="text-ink-muted">
              {t("bill.offline")}
            </p>
          )}
          {bill === null ? (
            billOffline ? null : billError ? (
              <ErrorAlert message={billError} />
            ) : (
              <Muted>{t("bill.loading")}</Muted>
            )
          ) : (
            <>
              <ErrorAlert message={billError} />
              <BillSheet
                bill={bill}
                onBack={() => setTab("order")}
                closeDisabled={billOffline}
                onClose={() => {
                  setSeen({ token: bill.billToken, total: bill.total });
                  setCloseOpen(true);
                  setSplitOpen(false);
                }}
                onSplit={() => {
                  setSplitOpen(true);
                  setCloseOpen(false);
                }}
              />
              {splitOpen && !bill.closed && (
                <SplitPanel
                  mode={splitMode}
                  onMode={(next) => {
                    setSplitMode(next);
                    setSplitError(null);
                  }}
                  lines={bill.lines}
                  covers={covers}
                  parts={shownParts}
                  onParts={setParts}
                  split={
                    splitMode === "covers"
                      ? bill.split?.mode === "covers"
                        ? bill.split
                        : null
                      : splitStale
                        ? null
                        : (itemsSplit?.split ?? null)
                  }
                  stale={splitMode === "items" && splitStale}
                  form={splitForm}
                  onForm={(next) => {
                    setForm(next);
                    setItemsSplit(null);
                  }}
                  onCalculate={() => void calculateSplit()}
                  busy={splitBusy}
                  error={splitError}
                />
              )}
              {closeOpen && !bill.closed && closeChoices === null && meStatus === "loading" && (
                <Muted>{t("common.loading")}</Muted>
              )}
              {closeOpen && !bill.closed && closeChoices === null && meStatus !== "loading" && (
                <ErrorAlert message={t("bill.close.settingsMissing")} />
              )}
              {closeOpen && !bill.closed && closeChoices !== null && (
                <CloseSheet
                  receiptTypes={closeChoices.receiptTypes}
                  paymentTypes={closeChoices.paymentTypes}
                  total={seen?.total ?? bill.total}
                  changedTotal={billChanged ? bill.total : null}
                  onConfirmChange={() => {
                    setSeen({ token: bill.billToken, total: bill.total });
                    setCloseError(null);
                  }}
                  form={withDefaultReceipt(closeForm, defaultReceipt)}
                  onForm={setCloseForm}
                  block={closeBlock(sync, sessionId, billOffline)}
                  queuedCount={queuedCount(sync, sessionId)}
                  busy={closeBusy}
                  error={closeError}
                  onSubmit={() => void submitClose()}
                  onCancel={() => {
                    setCloseOpen(false);
                    setSeen(null);
                  }}
                />
              )}
            </>
          )}
        </div>
      ) : (
        <OrderSheet
          lines={lines}
          editingId={editingId}
          onEdit={(id) => setEditingId((current) => (current === id ? null : id))}
          onSend={(ids) => void sendLines(ids)}
          onReprint={
            printSettings.settings
              ? (ids) =>
                  comandaPrint.setJob({ id: nextComandaJobId(), lineIds: ids, mode: "reprint" })
              : undefined
          }
          course={course}
          sending={sending}
          voidingId={voidingId}
          onVoid={(id) => setVoidingId((current) => (current === id ? null : id))}
          renderVoid={(line) => (
            <VoidDialog
              line={line}
              busy={false}
              onConfirm={(reason) => voidSent(line, reason)}
              onCancel={() => setVoidingId(null)}
            />
          )}
          onDiscard={discard}
          renderEditor={(line) => (
            <LineEditor
              key={`${line.id}-${line.clientUpdatedAt}`}
              line={line}
              busy={false}
              weight={weightLimits(menu, line)}
              onChange={(changes) => change(line, changes)}
              onRemove={() => remove(line)}
              onDone={() => setEditingId(null)}
            />
          )}
        >
          {!session.closed && (
            <>
              <SegmentedControl
                label={t("orders.tabs.label")}
                segments={COURSES.map((c) => ({
                  key: c,
                  label: tabLabel(c, counts[c]),
                  id: `tab-${c}`,
                  controls: `panel-${c}`,
                }))}
                selected={course}
                onSelect={setCourse}
                comfort
                className="sticky top-0 z-10 -mx-4 border-b border-rule bg-paper px-4 py-2"
              />
              <ErrorAlert message={readError ?? error} />
              <PinnedStrip items={menu.pinned} onAdd={add} />
              <MenuSection course={course} menu={menu} onAdd={add} />
              {weighing && (
                <WeightSheet
                  key={weighing.id}
                  name={weighing.name}
                  weightMaxG={menu.weightMaxG}
                  portionWeightG={weighing.portionWeightG}
                  initialWeightG={null}
                  mode="add"
                  busy={false}
                  onConfirm={(weightG) => addWeighed(weighing, weightG)}
                  onCancel={() => setWeighing(null)}
                />
              )}
            </>
          )}
        </OrderSheet>
      )}
      {leaving && canAsk && (
        <LeaveSheet
          groups={leaveGroups}
          busy={leaveBusy}
          error={leaveError}
          onSend={(ids) => void sendFromLeave(ids)}
          onLeave={() => {
            const go = leaving;
            setLeaving(null);
            go();
          }}
          onStay={() => setLeaving(null)}
        />
      )}
      {comandaPrint.job && printSettings.settings && (
        <ComandaPrintJob
          key={comandaPrint.job.id}
          job={comandaPrint.job}
          scalePct={printSettings.settings.printScalePct}
          onClose={() => comandaPrint.setJob(null)}
        />
      )}
    </>
  );
}

/** The menu's maximum weight and the reference portion of a weighted line's dish (null when the dish left the menu). */
function weightLimits(menu: ServiceMenu, line: OrderLine) {
  if (line.weightG === null) return undefined;
  const dish = menu.categories
    .flatMap((category) => category.items)
    .find((candidate) => candidate.id === line.menuItemId);
  return { maxG: menu.weightMaxG, portionG: dish?.portionWeightG ?? null };
}

/** The session is in the address (`?s=<id>`): one static page serves every table, also one opened with no connection (M20 plan §3.6.4). */
function OrderRoute() {
  const params = useSearchParams();
  // The server and the hydration render the same loading state whatever the query: the service worker keeps one copy of this page's
  // HTML for every ?s=, so a render that depended on it would not match the page it is served to (React error #418).
  const hydrated = useHydrated();
  const [highContrast] = useDeviceContrast();
  if (!hydrated) return <Muted>{t("common.loading")}</Muted>;
  const sessionId = comandaSessionId(params);
  if (!sessionId) {
    return (
      <div className="flex flex-col gap-3">
        <Heading>{t("orders.sessionMissing")}</Heading>
        <Link href="/tavoli" className={linkClass}>
          {t("orders.back")}
        </Link>
      </div>
    );
  }
  return (
    <div
      data-sala
      data-contrast={highContrast ? "high" : undefined}
      className="flex flex-col gap-6"
    >
      <OrderScreen key={sessionId} sessionId={sessionId} initialTab={comandaTab(params)} />
    </div>
  );
}

export default function OrderPage() {
  return (
    <Suspense fallback={<Muted>{t("common.loading")}</Muted>}>
      <OrderRoute />
    </Suspense>
  );
}
