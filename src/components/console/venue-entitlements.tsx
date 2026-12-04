"use client";

import { useState, type FormEvent } from "react";
import { RawCode } from "@/components/console/raw-code";
import { ReadError } from "@/components/read-error";
import { useConsoleRead } from "@/components/console/use-console-read";
import {
  Button,
  ErrorAlert,
  Field,
  LedgerList,
  LedgerRow,
  Muted,
  Select,
  SuccessNote,
  TextInput,
} from "@/components/ui";
import { consoleApi, type ConsoleFailure } from "@/lib/console/console-api";
import { romeToday } from "@/lib/console/console-dates";
import { expiryAfterDay, featureLine, observationLine } from "@/lib/console/entitlements-view";
import { failureMessage } from "@/lib/console/failure-message";
import { t } from "@/lib/i18n";
import { REASON_CODE_PATTERN, type TenantEntitlements } from "@/lib/platform/api";

const H3 = "text-lg font-bold text-ink";

type Note = { kind: "saved" | "unchanged" } | { kind: "failed"; message: string } | null;

function saveMessage(failure: ConsoleFailure): string {
  if (failure.status === 400) return t("console.ent.invalid");
  return failureMessage(failure, "console.ent.saveError");
}

/**
 * SP5 PR 3 (docs/plans/2026-12-03-sp5-entitlements.md §5): the venue's «Funzionalità» in the console. The plan, the mode (enforce only after a confirm), each
 * feature with its state and live exception, the form for a new exception (a reason code and an optional last day), and the last 30 days of observations.
 * Every write is one POST; the section reads again after it. Keys and codes only: nothing here is a cost or a person.
 */
