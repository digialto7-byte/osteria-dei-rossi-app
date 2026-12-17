"use client";

import { use, useEffect, useState } from "react";
import { BackLink } from "@/components/back-link";
import { InfoTip } from "@/components/info-tip";
import { DecantLabelContent } from "@/components/print/label-contents";
import { PrintControls } from "@/components/print/print-controls";
import { PrintSettingsLink } from "@/components/print/print-settings-link";
import { PrintPage, PrintPreview, PrintSheet } from "@/components/print/print-sheet";
import { usePrintSettings } from "@/components/print/use-print-settings";
import { ErrorAlert, Heading, Muted } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import { decantLines, type DecantLabel } from "@/lib/printing/label-view";
import { LABEL_WIDTH_MM } from "@/lib/printing/settings";
import { labelPage } from "@/lib/printing/sheet";

const FORBIDDEN = 403;
const NOT_FOUND = 404;

/**
 * The decant label of a received lot (label printing, plan 2026-12-13 §3, ADR-052): ingredient, received, the supplier's expiry and lot, the
 * supplier. Reads /api/stock/lots/:id/label and /api/settings/print only. No QR yet (M30 has no lot route) and no after-opening use-by (the app
 * does not capture one).
 */
export default function DecantLabelPage({
  params,
}: {
  params: Promise<{ ingredientId: string; lotId: string }>;
}) {
  const { ingredientId, lotId } = use(params);
  const [label, setLabel] = useState<DecantLabel | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const print = usePrintSettings();

  useEffect(() => {
    void (async () => {
      const result = await apiJson<DecantLabel>(
        `/api/stock/lots/${encodeURIComponent(lotId)}/label`,
      );
      if (result.ok) return setLabel(result.data);
      if (result.status === FORBIDDEN) return setMessage(t("stock.forbidden"));
      if (result.status === NOT_FOUND) return setMessage(t("stockError.lot_not_found"));
      setMessage(result.error.message);
    })();
  }, [lotId]);

  const lines = label ? decantLines(label) : [];
  const lengthMm = print.settings?.labelLengthMm ?? 0;
  const content = (
    <PrintPage widthMm={LABEL_WIDTH_MM} lengthMm={lengthMm}>
      <DecantLabelContent lines={lines} />
    </PrintPage>
  );
  return (
    <>
      <BackLink href={`/magazzino/${encodeURIComponent(ingredientId)}`}>
        {t("print.decant.back")}
      </BackLink>
      <div className="flex items-center gap-1">
        <Heading>{t("print.decant.title")}</Heading>
        <InfoTip>
          <span className="text-sm leading-snug">{t("print.decant.help")}</span>
        </InfoTip>
      </div>
      {label && print.settings ? (
        <>
          <PrintPreview label={t("print.preview")} overflowWarning={t("print.overflow")}>
            {content}
          </PrintPreview>
          <PrintControls label={t("print.button.label")} />
          <PrintSettingsLink />
          <PrintSheet size={labelPage(print.settings.labelLengthMm, print.settings.printScalePct)}>
            {content}
          </PrintSheet>
        </>
      ) : (
        <>
          <ErrorAlert message={message ?? print.error} />
          {!message && !print.error && <Muted>{t("common.loading")}</Muted>}
        </>
      )}
    </>
  );
}
