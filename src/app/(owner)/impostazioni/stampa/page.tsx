"use client";

import { useEffect, useState, type FormEvent } from "react";
import { InfoTip } from "@/components/info-tip";
import { TestPrintContent } from "@/components/print/label-contents";
import { PrintControls } from "@/components/print/print-controls";
import { PrintPage, PrintPreview, PrintSheet } from "@/components/print/print-sheet";
import { usePrintSettings } from "@/components/print/use-print-settings";
import {
  Button,
  Card,
  Checkbox,
  ErrorAlert,
  Field,
  Heading,
  Muted,
  SuccessNote,
  TextInput,
} from "@/components/ui";
import { useMe } from "@/components/use-me";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import type { PrintOutcome } from "@/lib/printing/print-mode";
import {
  canManagePrinting,
  LABEL_LENGTH_MAX_MM,
  LABEL_LENGTH_MIN_MM,
  LABEL_WIDTH_MM,
  PRINT_SCALE_MAX_PCT,
  PRINT_SCALE_MIN_PCT,
  TEST_PAGE_MIN_MM,
} from "@/lib/printing/settings";
import { suggestedScale } from "@/lib/printing/sheet";

/** A whole number from a form field, or null. */
function whole(value: string): number | null {
  const n = Number(value.trim().replace(",", "."));
  return Number.isInteger(n) ? n : null;
}

/**
 * Impostazioni › «Stampa» (label printing, plan 2026-12-13 §4–§5, ADR-052): the label length and the print scale (owner and admin, through PATCH
 * /api/settings/venue, audited in Postgres) and the test print: a 62 mm page with a 50 mm ruler and a 40 × 20 mm box, to check on the real
 * phone that the printer prints at actual size. The page says which mode the device runs in (browser or installed app), so the first test
 * tells whether printing works from the Home-Screen app. «Stampa la comanda» (PR 2) opens the print sheet with the kitchen ticket after a send.
 */