export function VenueEntitlements({ tenantId }: { tenantId: string }) {
  const base = `/api/platform/tenants/${encodeURIComponent(tenantId)}/entitlements` as const;
  const { load, reload, busy } = useConsoleRead<TenantEntitlements>(base);
  const [today] = useState(() => romeToday(new Date()));
  const [saving, setSaving] = useState(false);
  const [note, setNote] = useState<Note>(null);
  const [asking, setAsking] = useState(false);
  const [plan, setPlan] = useState<string | null>(null);
  const [feature, setFeature] = useState("");
  const [enabled, setEnabled] = useState("off");
  const [reason, setReason] = useState("");
  const [lastDay, setLastDay] = useState("");

  async function post(path: `/api/platform/${string}`, body: unknown) {
    if (saving) return;
    setSaving(true);
    setNote(null);
    const result = await consoleApi<{ changed?: boolean }>(path, { method: "POST", body });
    setSaving(false);
    if (!result.ok) {
      if (!result.leaving) setNote({ kind: "failed", message: saveMessage(result) });
      return;
    }
    setNote({ kind: result.data.changed === false ? "unchanged" : "saved" });
    setAsking(false);
    reload();
  }

  if (load.kind === "loading") return <Muted>{t("common.loading")}</Muted>;
  if (load.kind === "error")
    return (
      <ReadError
        message={failureMessage(load.failure, "console.ent.readError")}
        onRetry={reload}
        busy={busy}
      />
    );

  const data = load.data;
  const switchable = data.features.filter((f) => f.switchable);
  const chosenPlan = plan ?? data.plan?.key ?? "";
  const chosenFeature = feature || (switchable[0]?.key ?? "");

  function submitOverride(event: FormEvent) {
    event.preventDefault();
    void post(`${base}/overrides`, {
      featureKey: chosenFeature,
      enabled: enabled === "on",
      reasonCode: reason.trim(),
      expiresAt: lastDay === "" ? null : expiryAfterDay(lastDay),
    });
  }

  return (
    <div className="flex flex-col gap-6">
      <div className="flex flex-col gap-3">
        <h3 className={H3}>{t("console.ent.mode.label")}</h3>
        <p>
          {t(data.mode === "enforce" ? "console.ent.mode.enforce" : "console.ent.mode.observe")}
        </p>
        {data.mode === "enforce" ? (
          <div>
            <Button
              variant="secondary"
              disabled={saving}
              onClick={() => void post(`${base}/mode`, { mode: "observe" })}
            >
              {t("console.ent.mode.toObserve")}
            </Button>
          </div>
        ) : asking ? (
          <div className="flex flex-col gap-3">
            <p>{t("console.ent.mode.confirm")}</p>
            <div className="flex flex-wrap gap-3">
              <Button
                variant="danger"
                aria-disabled={saving ? true : undefined}
                onClick={() => void post(`${base}/mode`, { mode: "enforce", confirm: true })}
              >
                {t("console.ent.mode.confirmGo")}
              </Button>
              <Button variant="secondary" disabled={saving} onClick={() => setAsking(false)}>
                {t("common.cancel")}
              </Button>
            </div>
          </div>
        ) : (
          <div>
            <Button variant="secondary" onClick={() => setAsking(true)}>
              {t("console.ent.mode.toEnforce")}
            </Button>
          </div>
        )}
      </div>

      <div className="flex flex-col gap-3">
        <Field label={t("console.ent.plan.label")}>
          <Select value={chosenPlan} onChange={(e) => setPlan(e.target.value)}>
            {data.plan === null && <option value="">{t("console.ent.plan.none")}</option>}
            {data.plans.map((p) => (
              <option key={p.key} value={p.key}>
                {p.label}
              </option>
            ))}
          </Select>
        </Field>
        <div>
          <Button
            variant="secondary"
            disabled={saving || chosenPlan === "" || chosenPlan === data.plan?.key}
            onClick={() => void post(`${base}/plan`, { planKey: chosenPlan })}
          >
            {t("console.ent.plan.save")}
          </Button>
        </div>
      </div>

      <div className="flex flex-col gap-3">
        <h3 className={H3}>{t("console.ent.features.title")}</h3>
        <LedgerList>
          {data.features.map((f) => (
            <LedgerRow key={f.key} className="flex flex-col gap-0.5 py-3">
              <RawCode code={f.key} />
              <span className="[overflow-wrap:anywhere]">{featureLine(f)}</span>
            </LedgerRow>
          ))}
        </LedgerList>
      </div>

      {switchable.length > 0 && (
        <form method="post" className="flex flex-col gap-3" onSubmit={submitOverride}>
          <h3 className={H3}>{t("console.ent.override.title")}</h3>
          <Field label={t("console.ent.override.feature")}>
            <Select value={chosenFeature} onChange={(e) => setFeature(e.target.value)}>
              {switchable.map((f) => (
                <option key={f.key} value={f.key}>
                  {f.key}
                </option>
              ))}
            </Select>
          </Field>
          <Field label={t("console.ent.override.state")}>
            <Select value={enabled} onChange={(e) => setEnabled(e.target.value)}>
              <option value="off">{t("console.ent.override.off")}</option>
              <option value="on">{t("console.ent.override.on")}</option>
            </Select>
          </Field>
          <Field
            label={t("console.ent.override.reason")}
            hint={t("console.ent.override.reasonHint")}
          >
            <TextInput
              value={reason}
              onChange={(e) => setReason(e.target.value)}
              required
              maxLength={64}
              pattern={REASON_CODE_PATTERN.source.slice(1, -1)}
              autoCapitalize="none"
              autoComplete="off"
              spellCheck={false}
            />
          </Field>
          <Field label={t("console.ent.override.expires")}>
            <TextInput
              type="date"
              value={lastDay}
              min={today}
              onChange={(e) => setLastDay(e.target.value)}
            />
          </Field>
          <div>
            <Button type="submit" variant="secondary" disabled={saving}>
              {t("console.ent.override.save")}
            </Button>
          </div>
        </form>
      )}

      {note?.kind === "saved" && <SuccessNote role="status">{t("console.ent.saved")}</SuccessNote>}
      {note?.kind === "unchanged" && (
        <SuccessNote role="status">{t("console.ent.unchanged")}</SuccessNote>
      )}
      <ErrorAlert message={note?.kind === "failed" ? note.message : null} />

      <div className="flex flex-col gap-3">
        <h3 className={H3}>{t("console.ent.obs.title")}</h3>
        {data.observations.length === 0 ? (
          <Muted>{t("console.ent.obs.empty")}</Muted>
        ) : (
          <LedgerList>
            {data.observations.map((o) => (
              <LedgerRow
                key={`${o.day}|${o.featureKey}|${o.entry}`}
                className="py-2 [overflow-wrap:anywhere]"
              >
                {observationLine(o, today)}
              </LedgerRow>
            ))}
          </LedgerList>
        )}
      </div>
    </div>
  );
}