export default function PrintSettingsPage() {
  const role = useMe().me?.user.role ?? null;
  const { settings, error, reload } = usePrintSettings();
  const [length, setLength] = useState("");
  const [scale, setScale] = useState("");
  const [comanda, setComanda] = useState(false);
  const [measured, setMeasured] = useState("");
  const [saving, setSaving] = useState(false);
  const [saveError, setSaveError] = useState<string | null>(null);
  const [saved, setSaved] = useState(false);
  const [outcome, setOutcome] = useState<PrintOutcome | null>(null);

  useEffect(() => {
    if (!settings) return;
    // Filling the form from the read is the effect's job here.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    setLength(String(settings.labelLengthMm));
    setScale(String(settings.printScalePct));
    setComanda(settings.comandaPrint);
  }, [settings]);

  if (role !== null && !canManagePrinting(role)) {
    return (
      <>
        <Heading>{t("print.settings.title")}</Heading>
        <ErrorAlert message={t("print.forbidden")} />
      </>
    );
  }

  async function save(event: FormEvent) {
    event.preventDefault();
    setSaveError(null);
    setSaved(false);
    const labelLengthMm = whole(length);
    const printScalePct = whole(scale);
    if (labelLengthMm === null || printScalePct === null) {
      return setSaveError(t("venueSettingsError.print_setting_invalid"));
    }
    setSaving(true);
    const result = await apiJson("/api/settings/venue", {
      method: "PATCH",
      body: { labelLengthMm, printScalePct, comandaPrint: comanda },
    });
    setSaving(false);
    if (!result.ok) return setSaveError(result.error.message);
    setSaved(true);
    reload();
  }

  const suggestion = settings
    ? suggestedScale(settings.printScalePct, Number(measured.replace(",", ".")))
    : null;
  const testLength = settings
    ? Math.max(settings.labelLengthMm, TEST_PAGE_MIN_MM)
    : TEST_PAGE_MIN_MM;
  const content = settings && (
    <PrintPage widthMm={LABEL_WIDTH_MM} lengthMm={testLength}>
      <TestPrintContent
        caption={t("print.test.caption", { length: testLength, scale: settings.printScalePct })}
        rulerLabel={t("print.test.ruler")}
        boxLabel={t("print.test.box")}
        qrText="https://example.test/prova-stampa"
        qrLabel={t("print.test.qr")}
      />
    </PrintPage>
  );

  return (
    <>
      <div className="flex items-center gap-1">
        <Heading>{t("print.settings.title")}</Heading>
        <InfoTip>
          <span className="text-sm leading-snug">{t("print.settings.intro")}</span>
        </InfoTip>
      </div>
      {!settings ? (
        <>
          <ErrorAlert message={error} />
          {!error && <Muted>{t("common.loading")}</Muted>}
        </>
      ) : (
        <>
          <Card className="flex flex-col gap-3">
            <form
              method="post"
              className="flex flex-col gap-3"
              onSubmit={(event) => void save(event)}
            >
              <Field
                label={t("print.settings.labelLength")}
                hint={t("print.settings.labelLengthHint", {
                  min: LABEL_LENGTH_MIN_MM,
                  max: LABEL_LENGTH_MAX_MM,
                })}
                hintAsTip
              >
                <TextInput
                  inputMode="numeric"
                  value={length}
                  onChange={(event) => setLength(event.target.value)}
                />
              </Field>
              <Field
                label={t("print.settings.scale")}
                hint={t("print.settings.scaleHint", {
                  min: PRINT_SCALE_MIN_PCT,
                  max: PRINT_SCALE_MAX_PCT,
                })}
                hintAsTip
              >
                <TextInput
                  inputMode="numeric"
                  value={scale}
                  onChange={(event) => setScale(event.target.value)}
                />
              </Field>
              <div className="flex items-center gap-1">
                <Checkbox
                  label={t("print.settings.comanda")}
                  checked={comanda}
                  onChange={(event) => setComanda(event.target.checked)}
                />
                <InfoTip>
                  <span className="text-sm leading-snug">{t("print.settings.comandaHint")}</span>
                </InfoTip>
              </div>
              <Button type="submit" variant="secondary" disabled={saving}>
                {t("print.settings.save")}
              </Button>
            </form>
            {saved && <SuccessNote role="status">{t("print.settings.saved")}</SuccessNote>}
            <ErrorAlert message={saveError} />
          </Card>
          <Card className="flex flex-col gap-3">
            <div className="flex items-center gap-1">
              <h2 className="text-lg font-bold">{t("print.test.title")}</h2>
              <InfoTip>
                <span className="text-sm leading-snug">{t("print.test.help")}</span>
              </InfoTip>
            </div>
            <PrintPreview label={t("print.preview")}>{content}</PrintPreview>
            <PrintControls label={t("print.button.test")} onOutcome={setOutcome} />
            {(outcome === "opened" || outcome === "not_seen") && (
              <p role="status" className="text-sm" data-testid="print-outcome">
                {t(outcome === "opened" ? "print.test.outcomeOpened" : "print.test.outcomeNotSeen")}
              </p>
            )}
            <Field label={t("print.test.measured")} hint={t("print.test.measuredHint")} hintAsTip>
              <TextInput
                inputMode="decimal"
                value={measured}
                onChange={(event) => setMeasured(event.target.value)}
              />
            </Field>
            {suggestion !== null && (
              <p role="status" className="text-sm" data-testid="scale-suggestion">
                {t("print.test.suggestion", { scale: suggestion })}
              </p>
            )}
          </Card>
          <PrintSheet
            size={{
              widthMm: LABEL_WIDTH_MM,
              lengthMm: testLength,
              scalePct: settings.printScalePct,
            }}
          >
            {content}
          </PrintSheet>
        </>
      )}
    </>
  );
}
